# Test lab

Use Docker Desktop with Compose. Run `make lab` to build and seed the
containers or `make run-lab` to also open the sample app. The lab creates
missing keys in `~/.ssh` and host keys under ignored `TestLab/.state/`.
It configures a disposable Vault, writes demo secrets and installs the
SSH CA on the direct server. Re-running setup can reset lab changes.
`TestLab/lab.sh status` lists containers. `make lab-down` stops and removes
them, including in-memory Vault data. It leaves local key files in place.
Only use `TestLab/lab.sh forget` to intentionally remove the lab host
entries from your known_hosts.

## Docker endpoints

```
127.0.0.1:2201 ─▶ direct                     lab-direct, -password, -passphrase
127.0.0.1:2323 ─▶ direct, Telnet             lab-telnet
127.0.0.1:2202 ─▶ bastion ─▶ app, Telnet     lab-telnet-via-bastion
127.0.0.1:2202 ─▶ bastion ─▶ app             lab-app-1-jump, lab-app-password
                  bastion ─▶ middle ─▶ db    lab-db-2-jumps, lab-db-2-jumps-typed
127.0.0.1:3390 ─▶ rdp (xrdp, Xfce)           lab-rdp; lab-rdp-via-bastion (lab2) as rdp:3389
```

User `lab`, password `lab`, key `~/.ssh/termstead-lab` (and
`~/.ssh/termstead-lab-passphrase`, passphrase `lab`). The sessions are in the
sample data's "Test lab" group, or Debug ▸ Add Test Lab Sessions puts them into
the saved list. The first connection to each server asks to trust its host key
in the terminal, as ssh does. Each home folder is seeded with files for the
Files tab: logs, a 20 MB file, odd names, symlinks, a read-only file and a
folder that cannot be opened (`TestLab/entrypoint.sh`).

For SSH forwarding, enable **SSH agent forwarding** on a session to the bastion at port 2202
with the lab key loaded in a disposable agent. Run `ssh lab@app hostname`
there and expect `app` after verifying the host key. With forwarding off,
`SSH_AUTH_SOCK` should be unset on the server.

- VNC uses port 5901 and its SSH server uses 2203. See the [Linux lab](../../TestLab/vnc/README.md).
- Vault uses port 8200. `TestLab/vault.sh` seeds `secret/termstead/direct`
  and a signing role. The `lab-vault-cert` key is absent from authorized_keys.
  Run `TestLab/oidc.sh` in a second terminal for `lab-vault-oidc`. Keep it
  running while using the browser, then stop with Ctrl-C. It creates a
  separate Python environment for the demo identity provider on port 8897.

## S3

Run `make lab-s3` in its own terminal for interactive use. Open
`lab-s3` or `lab-s3-buckets` in the sample app. Use Ctrl-C to stop the
fixture before `make test-s3` or `make test-all`. These commands start
fresh fixtures on 127.0.0.1 ports 19091, 19093 and 19991. Port 19992
must remain unavailable to direct clients. The test runner supplies
the temporary jump host key file and fault flags and stops its servers.
`make setup-s3` prepares `build/s3-venv` using Python 3 and pip.
Pass `PYTHON=python3.14` to choose the interpreter when creating it.

## Screenshots

Run `make screenshots` for the main window. Select `SHOT=panes`,
`SHOT=desktop`, `SHOT=files` or `SHOT=session` for the other scenes.
The command stages and opens the window for manual capture. It never
overwrites published images. After closing the demo windows, use
`TestLab/screenshots/shoot.sh clean` to remove the staged lab content.

**The README's screenshots** come from `TestLab/screenshots/shoot.sh`
(`stage`, `open`, `panes`, `desktop`, `clean`). It uses the sample sessions without the
test lab, opens four tabs, and makes them look like real servers:
- `prefix.conf` maps each sample address onto a lab container, `prod-web-02`
  through both jump hosts;
- a demo script per server prints plausible output, then hands over to a shell
  with the matching prompt;
- the Files tab follows `prod-web-01` into a staged web root;
- `panes` deals the four tabs out to a 2×2 layout with broadcast input on,
  and every server runs `fleet.sh` instead: the same commands, as if typed
  once.
- `desktop` opens `dev-desktop`, the lab's xrdp through `bastion-01`, as a
  user of its own (`desktop.sh`), and puts a file manager and a terminal on
  its desktop from inside the container. It needs that user's password in
  the Keychain for the session, added before and deleted after (see the
  script's header).

Nothing in them may show a real host, name or path. The sample host `nas`
never gets a color. The window is set with
`-window.frame.MainWindow "x y 1300 800 …"` and `-sidebar.width 282`; the
copy saves that frame into the real defaults, so put the user's back after.
`screencapture -l` on the session form returns its parent window: capture
the form by its rectangle (`-R`, from `CGWindowListCopyWindowInfo`) with the
app in front.

## Known pitfalls

- **Screenshotting cancels an interaction in flight.** `screencapture` during an
  `NSDraggingSession` ends the drag, and during `NSMenu` tracking dismisses the
  menu — both look exactly like a regression. Verify by the outcome instead.
- **Capture one window by id** (`CGWindowListCopyWindowInfo` + `screencapture -l`).
  A region capture pulls in whatever else is on screen. Note that `sips
  --cropOffset` is measured from the centre, not the top-left, so it is a poor
  tool for cropping a screenshot.


## Kubernetes

Run `python3 TestLab/kubernetes.py` and open the sample session
`lab-kubernetes`. The loopback fixture serves namespaces, pods, services and
logs, pod details, events and metrics. Switch between the two sample contexts
in the K8S sidebar and choose All namespaces to
check the namespace column. Scroll the pod table horizontally and vertically,
open details and switch to Shell. Return to the cluster and check both offsets
and the selected pod. Open two log tabs, filter one, then open Shell
and return to the cluster. Check that the tabs and filter are restored and
only the active tab streams logs. Shell opens a simulator in this session. Type
`help` for available commands. Use a real test cluster for exec and port forwarding.
In `tools`, open `api-00/app`, `api-03/proxy` or `collector-00/app` for long
log samples. Filter the API requests by `WARN` or `status=503`.
Open the `api` Ingress and follow `/collect` to the `collector` Service.
Its EndpointSlice includes the unready `collector-11` pod.

Clear the pod filter and YAML search with the button inside each field.
If the Metrics API is missing, Overview shows a short explanation below the
usage cards. A transient failure on an empty Overview triggers one retry.

The session form validates a self-contained kubeconfig locally before saving
it in Keychain under the session UUID. Save & connect uses the validated
text for the first connection. Later connections read the saved configuration
from Keychain. The browser uses a private temporary
copy with the selected kubectl and calls Kubernetes API paths via `get --raw`.
Each workspace holds a directory lock. Closing a cluster stops its requests
and forwards. An open shell keeps the workspace available until its tab closes.
Quitting stops active processes and removes temporary configurations. Termstead
cleans abandoned workspaces on the next launch. Use only a trusted config. External files and credential
plugins are rejected. File imports read up to 8 MiB off the main thread.
Open Forward Port from a pod or service. The status bar tunnel popover
contains the form and lists forwards across cluster tabs. Port forwards bind
to loopback and stop on tab closure. Before each shell
or forward starts, Termstead checks the selected resource UID. Kubernetes
addresses these operations by name, so replacement between the check and
the request remains possible. Verify that a rotated Secret reloads on refresh
and that YAML opens for a role named `system:discovery`.

On a disposable cluster, check that a failed init container opens its logs
from the failure card. Use a role with list access but no watch access to
verify that pod lists refresh every 30 seconds. With watch access, sustained
changes trigger a full refresh at most once every 10 seconds. Check a list
with more than 250 pods for missing or duplicate rows across pages.
