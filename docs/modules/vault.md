# Vault

## Profile binding

In `Sources/SSH/Vault.swift`, a session stores a `VaultReference` with a
profile UUID, path and field names or signing role. The endpoint and login
stay together in the local Keychain. Assign a new UUID when the endpoint
changes. After moving a session to another Mac, review the reference and
save the session with the local profile. Keep profile credentials out of
session files, exports and logs.

## Connection lifecycle

Start at `Connection.startVault` in `Sources/SSH/Connection.swift`. Resolve
credentials on each connection. SSH resolves each jump and the target
separately. Passwords go to the exact prompt matcher as one-use answers in
memory. A signing role requires key authentication and returns a certificate
for the endpoint alias. RDP and VNC clear `passwordAccount` to prevent saving
the retrieved password.

`Sources/SSH/VaultOIDC.swift` coordinates browser login across tabs. Closing
one waiter must leave the others running. Closing the last must prevent a
late result from populating the cache.

## Token reuse and expiry

The browser callback listens on the Mac at `http://localhost:8250/oidc/callback`.
A remote Vault still redirects the browser back to the client. A single
browser flow owns the port. The in-memory token cache distinguishes profile
UUID, endpoint, auth mount, role and CA. Check expiration before reuse.
When a secret read is rejected, check the token separately so missing
permission on a path does not discard a valid login. See `VaultProfile.read`.

## Checks

Run `make test-vault`. `TestLab/vault.sh` seeds KV v2 on a disposable
loopback dev server. The `lab-vault` session uses a read-only Userpass
identity. See `Tests/TestLabTests.swift` for password, certificate, desktop
and jump-host cases, and `Tests/VaultOIDCTests.swift` for shared login and
cancellation.

Run `make test-vault-expiry` separately with ports 8250 and 8897 free.
The local provider opens the default browser twice. The test reconnects
after the five-second OIDC token and SSH certificate have expired.
