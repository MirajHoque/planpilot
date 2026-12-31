// Package loginlimit stops password guessing: after too many failed
// logins for one email, that email is blocked for a while (429).
//
//	login:fail:x@example.com = 3      (expires 15 min after the first failure)
//
//	failed login   →  INCR (+1) and EXPIRE NX (start the 15 min, once)
//	before a login →  GET: 5 or more? → blocked; TTL says for how long
//	good login     →  DEL (start again from 0)
package loginlimit

import (
	"context"
	"errors"
	"fmt"
	"time"

	"github.com/redis/go-redis/v9"
)

// Limiter counts failed logins per email in Redis
type Limiter struct {
	rdb         redis.Cmdable
	maxFailures int
	window      time.Duration
}

// New creates a Limiter: maxFailures failed logins within window block the email
func New(rdb redis.Cmdable, maxFailures int, window time.Duration) *Limiter {
	return &Limiter{rdb: rdb, maxFailures: maxFailures, window: window}
}

// NewClient connects to Redis at url (redis://:password@host:6379/0)
func NewClient(url string) (*redis.Client, error) {
	opts, err := redis.ParseURL(url)
	if err != nil {
		return nil, fmt.Errorf("loginlimit: REDIS_URL: %w", err)
	}
	opts.DialTimeout = 500 * time.Millisecond
	opts.ReadTimeout = 500 * time.Millisecond
	opts.WriteTimeout = 500 * time.Millisecond
	opts.MaxRetries = 1
	return redis.NewClient(opts), nil
}

func key(email string) string { return "login:fail:" + email }

// Blocked says how long email is still blocked; 0 means it may try
func (l *Limiter) Blocked(ctx context.Context, email string) (time.Duration, error) {
	failures, err := l.rdb.Get(ctx, key(email)).Int()
	if errors.Is(err, redis.Nil) { // no key: no failures in this window
		return 0, nil
	}
	if err != nil {
		return 0, fmt.Errorf("loginlimit: get: %w", err)
	}
	if failures < l.maxFailures {
		return 0, nil
	}

	ttl, err := l.rdb.TTL(ctx, key(email)).Result()
	if err != nil {
		return 0, fmt.Errorf("loginlimit: ttl: %w", err)
	}
	if ttl <= 0 { // expired just now
		return 0, nil
	}
	return ttl, nil
}

// Fail counts one failed login for email.
func (l *Limiter) Fail(ctx context.Context, email string) error {
	_, err := l.rdb.TxPipelined(ctx, func(pipe redis.Pipeliner) error {
		pipe.Incr(ctx, key(email))
		pipe.ExpireNX(ctx, key(email), l.window)
		return nil
	})
	if err != nil {
		return fmt.Errorf("loginlimit: count failure: %w", err)
	}
	return nil
}

// Reset forgets the failures of email, after a good login
func (l *Limiter) Reset(ctx context.Context, email string) error {
	if err := l.rdb.Del(ctx, key(email)).Err(); err != nil {
		return fmt.Errorf("loginlimit: reset: %w", err)
	}
	return nil
}

// Off is used when REDIS_URL is not set
type Off struct{}

// Blocked never blocks
func (Off) Blocked(context.Context, string) (time.Duration, error) { return 0, nil }

// Fail does nothing
func (Off) Fail(context.Context, string) error { return nil }

// Reset does nothing.
func (Off) Reset(context.Context, string) error { return nil }
