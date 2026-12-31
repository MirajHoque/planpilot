// auth_handler.go — HTTP handlers for register, login, logout.
//
// Each handler follows the same pattern:
//  1. Decode + validate the request body
//  2. Call the repository or service
//  3. Log the outcome (success or failure) with structured fields
//  4. Write the JSON response
package handlers

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"log/slog"
	"net/http"
	"strconv"
	"time"

	"golang.org/x/crypto/bcrypt"

	"github.com/MirajHoque/todo-microservice/libs/go/logger"
	"github.com/MirajHoque/todo-microservice/libs/go/middleware"
	"github.com/MirajHoque/todo-microservice/libs/go/respond"
	"github.com/MirajHoque/todo-microservice/services/auth/internal/auth"
	"github.com/MirajHoque/todo-microservice/services/auth/internal/db"
	"github.com/MirajHoque/todo-microservice/services/auth/internal/models"
)

// LoginLimiter counts failed logins per email
type LoginLimiter interface {
	Blocked(ctx context.Context, email string) (time.Duration, error) // 0 = may try
	Fail(ctx context.Context, email string) error
	Reset(ctx context.Context, email string) error
}

// AuthHandler holds the dependencies for auth endpoints.
// Dependencies are injected — the handler doesn't create them.
type AuthHandler struct {
	users      *db.UserRepository
	jwtService *auth.Service
	limiter    LoginLimiter
	bcryptCost int

	// dummyHash is compared on unknown emails so they take as long as real ones.
	dummyHash []byte
	compare   func(hash, password []byte) error
}

// NewAuthHandler creates an AuthHandler with its dependencies.
// bcryptCost is how slow password hashing is (BCRYPT_COST in .env).
func NewAuthHandler(
	users *db.UserRepository,
	jwtService *auth.Service,
	limiter LoginLimiter,
	bcryptCost int,
) (*AuthHandler, error) {
	dummyHash, err := bcrypt.GenerateFromPassword([]byte("planpilot-dummy-password"), bcryptCost)
	if err != nil {
		return nil, fmt.Errorf("generate dummy hash: %w", err)
	}
	return &AuthHandler{
		users:      users,
		jwtService: jwtService,
		limiter:    limiter,
		bcryptCost: bcryptCost,
		dummyHash:  dummyHash,
		compare:    bcrypt.CompareHashAndPassword,
	}, nil
}

// ── Register ─────────────────────────────────────────────────────────────────

// Register handles POST /api/v1/auth/register
//
// Request:  {"email": "ali@example.com", "password": "secret123"}
// Response: {"token": "eyJ...", "user": {"id": "...", "email": "..."}}
func (h *AuthHandler) Register(w http.ResponseWriter, r *http.Request) {
	log := logger.FromContext(r.Context())

	// ── 1. Decode request body ────────────────────────────────────────────
	var req models.RegisterRequest
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		respond.Error(w, r, http.StatusBadRequest, "invalid request body")
		return
	}

	// ── 2. Validate input ─────────────────────────────────────────────────
	if err := req.Validate(); err != nil {
		respond.Error(w, r, http.StatusBadRequest, err.Error())
		return
	}

	// ── 3. Hash the password ──────────────────────────────────────────────
	// bcrypt.GenerateFromPassword is deliberately slow (BCRYPT_COST, default 12).
	// This makes brute-force attacks impractical even if the DB is stolen.
	// We never store the raw password — only the hash.
	hash, err := bcrypt.GenerateFromPassword([]byte(req.Password), h.bcryptCost)
	if err != nil {
		log.Error("failed to hash password",
			slog.String(logger.FieldError, err.Error()),
			slog.String(logger.FieldAction, "register_hash_fail"),
		)
		respond.Error(w, r, http.StatusInternalServerError, "internal server error")
		return
	}

	// ── 4. Create user in database ────────────────────────────────────────
	user, err := h.users.CreateUser(r.Context(), req.Email, string(hash))
	if err != nil {
		if errors.Is(err, db.ErrEmailTaken) {
			respond.Error(w, r, http.StatusConflict, "email already registered")
			return
		}
		log.Error("failed to create user",
			slog.String(logger.FieldError, err.Error()),
			slog.String(logger.FieldAction, "register_db_fail"),
		)
		respond.Error(w, r, http.StatusInternalServerError, "internal server error")
		return
	}

	// ── 5. Issue JWT token ────────────────────────────────────────────────
	token, err := h.jwtService.CreateToken(user.ID)
	if err != nil {
		log.Error("failed to create token",
			slog.String(logger.FieldError, err.Error()),
			slog.String(logger.FieldAction, "register_token_fail"),
		)
		respond.Error(w, r, http.StatusInternalServerError, "internal server error")
		return
	}

	log.Info("user registered",
		slog.String(logger.FieldUserID, user.ID),
		slog.String(logger.FieldAction, "register_ok"),
	)

	respond.JSON(w, http.StatusCreated, models.AuthResponse{
		Token: token,
		User:  user,
	})
}

// ── Login ─────────────────────────────────────────────────────────────────────

// Login handles POST /api/v1/auth/login
//
// Request:  {"email": "ali@example.com", "password": "secret123"}
// Response: {"token": "eyJ...", "user": {"id": "...", "email": "..."}}
func (h *AuthHandler) Login(w http.ResponseWriter, r *http.Request) {
	log := logger.FromContext(r.Context())

	// ── 1. Decode + validate ──────────────────────────────────────────────
	var req models.LoginRequest
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		respond.Error(w, r, http.StatusBadRequest, "invalid request body")
		return
	}
	if req.Email == "" || req.Password == "" {
		respond.Error(w, r, http.StatusBadRequest, "email and password are required")
		return
	}

	// Same clean-up as register, so "Ali@Example.com" finds "ali@example.com"
	// (and shares its failure count).
	email := models.NormalizeEmail(req.Email)

	// ── 2. Too many failed logins for this email? ─────────────────────────
	// Checked before the password, so a blocked email can't keep guessing.
	wait, err := h.limiter.Blocked(r.Context(), email)
	if err != nil {
		log.Warn("login limit unavailable, allowing the attempt",
			slog.String(logger.FieldError, err.Error()),
			slog.String(logger.FieldAction, "login_limit_unavailable"),
		)
	}
	if wait > 0 {
		log.Warn("login blocked: too many failed attempts",
			slog.String(logger.FieldAction, "login_blocked"),
		)
		seconds := int(wait.Round(time.Second).Seconds())
		w.Header().Set("Retry-After", strconv.Itoa(seconds))
		respond.Error(w, r, http.StatusTooManyRequests,
			fmt.Sprintf("too many failed logins; try again in %d min", (seconds+59)/60))
		return
	}

	// ── 3. Look up user by email ──────────────────────────────────────────
	user, err := h.users.FindByEmail(r.Context(), email)
	if err != nil {
		if errors.Is(err, db.ErrUserNotFound) {
			// Same message and same bcrypt work as a wrong password,
			// so neither the body nor the timing reveals the email exists.
			// It counts as a failure too, for the same reason.
			_ = h.compare(h.dummyHash, []byte(req.Password))
			h.countFailure(r.Context(), log, email)
			respond.Error(w, r, http.StatusUnauthorized, "invalid email or password")
			return
		}
		log.Error("failed to find user",
			slog.String(logger.FieldError, err.Error()),
			slog.String(logger.FieldAction, "login_db_fail"),
		)
		respond.Error(w, r, http.StatusInternalServerError, "internal server error")
		return
	}

	// ── 4. Verify password ────────────────────────────────────────────────
	// bcrypt.CompareHashAndPassword re-hashes the input and compares.
	// Returns nil if match, error if wrong.
	if err := h.compare([]byte(user.PasswordHash), []byte(req.Password)); err != nil {
		log.Warn("invalid password attempt",
			slog.String(logger.FieldUserID, user.ID),
			slog.String(logger.FieldAction, "login_wrong_password"),
		)
		h.countFailure(r.Context(), log, email)
		// Same message as "user not found" — prevents email enumeration.
		respond.Error(w, r, http.StatusUnauthorized, "invalid email or password")
		return
	}

	// ── 5. Issue JWT token ────────────────────────────────────────────────
	token, err := h.jwtService.CreateToken(user.ID)
	if err != nil {
		log.Error("failed to create token",
			slog.String(logger.FieldError, err.Error()),
			slog.String(logger.FieldAction, "login_token_fail"),
		)
		respond.Error(w, r, http.StatusInternalServerError, "internal server error")
		return
	}

	log.Info("user logged in",
		slog.String(logger.FieldUserID, user.ID),
		slog.String(logger.FieldAction, "login_ok"),
	)

	// A good login starts the count again from 0.
	if err := h.limiter.Reset(r.Context(), email); err != nil {
		log.Warn("could not reset the login failures",
			slog.String(logger.FieldError, err.Error()),
			slog.String(logger.FieldAction, "login_limit_unavailable"),
		)
	}

	// Clear password hash before sending — extra safety beyond json:"-"
	user.PasswordHash = ""

	respond.JSON(w, http.StatusOK, models.AuthResponse{
		Token: token,
		User:  user,
	})
}

// countFailure adds one failed login for email. If Redis doesn't answer,
// it is only logged: the 401 goes out anyway.
func (h *AuthHandler) countFailure(ctx context.Context, log *slog.Logger, email string) {
	if err := h.limiter.Fail(ctx, email); err != nil {
		log.Warn("could not count the failed login",
			slog.String(logger.FieldError, err.Error()),
			slog.String(logger.FieldAction, "login_limit_unavailable"),
		)
	}
}

// ── Logout ────────────────────────────────────────────────────────────────────

// Logout handles POST /api/v1/auth/logout
//
// JWT is stateless — we cannot "invalidate" a token on the server,
// so this only logs the logout. The client is responsible for
// deleting the token on their side.
//
// The agent's memory is NOT cleared here: it lives in another
// service (services/agent). web calls DELETE /api/v1/agent/conversation
// itself on logout — this service doesn't call other services.
func (h *AuthHandler) Logout(w http.ResponseWriter, r *http.Request) {
	log := logger.FromContext(r.Context())
	userID := middleware.GetUserID(r.Context())

	log.Info("user logged out",
		slog.String(logger.FieldUserID, userID),
		slog.String(logger.FieldAction, "logout_ok"),
	)

	respond.JSON(w, http.StatusOK, map[string]string{
		"message": "logged out successfully",
	})
}
