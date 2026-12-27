# syntax=docker/dockerfile:1.7
# ============================================================
# Multi-stage Dockerfile for the agent service (Python / FastAPI)
#
# Stage 1 (builder) — uv installs the dependencies and the agent
#                     package into /app/.venv (from uv.lock, exactly)
# Stage 2 (runtime) — a clean Python image + that .venv, nothing else
#
#   docker build -t todo-agent services/agent/
#   docker run --rm -p 8083:8083 \
#     --env-file services/agent/.env \
#     -e ENV=production \
#     -e DATABASE_URL=postgresql://agent:agent@host.docker.internal:5433/agent_db \
#     -e TODO_URL=http://host.docker.internal:8082 \
#     todo-agent
#
# ============================================================

ARG PYTHON_IMAGE=python:3.15.3-slim-trixie
ARG UV_IMAGE=ghcr.io/astral-sh/uv:0.13.7

FROM ${UV_IMAGE} AS uv

# ── Stage 1: Build ───────────────────────────────────────────
FROM ${PYTHON_IMAGE} AS builder

COPY --from=uv /uv /usr/local/bin/uv

ENV UV_COMPILE_BYTECODE=1 \
  UV_LINK_MODE=copy \
  UV_PYTHON_DOWNLOADS=never

WORKDIR /app

RUN --mount=type=cache,target=/root/.cache/uv \
  --mount=type=bind,source=uv.lock,target=uv.lock \
  --mount=type=bind,source=pyproject.toml,target=pyproject.toml \
  uv sync --locked --no-dev --no-install-project

COPY pyproject.toml uv.lock ./
COPY src ./src
RUN --mount=type=cache,target=/root/.cache/uv \
  uv sync --locked --no-dev --no-editable

# ── Stage 2: Runtime ─────────────────────────────────────────
FROM ${PYTHON_IMAGE} AS runtime

ARG VERSION=dev
ARG REVISION=unknown
LABEL org.opencontainers.image.title="todo-agent" \
  org.opencontainers.image.source="https://github.com/MirajHoque/todo-microservice" \
  org.opencontainers.image.version="${VERSION}" \
  org.opencontainers.image.revision="${REVISION}"

WORKDIR /app

RUN apt-get update \
  && apt-get upgrade -y --no-install-recommends \
  && rm -rf /var/lib/apt/lists/* \
  && rm -rf /usr/local/lib/python3*/site-packages/pip /usr/local/lib/python3*/site-packages/pip-* \
  /usr/local/lib/python3*/ensurepip /usr/local/bin/pip*

COPY --from=builder /app/.venv /app/.venv

ENV PATH="/app/.venv/bin:${PATH}" \
  PYTHONUNBUFFERED=1 \
  ENV=production \
  HOST=0.0.0.0 \
  PORT=8083

# non-root user.
USER 1000:1000

EXPOSE 8083

HEALTHCHECK --interval=30s --timeout=5s --start-period=10s --retries=3 \
  CMD ["python", "-c", "import urllib.request; urllib.request.urlopen('http://127.0.0.1:8083/health', timeout=3)"]

CMD ["python", "-m", "agent"]
