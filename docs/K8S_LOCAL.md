# Local Kubernetes

The third way to run the system (after native and compose, see
`docs/LOCAL_DEV.md`): a real Kubernetes cluster on your laptop, built
in step 4 of the roadmap, one piece at a time.

**Where we are (step 4d, done):** the whole system runs in the
cluster — Postgres, auth, todo, the agent and web — behind one entry
point, a **Gateway** (Envoy Gateway). Run `make k8s-tunnel` and open
http://localhost.

## The commands

```bash
make k8s-up        # start the cluster (first time: a few minutes)
make k8s-images    # build the four service images and copy them into the cluster
make k8s-apply     # install Envoy Gateway, send our YAML files to the cluster, wait until every pod is ready
make k8s-status    # what is running? (incl. the Gateway and its routes)
make k8s-tunnel    # open the app: http://localhost (keep it running; Ctrl+C stops)
make k8s-forward   # tunnels to single services, for curl (localhost:13000, :18081–18083)
make k8s-psql      # psql shell in the cluster's Postgres — try \l
make k8s-down      # stop the cluster; everything is kept
make k8s-delete    # delete the cluster and its data
```

The first time: `make k8s-up`, `make k8s-images`, `make k8s-apply`,
`make k8s-tunnel` (in its own terminal, keep it open), then open
http://localhost and register — the cluster has its own database, so
your usual account isn't there.

After changing code: `make k8s-images` again (it replaces the pods;
only one service: `make k8s-images K8S_SERVICES=agent`).
After changing a YAML file: `make k8s-apply` again.

## What a cluster is, and which one we use

Kubernetes is a program that keeps containers running: you describe
what you want in YAML files ("one Postgres, with a 1Gi disk"), and it
makes that true — and keeps it true when a container crashes.

A real cluster is many machines. **minikube** gives you a one-machine
cluster in a small virtual machine on your Mac. It behaves like the
real thing, so the same files will work on AKS in step 5.

We use our own minikube *profile* called `todo`
(`minikube start -p todo`). A profile is a separate cluster, so the
default `minikube` cluster you already had is not touched.

`kubectl` is the command-line tool for any cluster. It keeps a list of
clusters it knows ("contexts"); `kubectl config get-contexts` shows
them, and the `*` marks the current one. `make k8s-up` makes `todo`
the current context. The Makefile always passes `--context todo`
anyway, so its commands can never land in another cluster.

## The files

```
deploy/k8s/
├── namespace.yaml      the "todo" namespace
├── storageclass.yaml   StorageClass standard-retain: what kind of disk the PVCs get
├── postgres.yaml       Secret + ConfigMap (scripts) + headless Service + StatefulSet
├── gateway.yaml        GatewayClass envoy + Gateway todo: the one entry point (step 4d)
├── auth.yaml           ConfigMap + Secret (database) + Deployment + Service + HTTPRoute
├── todo.yaml           the same for todo
├── agent.yaml          the same for the agent
└── web.yaml            ConfigMap (the three addresses) + Deployment + Service + HTTPRoute
```

Envoy Gateway itself (the program behind the Gateway) is not in this
folder: `make k8s-apply` installs it first with **Helm**, from the
official charts, at the version pinned in the Makefile
(`ENVOY_GATEWAY_VERSION`). Helm is the package manager of Kubernetes:
a *chart* is a package of YAML templates, and one install of it is a
*release* (ours is called `eg`). It is the standard way to install
third-party tools; our own services stay plain YAML.

```bash
# what `make k8s-gateway` runs (make k8s-apply runs it first):
# 1. the CRDs (Gateway API + Envoy Gateway's own) — applied every time,
#    because Helm itself would install CRDs once and never update them
helm --kube-context todo template eg oci://docker.io/envoyproxy/gateway-crds-helm --version v1.10.1 \
  --set crds.gatewayAPI.enabled=true --set crds.envoyGateway.enabled=true \
  | kubectl --context todo apply --server-side --force-conflicts -f -
# 2. the controller — installs the first time, updates after that
helm --kube-context todo upgrade --install eg oci://docker.io/envoyproxy/gateway-helm --version v1.10.1 \
  -n envoy-gateway-system --create-namespace --skip-crds

helm --kube-context todo list -A   # → eg   envoy-gateway-system   deployed   gateway-helm-v1.10.1
```

Three objects are not in any file, because `make k8s-apply` makes them
from files you already have:

| Object | Made from | Why not a YAML file |
|---|---|---|
| ConfigMap `postgres-init` | `db/init.sql` | The SQL stays in one place |
| Secret `jwt` | the `JWT_SECRET` line of `services/auth/.env` | A real secret never goes in git |
| Secret `openrouter` | the `OPENROUTER_API_KEY` line of `services/agent/.env` | The same |

## Postgres: one primary, two standbys

Postgres runs as a StatefulSet with three pods, to learn what a
StatefulSet is for. Three plain Postgres pods would be three unrelated
databases (each pod gets its own empty disk), so they are set up as
**streaming replication**:

```
postgres-0   primary   accepts writes; runs db/init.sql on its first start
postgres-1   standby   started as a copy of postgres-0, follows it, read-only
postgres-2   standby   the same
```

- Pods start in order, each after the previous one is ready. A
  standby's **init container** (`clone-from-primary.sh`) copies the
  primary with `pg_basebackup` onto its empty disk before Postgres
  starts; after a restart it sees the data and skips the copy.
- The **headless Service** `postgres` gives each pod its own DNS name
  (`postgres-0.postgres`); the standbys find the primary by it.
- **Writes go to `postgres-0.postgres:5432`**, the primary's own name
  (the services use it from step 4b). Plain `postgres` answers with
  all three pods' IPs, so a client could land on a read-only standby.
- The disks come from the **StorageClass `standard-retain`**: deleting a
  PVC keeps the disk (`kubectl get pv` → `Released`), so you delete
  old disks yourself.
- **No failover:** if postgres-0 is down, nothing can write until the
  StatefulSet has restarted it. Automatic failover is what operators
  (CloudNativePG) add — and on AKS, Azure's managed Postgres does it.

See it work:

```bash
kubectl -n todo exec postgres-0 -- psql -U todo -d todo -c "select client_addr, state from pg_stat_replication"   # two standbys, streaming
kubectl -n todo exec postgres-1 -- psql -U todo -d todo -c "select pg_is_in_recovery()"                            # t = standby
kubectl -n todo exec postgres-0 -- psql -U todo -d todo -c "create table hello(msg text); insert into hello values ('hi')"
kubectl -n todo exec postgres-2 -- psql -U todo -d todo -c "select * from hello"                                   # copied already
kubectl -n todo exec postgres-1 -- psql -U todo -d todo -c "insert into hello values ('x')"                        # ERROR: read-only
kubectl -n todo logs postgres-1 -c clone-from-primary                                                              # what the init container did
```

Plain YAML files, nothing else: `make k8s-apply` is three
`kubectl apply` commands (open the `Makefile` to read them).

1. `kubectl apply -f deploy/k8s/namespace.yaml` — the namespace first,
   because everything else goes into it.
2. A ConfigMap called `postgres-init`, made directly from `db/init.sql`
   with `kubectl create configmap --from-file`. That way the SQL is not
   copied into a YAML file: `make db`, compose and the cluster all use
   the same `db/init.sql`.
3. `kubectl apply -f deploy/k8s/` — every YAML file in the folder.

`apply` means "make the cluster look like these files", so running it
again is safe: unchanged things are left alone.

(Tools like Kustomize or Helm help when the same files must differ
between clusters, for example local and AKS. We don't need that yet —
it can come with step 5.)

## auth and todo: Deployments

Each Go service is four objects (read `deploy/k8s/auth.yaml`, every
line is explained there):

| Object | auth | What it is |
|---|---|---|
| ConfigMap | `auth-config` | Plain settings: `PORT`, `ENV=production`, log level, … |
| Secret | `auth-db` | `DATABASE_URL` — it contains a password |
| Deployment | `auth` | Two identical pods running the `todo-auth:local` image |
| Service | `auth` | One address, `auth:8081`, in front of both pods |

All keys of the ConfigMap and the Secrets become environment variables
(`envFrom`) — exactly what the Go config package already reads. Same
code as `make dev`; only the source of the settings changed.

### Deployment vs StatefulSet, side by side

You now have both kinds in the cluster:

```bash
make k8s-status
#  auth-5bc987d787-n4swm   ← Deployment: random names, no own disk, any pod will do
#  postgres-0              ← StatefulSet: fixed names, own disk each
```

And both kinds of Service: `postgres` is **headless** (one DNS name
per pod, because it matters which pod you reach — writes must go to
the primary), `auth` and `todo` are **normal** (one virtual IP, and
Kubernetes spreads the requests over the ready pods, because any pod
will do). That is why `DATABASE_URL` says `postgres-0.postgres`, while
the agent will later simply call `http://todo:8082`.

### Where the images come from

The cluster runs in its own virtual machine and cannot see your Mac's
Docker images; they are on no registry yet (ACR comes in step 5). So
`make k8s-images` builds them with `docker build` and copies them in
with `minikube image load`. In the YAML, `imagePullPolicy: Never`
means "use the copy in the cluster, never try to download it".

### The three probes

| Probe | Question | When it fails |
|---|---|---|
| `startupProbe` (`/health`) | Have you finished starting? | Keep waiting (up to 90s); the other probes don't run yet |
| `readinessProbe` (`/health/ready`) | May I send you traffic? Checks the database too | The Service skips this pod — it is **not** restarted |
| `livenessProbe` (`/health`) | Are you still alive? | 3 failures in a row → the container is restarted |

Why liveness does *not* check the database: if Postgres is down for a
moment, restarting every service pod helps nobody. The pods go "not
ready" instead and come back by themselves.

Why the startup probe: all pods start at the same moment, and auth
and todo are usually up before Postgres is. They now wait for it (up
to 60s, `Wait` in `libs/go/postgres`) instead of crashing, but while
waiting they don't answer HTTP yet — without a startup probe, the
liveness probe would call that "dead" after 30s and restart them.

### Two copies at once

Both pods of a service start together, so both would run the same
new migration at the same time and one would crash. The shared
migration runner takes a Postgres *advisory lock* first: one pod
migrates, the other waits and then finds nothing left to do. On the
very first start (a new cluster) you see it in the logs — one pod says
`migration applied`, the other `database schema is up to date`:

```bash
kubectl -n todo logs deployment/auth      # one of the two pods
kubectl -n todo logs -l app=auth --prefix --tail=-1 | grep -i "migration\|schema"   # both pods
```

### Try it

```bash
make k8s-forward          # leave it running; in a second terminal:

curl localhost:18082/health/ready
TOKEN=$(curl -s -X POST localhost:18081/api/v1/auth/register \
  -H 'Content-Type: application/json' \
  -d '{"email":"me@example.com","password":"a-long-password","name":"Me"}' \
  | sed -E 's/.*"token":"([^"]+)".*/\1/')
curl -X POST localhost:18082/api/v1/todos -H "Authorization: Bearer $TOKEN" \
  -H 'Content-Type: application/json' -d '{"title":"from the cluster"}'
curl localhost:18082/api/v1/todos -H "Authorization: Bearer $TOKEN"
```

`port-forward` is a tunnel from a port on your laptop to the Service,
for trying things out. It always sticks to **one** pod (if that pod is
deleted, restart the forward). Real traffic comes in through the
Gateway instead (see "The Gateway" below) — the same `curl` commands
work with `http://localhost/api/v1/...` while `make k8s-tunnel` runs.

### Watch Kubernetes fix things

```bash
kubectl -n todo delete pod -l app=todo --wait=false   # "kill" both todo pods
kubectl -n todo get pods -w                           # new ones start at once (Ctrl+C)

kubectl -n todo scale deployment todo --replicas=3    # a third copy
kubectl -n todo scale deployment todo --replicas=2    # back (next apply resets it anyway)
```

## agent and web: the whole system

`agent.yaml` is built like `auth.yaml`. `web.yaml` is smaller: web
has no database and no secrets, only a ConfigMap with the three
addresses its `proxy.ts` forwards to (used by the native run and
compose; in the cluster the Gateway does that job since step 4d).

```
browser ── localhost (tunnel) ──▶ Gateway ──▶ web:3000      pages
                                          ──▶ auth:8081     /api/v1/auth/...
                                          ──▶ todo:8082     /api/v1/todos/...
                                          ──▶ agent:8083    /api/v1/agent/... ──▶ todo:8082
                                                                              ──▶ OpenRouter (internet)
```

Everything after the Gateway happens inside the cluster, by Service
name — the same names compose used (`http://todo:8082`), which is why
the services need no code change.

Open http://localhost, register, add a todo, and chat. Then watch the
pods do the work:

```bash
kubectl -n todo logs -l app=web --tail=5      # the page loads
kubectl -n todo logs -l app=agent --tail=5    # the chat, and its calls to todo
```

### Two agent pods, one memory

A chat's history, the pending "Confirm" deletes and the rate limits
all live in Postgres, not inside the agent process. So it doesn't
matter which agent pod answers — try it:

```bash
# 1. in the chat: "Remember the code word: mango"
kubectl -n todo logs -l app=agent --prefix --tail=-1 --since=1m | grep agent/chat   # which pod answered
kubectl -n todo delete pod <that pod>                              # gone
# 2. in the chat: "What was the code word?"  → "Mango", from the other pod
```

This is why the roadmap said "agent memory in Postgres, so any
replica can serve any request" back in step 2.

### Which pod gets the requests

A normal Service spreads **connections**, not single requests: a
client that keeps one connection open and reuses it always lands on the
same pod. That is what happened before step 4d (web forwarded every API
call over one reused connection, so one agent pod did all the chats),
and it still happens for the agent's own calls to `todo:8082`.

The Gateway is different: Envoy sends **each request** to a ready pod
of its own choosing — register can land on one auth pod and the login
right after on the other. Envoy's access log shows it (see "The
Gateway" below). Request-by-request balancing *between* services
(agent → todo) needs a service mesh (Linkerd, on the roadmap under
"Later").

### The secrets

The agent gets four sets of environment variables: its ConfigMap,
`agent-db` (its database address), `jwt` and `openrouter`. The last
two come from your `.env` files via `make k8s-apply`. Check that one
arrived without printing it:

```bash
kubectl -n todo get secret openrouter    # DATA 1 = one key inside
```

After changing `OPENROUTER_API_KEY` in `services/agent/.env`: run
`make k8s-apply`, then `kubectl -n todo rollout restart deployment/agent`.

## The Gateway: one entry point

Until step 4c the browser reached the cluster through `port-forward`,
a developer tunnel to one web pod that broke whenever that pod was
replaced. A real cluster has **one front door** that routes every
request to the right Service. Kubernetes' standard for that is the
**Gateway API** (the successor of Ingress).

### Three kinds of objects

| Object | Ours | What it says | Who owns it |
|---|---|---|---|
| `GatewayClass` | `envoy` | *Which program* does the routing: Envoy Gateway | the cluster (no namespace), in `gateway.yaml` |
| `Gateway` | `todo` | *The door*: listen for HTTP on port 80 | `gateway.yaml` |
| `HTTPRoute` | `web`, `auth`, `todo`, `agent` | *Which path* goes to *which Service* | each service's own YAML, next to its Service |

The routes live with their services on purpose: a service brings its
own route, so it deploys independently (ROADMAP rule 5), and nobody
edits one shared routing file.

The Gateway API is only the standard — these object types. The program
that does the work is **Envoy Gateway**: it watches our Gateway and
routes, and runs an **Envoy proxy** (pod `envoy-todo-todo-…` in the
namespace `envoy-gateway-system`) configured from them. We use Envoy
Gateway here and on AKS (step 5), so the same files work in both
places (see Decisions in `docs/ROADMAP.md`).

### How a request finds its Service

```
GET http://localhost/api/v1/todos
 │  make k8s-tunnel: localhost:80 → the Envoy proxy's LoadBalancer Service
 ▼
Envoy proxy ── which route has the LONGEST prefix matching the path?
 │               /api/v1/todos  (todo's route)   ✓ longest
 │               /              (web's route)    matches too, but shorter
 ▼
Service todo:8082 ──▶ one of the two todo pods (Envoy picks one per request)
```

Web's route is `/`, so it gets everything no other route claims: the
pages, JavaScript, images — and unknown `/api/...` paths, which web's
`proxy.ts` answers with a JSON 404, as before.

### Why `make k8s-tunnel`

Envoy's proxy sits behind a Service of **type LoadBalancer**. In a
cloud, the cloud gives such a Service a public IP (on AKS: an Azure
Load Balancer). minikube has no cloud, so the Service waits:

```bash
kubectl -n envoy-gateway-system get services   # EXTERNAL-IP <pending>
kubectl -n todo get gateway                    # PROGRAMMED False (AddressNotAssigned)
```

`minikube tunnel` plays the cloud's part: it gives the LoadBalancer
the address `127.0.0.1`, so http://localhost reaches the Gateway, and
the Gateway turns `PROGRAMMED True`. Keep it running in its own
terminal. Unlike `port-forward` it is not tied to one pod: when pods
are replaced (`make k8s-images`, a crash), the Gateway simply sends
traffic to the new ones — no restart of the tunnel needed.

### Time limits

A chat message can take several LLM calls (30–45 s with Gemini Flash),
so the agent's route sets `timeouts.request: 150s`: how long the
Gateway waits for the whole answer before it returns `504`. The other
routes set nothing, so Envoy's own default applies: **15 s** — plenty
for auth, todo and pages (milliseconds), far too short for a chat.
Rule of thumb: an outer layer
must wait **longer** than the layers inside it, or the user gets a
vague error while the work is still running.

```
browser ─▶ Gateway (agent route 150 s) ─▶ agent ─▶ one LLM call (60 s, LLM_TIMEOUT_SECONDS)
                                                ─▶ todo API call (10 s, API_TIMEOUT_SECONDS)
(native run and compose: browser ─▶ web proxy.ts (120 s, web/next.config.ts) ─▶ agent)
```

### See it work

```bash
kubectl -n todo get gateway,httproute                       # PROGRAMMED True, four routes
kubectl -n todo describe httproute agent                    # Accepted + ResolvedRefs = found its Service
kubectl -n envoy-gateway-system logs -l gateway.envoyproxy.io/owning-gateway-name=todo -c envoy --tail=5
#   one JSON line per request: the path ("x-envoy-origin-path"), the pod that
#   answered ("upstream_host": its IP and port) and the status ("response_code")
kubectl -n todo get pods -o wide                            # match those IPs to pods
```

Restart a service while you keep reloading the page — nothing breaks,
because the Gateway only sends traffic to ready pods:

```bash
kubectl -n todo rollout restart deployment/web
```

## The same thing in compose and in Kubernetes

Every file has comments; here is the map from what you already know:

| compose.yaml | Kubernetes | What it is |
|---|---|---|
| the project name `todo` | `Namespace` todo | A "folder" for everything of ours |
| `image:` + container settings | a **pod**, created by a `StatefulSet` (Postgres) or a `Deployment` (auth, todo, agent, web) | The running container |
| the service name as hostname (`postgres`, `todo`) | a `Service` with that name | A fixed address in front of pods |
| `env_file:` + `environment:` | `ConfigMap` (plain settings) + `Secret` (passwords), via `envFrom` | Settings handed to the container |
| the named volume | `PersistentVolumeClaim` | A disk that outlives the container |
| `build:` | `make k8s-images` (build on the Mac, copy into the cluster) | Where the image comes from |
| `healthcheck:` | `readinessProbe`, plus `livenessProbe` and `startupProbe` | "Ready for traffic?", "alive?", "started?" |
| mounting `db/init.sql` | a `ConfigMap` made from `db/init.sql` | The same SQL file, in one place |
| `ports:` (`3000:3000`) + web's `proxy.ts` | `Gateway` + `HTTPRoute`s (and `make k8s-tunnel` locally) | How the browser gets in, and which service answers which path |

The biggest difference: in compose *you* start containers. In
Kubernetes you only say what should exist, and a controller creates
the pods. Try it:

```bash
kubectl -n todo delete pod postgres-0   # "kill" the database
make k8s-status                         # a new postgres-0 is already starting
make k8s-psql                           # …with the same data: the disk was kept
```

## Looking around

```bash
kubectl -n todo get pods                     # the pods
kubectl -n todo describe pod postgres-0      # everything about one pod; "Events" at the end says what went wrong
kubectl -n todo logs postgres-0              # its logs (like docker logs)
kubectl -n todo get all                      # most object kinds at once
kubectl get namespaces                       # ours and the cluster's own (kube-system, …)
```

`-n todo` means "in the todo namespace". Without it kubectl looks in
`default`, which is empty.

## Good to know

- The cluster's Postgres is a **separate, empty database**. Your
  accounts and todos from `make db` / `make up` live in the Docker
  volume `todo-pgdata`, which the cluster cannot see. That is fine:
  the cluster is for learning Kubernetes, not for your data.
- The cluster uses none of the ports of the other two ways, so it can
  run next to them. Its virtual machine may use up to 4 GB of memory
  and 2 CPUs: `make k8s-down` when you don't need it.
- Right after `make k8s-up`, pods can show `Unknown` or `0/1` for
  half a minute while the cluster starts. Run `make k8s-status` again.
- `db/init.sql` only runs on an empty disk. To start over:
  `make k8s-delete`, `make k8s-up`, `make k8s-images`, `make k8s-apply`.
- The disk settings in the StatefulSet (`volumeClaimTemplates`) can't
  be changed in place. To change them: `kubectl -n todo delete
  statefulset postgres`, delete the PVCs, then the released PVs
  (`kubectl get pv`), and apply again — the data is gone then.
- With `Retain`, deleting the PV object does not delete the data: the
  folder stays in the VM, and minikube names it after the namespace and
  PVC (`/tmp/hostpath-provisioner/todo/data-postgres-0`). A new PVC with
  the same name would get the OLD data back. To really start empty:
  `minikube ssh -p todo -- sudo rm -rf /tmp/hostpath-provisioner/todo`
  (only while no Postgres pods exist).
- A pod in `ErrImageNeverPull`: its image is not in the cluster (for
  example after `make k8s-delete`). Run `make k8s-images`.
- auth or todo pods `Running` but `0/1` for a while: they are waiting
  for Postgres (`kubectl -n todo logs -l app=auth` shows "database not
  reachable yet, retrying"). Normal on the first start, while the
  cluster downloads the Postgres image.
- `make k8s-images` hanging on "copy into the cluster" for minutes
  (seen once, right after the cluster had started): press Ctrl+C and
  run it again.
- `JWT_SECRET` (and `OPENROUTER_API_KEY`) in the cluster come from the `.env` files. After
  changing it there, run `make k8s-apply` and then
  `kubectl -n todo rollout restart deployment/auth deployment/todo deployment/agent`
  (pods read environment variables only when they start).
- http://localhost doesn't load: is `make k8s-tunnel` running? Then
  `make k8s-status`: the Gateway should be `PROGRAMMED True`, and the
  `envoy-todo-todo-…` pod `2/2 Running`. Something else on your laptop
  using port 80 (another web server) also blocks it.
- A chat answer that ends in `504` / "upstream request timeout": the
  agent took longer than its route's 150 s. Raise `timeouts.request` in
  `agent.yaml` (and keep it above the agent's own limits).
- Envoy Gateway adds two pods (the controller and one Envoy proxy) and
  about 0.8 GB of memory requests to the cluster (256 MiB + 512 MiB +
  32 MiB) — the biggest single user of memory now.
- `kubectl logs -l app=…` (several pods at once) shows only the **last
  10 lines** of each pod, and the probes write a line every few
  seconds. Add `--tail=-1` for everything, and `--prefix` to see which
  pod wrote each line.
