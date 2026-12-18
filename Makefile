# ============================================================
# Root Makefile — runs the database and helps run each service.
# Each service also has its own Makefile in services/<name>/.
#
# Day to day we run every service natively, one terminal each,
# so you see how they start, log and find each other.
# Only Postgres runs in Docker.
#
#   make db                      → start Postgres (plain docker run)
#                                  + create each service's user/database
#   make svc SERVICE=todo CMD=dev → run one service natively
#   make psql-auth               → psql shell in the auth service's database (auth_db)
#   make psql-todo               → psql shell in the todo service's database (todo_db)
#   make psql-agent              → psql shell in the agent's database (agent_db)
#   make psql                    → psql shell as the server's admin user (sees every database)
#   make db-stop                 → stop Postgres (data is kept)
#   make db-reset                → delete Postgres and all its data
#
# The second way: everything in containers (compose.yaml).
# Same ports and same data, so stop the native terminals first.
#   make up                      → build + start Postgres and all four services
#   make ps                      → what is running, and is it healthy?
#   make logs                    → follow all logs (make logs SERVICE=auth for one)
#   make down                    → stop and remove the containers (data is kept)
#
# The third way (step 4): a local Kubernetes cluster.
#   make k8s-up                  → start the minikube cluster "todo"
#   make k8s-images              → build the four service images, copy them into the cluster
#   make k8s-apply               → install Envoy Gateway + apply the YAML files in deploy/k8s/
#   make k8s-status              → what runs in the cluster?
#   make k8s-tunnel              → open the app through the Gateway: http://localhost
#   make k8s-forward             → tunnels to single services, for curl (localhost:13000 / :1808x)
#   make k8s-psql                → psql shell in the cluster's Postgres (admin)
#   make k8s-down                → stop the cluster (everything is kept)
#   make k8s-delete              → delete the cluster and its data
#
# The fourth way (step 5): AKS, with the YAML in deploy/aks/.
#   make aks-start / aks-stop    → start / stop the AKS cluster (stop it when idle: credit)
#   make aks-images              → build the images, push them to ACR
#   make aks-apply               → install cert-manager + Envoy Gateway, apply deploy/aks/
#   make aks-status              → what runs in AKS?
#   make aks-psql                → psql shell in AKS's Postgres (admin)
# ============================================================

SERVICE ?= todo
CMD     ?= build

# ── Local Postgres settings ──────────────────────────────────
# Local-only credentials — this database is never reachable from
# outside your machine. Host port 5433 because a Postgres installed
# on the Mac already uses 5432. services/<name>/.env points here.
#
# DB_USER / DB_NAME are the server's ADMIN user and its default
# database (named "todo" since the monolith days). No service logs in
# with them: each service has its own user + database (db/init.sql).
# The admin is only used by this Makefile, to create those.
DB_CONTAINER := todo-postgres
DB_IMAGE     := postgres:18-alpine
DB_VOLUME    := todo-pgdata
DB_PORT      := 5433
DB_USER      := todo
DB_PASSWORD  := todo
DB_NAME      := todo

.PHONY: db db-init db-stop db-reset psql psql-auth psql-todo psql-agent up down ps logs svc help

## db: start Postgres in Docker (creates it the first time) and wait until ready
#  First run: `docker run` downloads the image (if needed) and creates the
#  container; Postgres then creates the user + database from the -e vars.
#  Later runs: the container already exists, so `docker start` just starts it.
#  -v names the volume, so data survives deleting the container.
db:
	@docker start $(DB_CONTAINER) >/dev/null 2>&1 || \
	docker run -d --name $(DB_CONTAINER) \
		-e POSTGRES_USER=$(DB_USER) \
		-e POSTGRES_PASSWORD=$(DB_PASSWORD) \
		-e POSTGRES_DB=$(DB_NAME) \
		-p $(DB_PORT):5432 \
		-v $(DB_VOLUME):/var/lib/postgresql \
		--health-cmd "pg_isready -U $(DB_USER) -d $(DB_NAME)" \
		--health-interval 5s \
		$(DB_IMAGE) >/dev/null
	@echo "→ Waiting for Postgres..."
	@until docker exec $(DB_CONTAINER) pg_isready -U $(DB_USER) -d $(DB_NAME) >/dev/null 2>&1; do sleep 1; done
	@echo "✓ Postgres ready on localhost:$(DB_PORT) (user/password/db: $(DB_USER))"
	@$(MAKE) --no-print-directory db-init

## db-init: create each service's user + database (safe to re-run; see db/init.sql)
db-init:
	@docker exec -i $(DB_CONTAINER) psql -q -v ON_ERROR_STOP=1 -U $(DB_USER) -d postgres < db/init.sql
	@echo "✓ Databases ready: auth_db (user auth), todo_db (user todo_svc), agent_db (user agent) — each with a _test twin"

## db-stop: stop Postgres (data stays in the volume)
db-stop:
	docker stop $(DB_CONTAINER)

## db-reset: delete the Postgres container AND its data volume
db-reset:
	-docker rm -f $(DB_CONTAINER)
	-docker volume rm $(DB_VOLUME)

## psql: open a psql shell as the server's admin user (try \l to list all databases, \c auth_db to switch)
psql:
	docker exec -it $(DB_CONTAINER) psql -U $(DB_USER) -d $(DB_NAME)

## psql-todo: open a psql shell in the todo service's database, as its user
psql-todo:
	docker exec -it $(DB_CONTAINER) psql -U todo_svc -d todo_db

## psql-auth: open a psql shell in the auth service's database, as the auth user
psql-auth:
	docker exec -it $(DB_CONTAINER) psql -U auth -d auth_db

## psql-agent: open a psql shell in the agent's database, as the agent user
psql-agent:
	docker exec -it $(DB_CONTAINER) psql -U agent -d agent_db

## up: build and start the whole system in containers (compose.yaml)
#  1. Stop the `make db` Postgres if it runs: compose starts its own
#     Postgres on the same port with the same data volume, and two
#     servers must never share one data folder.
#  2. Make sure the data volume exists (does nothing if it does).
#  3. --build rebuilds the images whose code changed; -d = in the
#     background; --wait = come back only when every container is
#     running and healthy (or show which one failed).
up:
	@docker stop $(DB_CONTAINER) >/dev/null 2>&1 && echo "→ Stopped the 'make db' Postgres ($(DB_CONTAINER)); compose runs its own on the same data" || true
	@docker volume create $(DB_VOLUME) >/dev/null
	docker compose up -d --build --wait
	@echo "✓ Everything is up: http://localhost:3000   (make ps · make logs · make down)"

## down: stop and remove the compose containers (the data volume is kept)
down:
	docker compose down
	@echo "✓ Stopped. To run natively again: make db, then make dev in each service"

## ps: list the compose containers and their health
ps:
	docker compose ps

## logs: follow the compose logs — all services, or one: make logs SERVICE=auth
#  (not $(SERVICE): that defaults to "todo" for `make svc`)
logs:
	docker compose logs -f $(if $(filter command line,$(origin SERVICE)),$(SERVICE))

# ── Local Kubernetes (minikube) ──────────────────────────────
# minikube runs a one-node Kubernetes cluster on your Mac. We use our
# own PROFILE (= our own cluster) called "todo", so a cluster you
# already have (the default profile "minikube") is never touched.
#
# kubectl talks to whichever cluster the "current context" points
# at. Every command here names the context explicitly, so it can
# never hit another cluster by accident (later there will be AKS too).
#
# Order the first time:  make k8s-up → make k8s-images → make k8s-apply → make k8s-tunnel
K8S_PROFILE := todo
K8S_DIR     := deploy/k8s
KUBECTL     := kubectl --context $(K8S_PROFILE)
# Our four services. Each one has deploy/k8s/<name>.yaml and an image todo-<name>:local.
K8S_SERVICES := auth todo agent web
# Envoy Gateway: the program behind our Gateway (deploy/k8s/gateway.yaml).
# Pinned, so every run and every machine installs exactly the same
# version. To upgrade: change it here, then make k8s-apply.
# Releases: https://github.com/envoyproxy/gateway/releases
ENVOY_GATEWAY_VERSION := v1.10.1
KPS_VERSION           := 96.8.1
KPS_CHART             := oci://ghcr.io/prometheus-community/charts/kube-prometheus-stack

.PHONY: k8s-up k8s-images k8s-gateway k8s-monitoring k8s-prometheus k8s-apply k8s-check-images k8s-env-secrets k8s-deploy k8s-status k8s-tunnel k8s-forward k8s-psql k8s-down k8s-delete

## k8s-up: start the local Kubernetes cluster (creates it the first time; takes a few minutes then)
k8s-up:
	minikube start -p $(K8S_PROFILE)
	@echo "✓ Cluster '$(K8S_PROFILE)' is running. Next: make k8s-images, then make k8s-apply"

## k8s-images: build the service images and copy them into the cluster (again after code changes)
#  The cluster runs in its own virtual machine: it can't see the images
#  on your Mac, and they are on no registry yet (ACR comes in step 5).
#  So: `docker build` on the Mac (tag "local", see imagePullPolicy:
#  Never in auth.yaml), then `minikube image load` copies the image in.
#  If the Deployments already exist, `rollout restart` replaces their
#  pods one by one, so they start the new image.
#  Build folders (the same as compose.yaml): the Go services from the
#  repo root (they need libs/go), the agent and web from their own folder.
#  Only one service: make k8s-images K8S_SERVICES=agent
# Docker build arguments per service, for the shell loops below.
SVC_BUILD = case $$svc in \
		auth|todo) build="-f services/$$svc/Dockerfile ." ;; \
		agent)     build="services/agent" ;; \
		web)       build="web" ;; \
	esac

k8s-images:
	@for svc in $(K8S_SERVICES); do \
		$(SVC_BUILD); \
		echo "→ $$svc: build"; \
		docker build -q -t todo-$$svc:local $$build >/dev/null || exit 1; \
		echo "→ $$svc: copy into the cluster"; \
		minikube -p $(K8S_PROFILE) image load --overwrite=true todo-$$svc:local || exit 1; \
		if $(KUBECTL) -n todo get deployment $$svc >/dev/null 2>&1; then \
			$(KUBECTL) -n todo rollout restart deployment/$$svc; \
		fi; \
	done
	@echo "✓ Images are in the cluster. Next (first time): make k8s-apply"

## k8s-gateway: install (or update) Envoy Gateway in the cluster with Helm — make k8s-apply runs it first
#  Helm is the package manager of Kubernetes. A "chart" is a package of
#  YAML templates plus settings ("values"); one install of a chart is a
#  "release" — ours is called eg. Helm remembers each release:
#  `helm list -A` shows what is installed at which version, and
#  `helm uninstall eg -n envoy-gateway-system` removes all of it.
#  The charts come from a container registry (oci://…), like images,
#  so no `helm repo add` is needed.
#
#  Two steps, both with the official Envoy Gateway charts:
#   1. The CRDs — the object types Gateway, HTTPRoute, … (Gateway API)
#      and Envoy Gateway's own ones. Without them the cluster doesn't
#      know what a "Gateway" is, so this must happen BEFORE our
#      gateway.yaml is applied. Why not let `helm install` do it? Helm
#      installs CRDs only the FIRST time and never updates them, so a
#      version bump would leave old CRDs behind. So: `helm template`
#      only PRINTS the chart's YAML, and kubectl applies it, every time.
#      (This is the way the Envoy Gateway docs recommend.)
#      --server-side: the CRDs are huge, too big for the normal
#      (client-side) apply, which keeps a copy of every object in an
#      annotation that may hold at most 256 KB.
#   2. The Envoy Gateway controller, in its own namespace
#      envoy-gateway-system. It watches our Gateway and HTTPRoutes (in
#      every namespace) and starts/configures an Envoy proxy pod for them.
#      `upgrade --install`: install the first time, update after that.
#      --skip-crds: step 1 already did them.
#  Then wait until the controller is running.
EG_CHARTS := oci://docker.io/envoyproxy
HELM      := helm --kube-context $(K8S_PROFILE)

k8s-gateway:
	@echo "→ Envoy Gateway $(ENVOY_GATEWAY_VERSION) (Helm)"
	@$(HELM) template eg $(EG_CHARTS)/gateway-crds-helm --version $(ENVOY_GATEWAY_VERSION) \
		--set crds.gatewayAPI.enabled=true --set crds.envoyGateway.enabled=true \
		| $(KUBECTL) apply --server-side --force-conflicts -f - >/dev/null
	@$(HELM) upgrade --install eg $(EG_CHARTS)/gateway-helm --version $(ENVOY_GATEWAY_VERSION) \
		-n envoy-gateway-system --create-namespace --skip-crds >/dev/null
	@$(KUBECTL) -n envoy-gateway-system wait --for=condition=Available deployment/envoy-gateway --timeout=300s

## k8s-monitoring: Prometheus + Grafana (kube-prometheus-stack) and the ServiceMonitor for our services
#  Values come from $(K8S_DIR)/monitoring/; only deploy/aks has them (too big for minikube).
k8s-monitoring:
	@echo "→ kube-prometheus-stack $(KPS_VERSION) (Helm)"
	$(HELM) upgrade --install monitoring $(KPS_CHART) --version $(KPS_VERSION) \
		-n monitoring --create-namespace -f $(K8S_DIR)/monitoring/values.yaml --wait --timeout 10m
	$(KUBECTL) apply -f $(K8S_DIR)/monitoring/servicemonitors.yaml
	@echo "✓ Monitoring ready. Prometheus UI: make aks-prometheus"

## k8s-prometheus: open the Prometheus UI at http://localhost:9090 (Ctrl+C to stop)
k8s-prometheus:
	$(KUBECTL) -n monitoring port-forward svc/monitoring-kube-prometheus-prometheus 9090:9090

## k8s-apply: create/update everything in the cluster, then wait until every pod is ready
#  `apply` = "make the cluster look like these files": creates what
#  is missing, changes what differs, leaves the rest alone. Safe to repeat.
#  0. Stop early if the images aren't in the cluster yet.
#  1. The namespace first — everything else goes into it.
#  2. Three objects made from files instead of YAML in deploy/k8s/.
#     `kubectl create … --dry-run=client -o yaml` only PRINTS the
#     object as YAML; `apply -f -` reads that YAML and applies it (so
#     re-running updates it instead of failing with "already exists").
#     - ConfigMap postgres-init  ← db/init.sql
#     - Secret jwt               ← the JWT_SECRET line of services/auth/.env.
#       That line is copied into a short-lived file, .k8s-jwt.env
#       (git-ignored), which `trap … EXIT` deletes as soon as the
#       command ends, even when it fails. So the secret never appears on
#       a command line or in git. (Not a pipe via /dev/stdin: that path
#       only exists on Mac/Linux, and kubectl on Windows can't open it.)
#     - Secret openrouter        ← the OPENROUTER_API_KEY line of services/agent/.env,
#       the same way, through .k8s-openrouter.env.
#  3. Every YAML file in deploy/k8s/ (incl. the Gateway and the HTTPRoutes,
#     which is why k8s-gateway runs first).
#  4. Wait for Postgres, then for each service, then for the Gateway's
#     Envoy proxy pod (Envoy Gateway creates it a moment after the
#     Gateway exists, so first wait until it shows up at all).
k8s-apply: k8s-check-images k8s-gateway k8s-env-secrets k8s-deploy
	@echo "✓ Everything is ready. Try it: make k8s-tunnel, then http://localhost"

k8s-check-images:
	@for svc in $(K8S_SERVICES); do \
		minikube -p $(K8S_PROFILE) image ls | grep -q "todo-$$svc:local" || \
		{ echo "✗ The image todo-$$svc:local is not in the cluster. Run: make k8s-images"; exit 1; }; \
	done

# Secrets jwt + openrouter from the .env files (local only; AKS reads them from Key Vault).
k8s-env-secrets:
	@grep -q '^JWT_SECRET=' services/auth/.env || { echo "✗ services/auth/.env has no JWT_SECRET (see services/auth/README.md)"; exit 1; }
	@grep -q '^OPENROUTER_API_KEY=..' services/agent/.env && ! grep -q '^OPENROUTER_API_KEY=change-me' services/agent/.env || \
		{ echo "✗ services/agent/.env has no OPENROUTER_API_KEY (see services/agent/README.md)"; exit 1; }
	@$(KUBECTL) apply -f $(K8S_DIR)/namespace.yaml
	@trap 'rm -f .k8s-jwt.env' EXIT; \
	grep '^JWT_SECRET=' services/auth/.env > .k8s-jwt.env && \
	$(KUBECTL) -n todo create secret generic jwt --from-env-file=.k8s-jwt.env --dry-run=client -o yaml | $(KUBECTL) apply -f -
	@trap 'rm -f .k8s-openrouter.env' EXIT; \
	grep '^OPENROUTER_API_KEY=' services/agent/.env > .k8s-openrouter.env && \
	$(KUBECTL) -n todo create secret generic openrouter --from-env-file=.k8s-openrouter.env --dry-run=client -o yaml | $(KUBECTL) apply -f -

# Steps 1–4 above, for any cluster: K8S_PROFILE = context, K8S_DIR = YAML folder (aks-apply reuses it).
k8s-deploy:
	@$(KUBECTL) apply -f $(K8S_DIR)/namespace.yaml
	@$(KUBECTL) -n todo create configmap postgres-init --from-file=init.sql=db/init.sql --dry-run=client -o yaml | $(KUBECTL) apply -f -
	@$(KUBECTL) apply -f $(K8S_DIR)/
	@$(KUBECTL) -n todo rollout status statefulset/postgres --timeout=300s
	@for svc in $(K8S_SERVICES); do $(KUBECTL) -n todo rollout status deployment/$$svc --timeout=180s || exit 1; done
	@for i in $$(seq 60); do \
		$(KUBECTL) -n envoy-gateway-system get deployment -l $(GATEWAY_PODS) -o name 2>/dev/null | grep -q . && break; sleep 2; \
	done
	@$(KUBECTL) -n envoy-gateway-system wait --for=condition=Available deployment -l $(GATEWAY_PODS) --timeout=180s >/dev/null

# Labels of the Envoy proxy Deployment for Gateway "todo". Wait on the
# Deployment, not its pods: a pod being replaced never turns ready.
# If the proxy hangs (DRAINING): rollout restart deployment -l <these labels>
GATEWAY_PODS := gateway.envoyproxy.io/owning-gateway-namespace=todo,gateway.envoyproxy.io/owning-gateway-name=todo

## k8s-status: pods, services, disks and the Gateway with its routes
k8s-status:
	@$(KUBECTL) -n todo get deployments,pods,services,persistentvolumeclaims
	@echo
	@$(KUBECTL) -n todo get gateway,httproute
	@echo
	@$(KUBECTL) -n envoy-gateway-system get pods,services

## k8s-tunnel: open the app through the Gateway at http://localhost (keep it running; Ctrl+C stops)
#  The Gateway's Envoy proxy sits behind a Service of type LoadBalancer.
#  In a cloud (AKS) the cloud gives such a Service a public IP. minikube
#  has no cloud, so the Service waits for an address ("<pending>")
#  until `minikube tunnel` runs: it gives the LoadBalancer the address
#  127.0.0.1, so port 80 on your laptop leads to the Gateway.
#  Unlike k8s-forward it is not tied to one pod, so it keeps working
#  when pods are replaced. It may ask for your password or for
#  administrator rights: it opens port 80, a "privileged" port.
k8s-tunnel:
	@echo "→ open http://localhost   (keep this running · Ctrl+C to stop)"
	minikube -p $(K8S_PROFILE) tunnel

## k8s-forward: tunnels to single services, for debugging with curl: web :13000, auth/todo/agent :18081/:18082/:18083 (Ctrl+C stops)
#  The Services only exist INSIDE the cluster. `port-forward` opens a
#  tunnel from a port on your laptop to ONE pod behind a Service. A "1"
#  in front of the usual port (13000, 18081, …), so it can run next to
#  the native services. It bypasses the Gateway, and breaks when that
#  pod is replaced — for the browser use make k8s-tunnel instead.
k8s-forward:
	@echo "→ open http://localhost:13000   (auth :18081 · todo :18082 · agent :18083 · Ctrl+C to stop)"
	@$(KUBECTL) -n todo port-forward service/auth 18081:8081 >/dev/null & \
	$(KUBECTL) -n todo port-forward service/todo 18082:8082 >/dev/null & \
	$(KUBECTL) -n todo port-forward service/agent 18083:8083 >/dev/null & \
	$(KUBECTL) -n todo port-forward service/web 13000:3000; \
	kill %1 %2 %3 2>/dev/null

## k8s-psql: psql shell in the cluster's Postgres, as the admin user (try \l)
k8s-psql:
	$(KUBECTL) -n todo exec -it postgres-0 -- psql -U todo -d todo

## k8s-down: stop the cluster (pods and data are kept; make k8s-up brings them back)
k8s-down:
	minikube stop -p $(K8S_PROFILE)

## k8s-delete: delete the cluster AND everything in it, including the database's data
k8s-delete:
	minikube delete -p $(K8S_PROFILE)

# ── AKS (step 5) ─────────────────────────────────────────────
# Same targets as above, pointed at the AKS context and deploy/aks/.
AKS_RG      := planpilot-rg
AKS_CLUSTER := planpilot-aks
ACR         := planpilotacr
AKS_TAG     := dev
AKS_MAKE    := $(MAKE) --no-print-directory K8S_PROFILE=$(AKS_CLUSTER) K8S_DIR=deploy/aks
AKS_KUBECTL := kubectl --context $(AKS_CLUSTER)
AKS_HOST    := planpilot.iammiraj.me
# Pinned like Envoy Gateway. Releases: https://github.com/cert-manager/cert-manager/releases
CERT_MANAGER_VERSION := v1.21.3

.PHONY: aks-start aks-stop aks-images aks-cert-manager aks-apply aks-monitoring aks-prometheus aks-status aks-psql

## aks-start: start the AKS cluster and refresh the kubectl context
aks-start:
	az aks start -g $(AKS_RG) -n $(AKS_CLUSTER)
	az aks get-credentials -g $(AKS_RG) -n $(AKS_CLUSTER) --overwrite-existing

## aks-stop: stop the AKS cluster (nodes are deallocated, data is kept)
aks-stop:
	az aks stop -g $(AKS_RG) -n $(AKS_CLUSTER)

## aks-images: build the service images and push them to ACR (only one: make aks-images K8S_SERVICES=agent)
aks-images:
	@az acr login -n $(ACR) >/dev/null
	@for svc in $(K8S_SERVICES); do \
		$(SVC_BUILD); \
		img=$(ACR).azurecr.io/$$svc:$(AKS_TAG); \
		echo "→ $$svc: build + push $$img"; \
		docker build -q --platform linux/amd64 -t $$img $$build >/dev/null || exit 1; \
		docker push -q $$img >/dev/null || exit 1; \
		if $(AKS_KUBECTL) -n todo get deployment $$svc >/dev/null 2>&1; then \
			$(AKS_KUBECTL) -n todo rollout restart deployment/$$svc; \
		fi; \
	done
	@echo "✓ Images are in ACR. Next (first time): make aks-apply"

## aks-cert-manager: install (or update) cert-manager with Helm — make aks-apply runs it first
#  crds.enabled: this chart installs and upgrades its CRDs itself.
#  config.gatewayAPI: issue certificates for Gateways, not only Ingresses.
aks-cert-manager:
	@echo "→ cert-manager $(CERT_MANAGER_VERSION) (Helm)"
	@helm --kube-context $(AKS_CLUSTER) upgrade --install cert-manager oci://quay.io/jetstack/charts/cert-manager \
		--version $(CERT_MANAGER_VERSION) -n cert-manager --create-namespace \
		--set crds.enabled=true \
		--set config.apiVersion=controller.config.cert-manager.io/v1alpha1 \
		--set config.kind=ControllerConfiguration \
		--set config.gatewayAPI.enabled=true \
		--wait >/dev/null

## aks-apply: install cert-manager + Envoy Gateway, apply deploy/aks/, then wait until every pod is ready
aks-apply: aks-cert-manager
	@$(AKS_MAKE) k8s-gateway k8s-deploy
	@$(AKS_KUBECTL) -n todo wait --for=condition=Ready certificate/planpilot-tls --timeout=300s >/dev/null
	@echo "✓ Everything is ready: https://$(AKS_HOST)"

## aks-monitoring: install (or update) Prometheus + Grafana in AKS — values in deploy/aks/monitoring/
aks-monitoring:
	@$(AKS_MAKE) k8s-monitoring

## aks-prometheus: open AKS's Prometheus UI at http://localhost:9090 (Ctrl+C to stop)
aks-prometheus:
	@$(AKS_MAKE) k8s-prometheus

## aks-status: pods, services, disks, the Gateway and the certificate in AKS
aks-status:
	@$(AKS_MAKE) k8s-status
	@echo
	@$(AKS_KUBECTL) -n todo get certificate

## aks-psql: psql shell in AKS's Postgres, as the admin user
aks-psql:
	@$(AKS_MAKE) k8s-psql

## svc: run a Makefile target in one service (SERVICE=todo CMD=test)
svc:
	$(MAKE) -C services/$(SERVICE) $(CMD)

## help: show this help message
help:
	@grep -E '^## ' Makefile | sed 's/## //'
