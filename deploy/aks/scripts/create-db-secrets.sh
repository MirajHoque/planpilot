#!/usr/bin/env bash
#
# Author: Ashraful Hoque Miraj
# Date: 16th December 2026
# Description: Creates the Postgres passwords and DATABASE_URLs in Key Vault.
#
#   deploy/aks/scripts/create-db-secrets.sh [vault]      (default: planpilot-kv)
set -euo pipefail

VAULT="${1:-planpilot-kv}"
DB="postgres-0.postgres:5432"

# 32 letters/digits: no escaping needed in SQL or URLs.
new_password() {
  LC_ALL=C tr -dc 'A-HJ-NP-Za-km-z2-9' </dev/urandom | head -c 32 || true
}

# Current value, or empty.
kv_get() {
  az keyvault secret show --vault-name "$VAULT" -n "$1" --query value -o tsv 2>/dev/null || true
}

kv_set() {
  az keyvault secret set --vault-name "$VAULT" -n "$1" --value "$2" -o none
}

# Prints the secret's value; creates it with $2 (or a new password) if missing.
get_or_create() {
  local name="$1" value
  value="$(kv_get "$name")"
  if [ -n "$value" ]; then
    echo "keep    $name" >&2
  else
    value="${2:-$(new_password)}"
    kv_set "$name" "$value"
    echo "created $name" >&2
  fi
  printf '%s' "$value"
}

get_or_create pg-admin-password       >/dev/null
get_or_create pg-replication-password >/dev/null
auth="$(get_or_create pg-auth-password)"
todo="$(get_or_create pg-todo-password)"
agent="$(get_or_create pg-agent-password)"

get_or_create auth-database-url  "postgres://auth:$auth@$DB/auth_db?sslmode=disable"   >/dev/null
get_or_create todo-database-url  "postgres://todo_svc:$todo@$DB/todo_db?sslmode=disable" >/dev/null
get_or_create agent-database-url "postgresql://agent:$agent@$DB/agent_db"               >/dev/null
