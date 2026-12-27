# syntax=docker/dockerfile:1.7
# ============================================================
# Multi-stage Dockerfile for the todo service
#
# Stage 1 (builder) — full Go toolchain, compiles the binary
# Stage 2 (runtime) — distroless, only the binary
#
#
#   docker build -f services/todo/Dockerfile \
#                --build-arg VERSION=$(git describe --tags --always) \
#                --build-arg REVISION=$(git rev-parse HEAD) -t todo-todo .
#
# ============================================================

ARG GO_IMAGE=golang:1.26.12-alpine3.25
ARG RUNTIME_IMAGE=gcr.io/distroless/static-debian13:nonroot

# ── Stage 1: Build ───────────────────────────────────────────
FROM --platform=$BUILDPLATFORM ${GO_IMAGE} AS builder

WORKDIR /src/services/todo

COPY libs/go/go.mod libs/go/go.sum /src/libs/go/
COPY services/todo/go.mod services/todo/go.sum ./
RUN --mount=type=cache,target=/go/pkg/mod \
  go mod download && go mod verify

COPY libs/go /src/libs/go
COPY services/todo .

ARG TARGETOS
ARG TARGETARCH
ARG VERSION=dev

RUN --mount=type=cache,target=/go/pkg/mod \
  --mount=type=cache,target=/root/.cache/go-build \
  CGO_ENABLED=0 GOOS=${TARGETOS} GOARCH=${TARGETARCH} \
  go build -trimpath \
  -ldflags="-s -w -X main.version=${VERSION}" \
  -o /out/todo \
  ./cmd/server

# ── Stage 2: Runtime ─────────────────────────────────────────
# distroless/static:non-root
# user (65532)
FROM ${RUNTIME_IMAGE} AS runtime

ARG VERSION=dev
ARG REVISION=unknown
LABEL org.opencontainers.image.title="todo-todo" \
  org.opencontainers.image.source="https://github.com/MirajHoque/todo-microservice" \
  org.opencontainers.image.version="${VERSION}" \
  org.opencontainers.image.revision="${REVISION}"

WORKDIR /app

COPY --from=builder --chown=nonroot:nonroot /out/todo /app/todo

# Numeric UID so Kubernetes `runAsNonRoot` can verify it
USER 65532:65532

EXPOSE 8082

HEALTHCHECK --interval=30s --timeout=5s --start-period=15s --retries=3 \
  CMD ["/app/todo", "healthcheck"]

ENTRYPOINT ["/app/todo"]