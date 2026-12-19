# PlanPilot

A Go monolith migrated step by step into microservices, now an
AI-assisted task planner running on Kubernetes (AKS).

You manage your tasks in a web app, or ask an AI agent to do it for you. The agent works through
the same APIs as the web app, with your login.

## Architecture

![PlanPilot architecture on AKS](assets/Architecture.png)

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
minikube cluster and on Azure Kubernetes Service (AKS):

- One entry point: **Gateway API** with **Envoy Gateway** (installed with
  its Helm chart); each service owns its `HTTPRoute`.
- All four services run with **2 replicas**, startup/readiness/liveness
  probes, and a read-only root filesystem.
- **PostgreSQL as a StatefulSet** with 3 pods: one primary and two
  streaming-replication standbys.
- Secrets (JWT secret, API key) are kept in Azure Key Vault.

## Tech stack

Go 1.26 (chi, pgx) · Python 3.15 (FastAPI, uv) · Next.js 16, React 19,
Tailwind CSS · PostgreSQL 18 · Docker, Docker Compose · Kubernetes
(minikube, AKS), Gateway API, Envoy Gateway, Helm · Prometheus, Grafana, Loki, Alloy · OpenRouter

## Run it

Each service needs its `.env`, copied from its `.env.example`
(`web/.env.local` for the web app): the same `JWT_SECRET` in auth, todo
and agent, and an OpenRouter API key for the agent.

Then start everything with Docker Compose:

```bash
docker volume create todo-pgdata
docker compose up -d --build --wait    # http://localhost:3000
docker compose down
```

Or on Kubernetes (minikube, kubectl, Helm):

1. Start a cluster: `minikube start -p todo`
2. Build the four images as `todo-<service>:local` (auth, todo, agent,
   web) and load each into the cluster with
   `minikube -p todo image load todo-<service>:local`.
3. Install [Envoy Gateway](https://gateway.envoyproxy.io/docs/install/install-helm/)
   v1.10.1 with Helm: first the CRDs (Gateway API and Envoy Gateway),
   then the controller in the `envoy-gateway-system` namespace.
4. Create the namespace, add the `jwt` (`JWT_SECRET`) and `openrouter`
   (`OPENROUTER_API_KEY`) secrets in the `todo` namespace, then load the
   DB init script and apply the manifests:

```bash
kubectl apply -f deploy/k8s/namespace.yaml
kubectl -n todo create configmap postgres-init --from-file=init.sql=db/init.sql
kubectl apply -f deploy/k8s/
```

5. Open the app: `minikube -p todo tunnel`, then http://localhost.

## Observability

Runs on AKS, Helm charts with values in
[deploy/aks/monitoring/](deploy/aks/monitoring/):

- **Metrics:** every service exposes `/metrics` with the same metric
  names (Go and Python), scraped by **Prometheus** (kube-prometheus-stack)
  through a `ServiceMonitor`.
- **Dashboards:** a **Grafana** dashboard kept as code
  ([planpilot.json](deploy/aks/monitoring/dashboards/planpilot.json)).
- **Logs:** **Alloy** collects pod logs on every node and ships them to
  **Loki**, searchable in Grafana.

Grafana on AKS:

**Cluster compute resources**, CPU and memory per namespace

![Kubernetes compute resources](assets/compute-resource.png)

**Kubelet**, running pods, containers and volumes

![Kubelet](assets/kubelet.png)

**Node Exporter**, CPU, load and memory per node

![Node Exporter](assets/node-exporter.png)

**Persistent volumes**, disk space and inode usage

![Persistent volumes](assets/persistent-volume.png)

## Repository layout

```
services/auth     Go auth service
services/todo     Go task service
services/agent    Python agent service
web/              Next.js frontend
libs/go/          generic Go code shared by the Go services
deploy/k8s/       Kubernetes manifests (minikube)
deploy/aks/       AKS manifests, TLS, Key Vault secrets, monitoring
db/init.sql       creates one database + user per service
compose.yaml      the whole system in Docker Compose
assets/           README images
```
