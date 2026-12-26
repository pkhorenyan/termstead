#!/bin/sh
# Disposable, loopback-only Vault. The app uses userpass, never the dev root token.
set -eu
cd "$(dirname "$0")"
docker compose up -d --wait vault
vault() { docker compose exec -T vault vault "$@"; }
if ! vault auth list | grep -q '^userpass/'; then
    vault auth enable userpass
fi
vault policy write termstead - <<'POLICY'
path "secret/data/termstead/direct" {
  capabilities = ["read"]
}
POLICY
vault write auth/userpass/users/termstead password=lab token_policies=termstead token_ttl=10m
vault kv put -mount=secret termstead/direct password=lab
