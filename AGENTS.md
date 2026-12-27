# Termstead contributor guide

Termstead is a native macOS app built with SwiftUI, AppKit and SwiftTerm.
Start with the relevant row below. Read just the sections needed for the task.
Use source and tests to resolve ambiguity. Keep user-facing material in README.md.

## Common commands

- `make help` lists the workflows. Run them from the repository root.
- `make build` prepares dependencies and builds Release. Use Release for UI checks.
- `make run` opens sample sessions. `make clean-run` opens an empty session tree.
- `make run-lab` also starts Docker. For interactive S3 start `make lab-s3` separately.
- `make test SUITE=TerminalFindTests` runs one Swift suite. Use the actual suite name.
- `make test` runs the scheme with available fixtures. Always inspect skipped tests.
- `make test-s3`, `make test-vault` and `make test-vnc` exercise live local integrations.
- `make release-check` builds Release, runs `make test-all` and verifies the local signature.

## Where to look

| Task | Guide |
|---|---|
| Entry points, ownership and targets | [Architecture](docs/development/architecture.md) |
| Project generation, signing, launch flags | [Build](docs/development/build.md) |
| Test selection, reports and skips | [Testing](docs/development/testing.md) |
| Docker, S3, OIDC and screenshots | [Test lab](docs/development/test-lab.md) |
| Packaging, versioning, Sparkle and Homebrew | [Release](docs/development/release.md) |
| Swift, layout, blocking work | [Conventions](docs/development/conventions.md) |
| Serial devices and simulator | [Serial](docs/modules/serial.md) |
| SSH, prompts, jumps and forwarding | [SSH](docs/modules/ssh.md) |
| PTY, panes, input, find, snippets, Telnet | [Terminal](docs/modules/terminal.md) |
| File browsing, editing and transfers | [SFTP](docs/modules/sftp.md) |
| Object storage, signing and retries | [S3](docs/modules/s3.md) |
| Desktop engines, input and clipboard | [RDP](docs/modules/rdp.md), [VNC](docs/modules/vnc.md) |
| Credential rotation, SSH certificates and OIDC | [Vault](docs/modules/vault.md) |
| Server metrics and graphs | [Monitoring](docs/modules/monitoring.md) |
| Tab restoration and workspace lifetime | [Workspaces](docs/modules/workspaces.md) |
| Session persistence, identity and import | [Sessions](docs/modules/sessions.md) |
| Colors, fonts and visual reference | [Design system](docs/ui/design-system.md) |
| Selection, pointer events and dragging | [Sidebar](docs/ui/sidebar.md) |
| AppKit presentation, focus and sizing | [Windows](docs/ui/windows.md) |
| Profiling and measurement history | [Performance](docs/ui/performance.md) |

## Invariants

- Edit `project.yml` for target changes. The Xcode project is generated and ignored.
- Use Swift 6 strict concurrency, Observation, theme tokens and SBFont. Keep builds warning-free.
- Keep the bundle ID, Keychain service, stored identifiers and session compatibility stable.
- Test against disposable data. Never clear a user's defaults, session files or Keychain.
  Sample and empty launches isolate session trees only. Preferences are still shared.
- Keep credentials, private keys and real user data out of logs, fixtures and screenshots.
- Record SwiftTerm changes in [PATCHES.md](Vendor/SwiftTerm/PATCHES.md).
  Keep native engine fixes in [RDP patches](scripts/rdp-patches/README.md)
  or [VNC patches](scripts/vnc-patches/README.md).
- Serialize builds sharing `build/` and tests sharing the lab desktop.
- Write code comments and docs in English. Update the relevant guide when behavior
  changes. Keep history in [CHANGELOG.md](CHANGELOG.md) under Unreleased.
- Commit meaningful changes separately. Publish releases, push tags and update
  the Homebrew tap only when requested.
