# syntax=docker/dockerfile:1.7
# ============================================================
# Multi-stage Dockerfile for the auth service
#
# Stage 1 (builder) — full Go toolchain, compiles the binary
# Stage 2 (runtime) — distroless, only the binary
#
#   docker build -f services/auth/Dockerfile \
#                --build-arg VERSION=$(git describe --tags --always) \
#                --build-arg REVISION=$(git rev-parse HEAD) -t todo-auth .
#
# ============================================================

# Images are pinned by digest

# ARG is like variable, but its only available during image build.
ARG GO_IMAGE=golang:1.26.3-alpine3.22@sha256:be93003ee861b3b91b6ebcb22678524947e0cd786c2df3f32af520006b1e54f5
ARG RUNTIME_IMAGE=gcr.io/distroless/static-debian13:nonroot@sha256:e2e927ec666bae08560abb3c55d0659eceabb657f56b6782ab500a9fc7f555e3

# ── Stage 1: Build ───────────────────────────────────────────
FROM --platform=$BUILDPLATFORM ${GO_IMAGE} AS builder

WORKDIR /src/services/auth

COPY libs/go/go.mod libs/go/go.sum /src/libs/go/
COPY services/auth/go.mod services/auth/go.sum ./
RUN --mount=type=cache,target=/go/pkg/mod \
  go mod download && go mod verify

COPY libs/go /src/libs/go
COPY services/auth .

ARG TARGETOS
ARG TARGETARCH
ARG VERSION=dev

RUN --mount=type=cache,target=/go/pkg/mod \
  --mount=type=cache,target=/root/.cache/go-build \
  CGO_ENABLED=0 GOOS=${TARGETOS} GOARCH=${TARGETARCH} \
  go build -trimpath \
  -ldflags="-s -w -X main.version=${VERSION}" \
  -o /out/auth \
  ./cmd/server

# ── Stage 2: Runtime ─────────────────────────────────────────
# distroless/static:non-root
# user (65532) — no shell, no package manager
FROM ${RUNTIME_IMAGE} AS runtime

ARG VERSION=dev
ARG REVISION=unknown
LABEL org.opencontainers.image.title="todo-auth" \
  org.opencontainers.image.source="https://github.com/MirajHoque/todo-microservice" \
  org.opencontainers.image.version="${VERSION}" \
  org.opencontainers.image.revision="${REVISION}"

WORKDIR /app

COPY --from=builder --chown=nonroot:nonroot /out/auth /app/auth

# Numeric UID so Kubernetes `runAsNonRoot` can verify it.
USER 65532:65532

EXPOSE 8081

HEALTHCHECK --interval=30s --timeout=5s --start-period=15s --retries=3 \
  CMD ["/app/auth", "healthcheck"]

ENTRYPOINT ["/app/auth"]