# PlanPilot

An AI-assisted task manager, built as microservices and running on
Kubernetes. You manage your tasks in a web app, or ask an AI agent to do
it for you ("plan my week", "mark the groceries as done") — the agent
works through the same APIs as the web app, with your login.

It started as a Go monolith and is being split into services one step at
a time, with the app working after every step (see
[docs/ROADMAP.md](docs/ROADMAP.md)).

## Architecture

```
                       browser
                          │
                 Envoy Gateway (Gateway API)
   ┌──────────────┬───────┴───────┬──────────────────┐
   │ /            │ /api/v1/auth  │ /api/v1/todos    │ /api/v1/agent
   ▼              ▼               ▼                  ▼
  web            auth            todo   ◀─ HTTP ──  agent ──▶ LLM (OpenRouter)
  Next.js        Go              Go     user's JWT  Python
                  │               │                  │
               auth_db         todo_db            agent_db
                  └──────── PostgreSQL ──────────────┘
```

| Service | Language | Responsibility | Database |
|---|---|---|---|
| `web` | Next.js, TypeScript | UI: login, tasks, chat with the agent | — |
| `auth` | Go | Register, login; the only service that issues JWTs | `auth_db` |
| `todo` | Go | Task CRUD; only verifies JWTs | `todo_db` |
| `agent` | Python, FastAPI | Orchestrator + todo and planner agents | `agent_db` |

Rules the code follows:

- **Database per service.** Each service has its own database and DB
  user, and can't connect to the others'. No shared tables.
- **No shared business code.** Services talk only over HTTP. The Go
  services share a small generic library (`libs/go`: logging, middleware,
  JWT checking, Postgres, health checks) — nothing that knows about users
  or tasks.
- **Independent deploys.** Own Dockerfile, image and Kubernetes
  Deployment per service.

## The AI agent

- **Agents as tools:** an orchestrator LLM delegates to a *todo agent*
  (creates, updates, deletes tasks) and a read-only *planner agent*.
- The agent has **no database access to tasks** — its tools call the todo
  service's HTTP API with the user's own JWT, so it can only do what the
  user could.
- **Memory in Postgres**, including tool calls and results, so any
  replica can continue any conversation.
- **Guardrails:** deleting needs the user's confirm click
  (human-in-the-loop), per-user rate limit and daily cost cap,
  prompt-injection hardening, token caps per agent.
- Any model through OpenRouter (currently Gemini Flash).

## Kubernetes

Plain YAML manifests in [deploy/k8s/](deploy/k8s/), tested on a local
minikube cluster:

- One entry point: **Gateway API** with **Envoy Gateway** (installed with
  its Helm chart); each service owns its `HTTPRoute`.
- All four services run with **2 replicas**, startup/readiness/liveness
  probes, and a read-only root filesystem.
- **PostgreSQL as a StatefulSet** with 3 pods: one primary and two
  streaming-replication standbys.
- Secrets (JWT secret, API key) are created from local `.env` files at
  deploy time — never stored in YAML.

## Tech stack

Go 1.26 (chi, pgx) · Python 3.15 (FastAPI, uv) · Next.js 16, React 19,
Tailwind CSS · PostgreSQL 18 · Docker, Docker Compose · Kubernetes
(minikube), Gateway API, Envoy Gateway, Helm · OpenRouter

## Run it

Three ways, from simplest to closest to production. Each service needs its
`.env`, copied from its `.env.example` (`web/.env.local` for the web app):
the same `JWT_SECRET` in auth, todo and agent, and an OpenRouter API key
for the agent.

**1. Natively**, one terminal per service — see [docs/LOCAL_DEV.md](docs/LOCAL_DEV.md):

```bash
make db                                   # PostgreSQL in Docker
cd services/auth  && make dev             # :8081
cd services/todo  && make dev             # :8082
cd services/agent && make dev             # :8083
cd web && npm install && npm run dev      # http://localhost:3000
```

**2. Docker Compose** — the whole system in containers:

```bash
make up        # http://localhost:3000
make down
```

**3. Kubernetes** (minikube, kubectl, Helm) — see [docs/K8S_LOCAL.md](docs/K8S_LOCAL.md):

```bash
make k8s-up        # start the cluster
make k8s-images    # build the images, load them into the cluster
make k8s-apply     # install Envoy Gateway, apply the manifests
make k8s-tunnel    # http://localhost
```

Tests: `make test` in `services/auth`, `services/todo` and
`services/agent` (the Go tests run against real test databases).

## Repository layout

```
services/auth     Go auth service
services/todo     Go task service
services/agent    Python agent service
web/              Next.js frontend
libs/go/          generic Go code shared by the Go services
deploy/k8s/       Kubernetes manifests
db/init.sql       creates one database + user per service
docs/             roadmap, local development, Kubernetes guide
```

## Status and next steps

Done: monolith split into four services, Docker Compose, local
Kubernetes with Gateway API. Next: Azure Kubernetes Service (ACR, Azure
PostgreSQL, Key Vault, cert-manager), then monitoring (Prometheus,
Grafana, Loki, Tempo) and CI/CD with GitHub Actions. Details in
[docs/ROADMAP.md](docs/ROADMAP.md).
