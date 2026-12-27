#!/bin/sh
# Disposable, loopback-only Vault. The app uses userpass, never the dev root token.
set -eu
cd "$(dirname "$0")"
docker compose up -d --wait vault
vault() { docker compose exec -T vault vault "$@"; }
if ! vault auth list | grep -q '^userpass/'; then
    vault auth enable userpass
fi
if ! vault secrets list | grep -q '^ssh/'; then
    vault secrets enable ssh
fi
if ! vault read ssh/config/ca >/dev/null 2>&1; then
    vault write ssh/config/ca generate_signing_key=true
fi
vault write ssh/roles/termstead - <<'ROLE'
{"key_type":"ca","allow_user_certificates":true,"allowed_users":"lab","default_user":"lab",
 "ttl":"10m","max_ttl":"15m","default_extensions":{"permit-pty":"","permit-port-forwarding":""}}
ROLE
vault policy write termstead - <<'POLICY'
path "secret/data/termstead/direct" {
  capabilities = ["read"]
}
path "ssh/sign/termstead-expiry" {
  capabilities = ["update"]
}
path "ssh/sign/termstead" {
  capabilities = ["update"]
}
POLICY
vault write auth/userpass/users/termstead password=lab token_policies=termstead token_ttl=10m
vault kv put -mount=secret termstead/direct password=lab username=lab

# This key is deliberately absent from authorized_keys.
key="$HOME/.ssh/termstead-lab-vault"
[ -f "$key" ] || ssh-keygen -q -t ed25519 -N "" -f "$key"
vault read -field=public_key ssh/config/ca | docker compose exec -T direct sh -ec '
    cat > /etc/ssh/vault-ca.pub
    if ! grep -q "^TrustedUserCAKeys " /etc/ssh/sshd_config; then
        echo "TrustedUserCAKeys /etc/ssh/vault-ca.pub" >> /etc/ssh/sshd_config
    fi
    /usr/sbin/sshd -t
    kill -HUP 1
'
