# Test selection and results

Use `make test` to run the scheme without starting any servers. Tests
can detect a running lab. Use `make test SUITE=TerminalFindTests` to narrow
a run. Search `Tests/` for the actual Swift suite name. Keep regression
tests focused on observable behavior and failure paths.

| Command | What it provisions and runs |
|---|---|
| `make test-s3` | Temporary S3, jump and error routes for S3Tests. No Docker required. |
| `make test-vault` | Docker lab, KV and signing, desktop login, jump profiles, reconnect, OIDC coordination tests |
| `make test-vnc` | Linux file clipboard validation, direct connection and bastion in sequence |
| `make test-all` | Hosted suite with Docker, S3 and remote copy fixtures, followed by the Linux clipboard runs |
| `make release-check` | Release build, full local checks, whitespace and code signature verification |

See [lab setup](test-lab.md) for prerequisites. Docker stays up after
integration runs. For a real OIDC browser login start the optional provider.
Use a Mac with a logged-in GUI session for hosted AppKit tests.

`scripts/test.py` writes a private run directory under `build/TestResults/`
with the Xcode log and `.xcresult`. Read the summary first. A successful
build alone does not demonstrate that a test ran. Missing selections and
skipped required integrations fail the focused targets. The full run allows
optional font coverage, the external [macOS VNC lab](../../TestLab/macos/README.md)
and Linux clipboard checks handled by the separate runner. Review skips.
The clipboard runs share the lab desktop and must run sequentially.
See `build/workflow-logs/` for the latest Docker setup and clipboard logs.
For result summaries use Xcode 16 or newer with `xcresulttool get test-results`.
Swift Testing method filters include parentheses, e.g.
`make test 'SUITE=TerminalFindTests/everyOccurrenceIsHighlightedWhileOnlyOneIsSelected()'`.

## Test host

`TermsteadTests` (Swift Testing) is hosted in the app, and so runs in **Debug**,
which is built without the hardened runtime: library validation otherwise
refuses the ad-hoc-signed test bundle. It covers persistence, the drop
arithmetic, `SSHLaunch` (including a check that `ssh -G` reads the generated
config as intended), askpass prompt matching and the Keychain store.

`ConnectionIntegrationTests` starts `/usr/sbin/sshd` on 127.0.0.1 as the
current user, in a temporary directory, and connects with the app's own code:
key auth through a jump host, `exit` and reconnect, a passphrase answered from
the Keychain, and a refused stored passphrase falling back to the terminal. The
Keychain tests use a service of their own and delete their items. A non-root
sshd cannot check system passwords, so those tests cover keys only.

`TestLabTests` cover the rest, **passwords included**, against the Docker lab
in `TestLab/`. They are skipped when nothing listens on 127.0.0.1:2202, so a
run without the lab still passes. They use the sample data's own "Test lab"
sessions, a known_hosts file of their own and a throwaway Keychain service.

## Known pitfalls

- **The tests share the app's UserDefaults domain.** They are hosted in the
  app, bundle id and all, so a test run leaves window frames and the like in
  the real `com.pavelkhorenyan.Termstead` preferences. Use a separate macOS account for first-run checks.
  A test that needs clean defaults takes a `UserDefaults(suiteName:)` of its own (see
  `ThemeStore(defaults:)`, `AppState(defaults:)`).
- **Waiting in a main-actor test must suspend, not spin.** SwiftTerm delivers
  output with `DispatchQueue.main`; a `RunLoop.run` inside the test's own job
  never lets those blocks run, and the screen stays empty.
