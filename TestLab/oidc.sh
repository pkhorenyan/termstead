#!/bin/sh
# Optional local identity provider. Run after ./lab.sh up, stop with Ctrl-C.
set -eu
cd "$(dirname "$0")"
vault() { docker compose exec -T vault vault "$@"; }
venv=.state/oidc
if [ ! -x "$venv/bin/python" ]; then
    python3 -m venv "$venv"
fi
"$venv/bin/python" -c 'import cryptography' || "$venv/bin/pip" install cryptography
"$venv/bin/python" oidc.py &
provider=$!
trap 'kill "$provider" 2>/dev/null || true' EXIT
trap 'exit 0' INT TERM
for attempt in 1 2 3 4 5; do
    kill -0 "$provider"
    if curl -fsS http://127.0.0.1:8897/keys >/dev/null 2>&1; then break; fi
    sleep 1
done
if ! vault auth list | grep -q '^oidc/'; then vault auth enable oidc; fi
vault write auth/oidc/config oidc_discovery_url=http://host.docker.internal:8897 \
    oidc_client_id=termstead oidc_client_secret=lab-only default_role=termstead
vault write auth/oidc/role/termstead role_type=oidc user_claim=sub \
    allowed_redirect_uris=http://localhost:8250/oidc/callback token_policies=termstead \
    token_ttl=10m token_max_ttl=10m
echo "Open lab-vault-oidc in the sample app. The lab provider signs in its test user automatically."
wait "$provider"
