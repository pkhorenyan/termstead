# SSH and port forwarding

See [Vault](vault.md) for credentials and certificates, [SFTP](sftp.md)
for file access and [terminal](terminal.md) for display, input and process exit.

- **The command.** `SSHLaunch` turns a session into an ssh_config written for
  that one connection (0600, in a private temporary directory, deleted when the
  tab closes): a `Host` block per jump host and for the target, chained with
  `ProxyJump`, each with its own user, port and key or password preference.
  The user's `~/.ssh/config` and the system config are included after those
  blocks, so their settings still apply to anything the session does not set —
  and the blocks are named after the hosts as typed, so an alias such as
  `bastion-01` still picks up the `HostName` the user's config gives it.
- **Agent and X11 forwarding** apply to the SSH shell on the destination.
  Agent forwarding defaults to **SSH config**. **Off** overrides a matching
  config entry and **On** requests `ForwardAgent=yes`. The **X11 Forwarding**
  submenu opens a new tab with untrusted X11 (`ForwardX11=yes`,
  `ForwardX11Trusted=no`). Normal connections still honor saved X11 overrides
  from older sessions and otherwise follow OpenSSH. The agent socket lets a remote
  process use local keys for authentication. Trusted X11 lets remote processes
  access other X11 windows and input. The trusted command asks for confirmation.
  Both modes last for the tab, including reconnects on the same route.
  The **Agent** badge shows an explicit request in the form and on the
  connected shell. The status bar uses the launch setting for that shell,
  even if the saved session changes. The key list runs `ssh-add -l` on the Mac
  on demand. It cannot confirm server-side forwarding.
  Jump processes, tunnel-only connections and file channels disable both.
  When XQuartz is installed, Termstead checks launchd for `DISPLAY` if
  the app did not inherit it and supplies `/opt/X11/bin/xauth` as a fallback
  after the config includes. An explicit X11 request without a display shows
  a message in the terminal and continues the SSH login.
- **A jump host** is `user@host:port`, or the name of a saved session, which then
  connects the way that session does. "Same as session" uses the target's
  authentication.
- **Keys** follow ssh's rules: the agent, the user's config and the default keys
  all work. A session set to a key uses exactly that key (`IdentitiesOnly`),
  unless it still carries the default path and that file does not exist.
- **Passwords and passphrases.** On Save, what was typed goes to the Keychain.
  The session form can supply a one-use password for the first login.
  When ssh asks, it runs `termstead-askpass`, which asks the app over a Unix
  socket. A password is handed over only for the exact `user@host` it was saved
  for; a key's passphrase belongs to the key file, so one entry serves every
  session using it. Each stored secret is offered once per hop that uses it —
  if ssh asks again, the stored value was wrong, and the prompt appears in the
  terminal as usual.
- **Host keys** are ssh's business: the first connection to a server asks yes/no
  in the terminal, against the real `known_hosts`.
- **Closed tabs** keep their output. Press Return to reconnect.

## Reconnection

- **A dropped tab reconnects by itself** (`Connection.shouldReconnect`,
  Settings' `reconnectAutomatically`, on by default): only when ssh ended
  with 255 after it was in, or an attempt to get back in failed again
  (12 attempts at most, at 2, 5, 10, 30 then 60 s). A login that never
  worked is not retried — a wrong password would be tried for ever —
  nor a local shell, a tunnel connection or an RDP tab. `NetworkWatch`
  (`NWPathMonitor`) holds an attempt while there is no network, and
  `ServerAliveCountMax=2` ends a connection gone quiet after a minute.
  The lab test drops one by killing the server's session process
  (`kill -9 $PPID`): ssh then ends with 255, as with a network gone.

- **Login** is when ssh's control socket (`cm` in the work directory)
  appears: ssh opens it only once logged in to the target, after every jump
  host, host-key question and secret. `Connection` watches the directory with
  a `DispatchSource` and calls `onLogin`; `AppState.showFiles(afterLoginOf:)`
  then loads the first folder and turns the sidebar to SFTP — not for a
  server without SFTP, and not if the tab is no longer in front. The
  screenshot kit turns it off (`-files.showAfterLogin NO`) to keep the tree.

## Port forwarding

- **Tunnels** (`ConnectionStore+Forwarding.swift`) are an option of their
  own, as in MobaXterm: a tab never opens them. "Start Port Forwarding" gives
  **each tunnel its own connection** (`ssh -N`, kept in
  `ConnectionStore.tunnels`, shown as a tab only if ssh needs the user or
  fails before login). Stopping a tunnel ends its ssh. One shared ssh with
  `-O cancel` was tried and dropped: cancel closes only the listener, and
  connections already open through the tunnel — a browser's keep-alive, a
  SOCKS client — kept working after Stop. The tunnel is never on ssh's
  command line: after login the connection asks its master for it
  (`ssh -O forward`), so a refusal is a state with a reason, and the
  connection is closed. `TunnelLaunch` keeps what port forwarding started
  with, to start one tunnel again. Connect and double-click skip a tunnel
  connection shown as a tab: it has no shell.

## Known pitfalls

- **ssh truncates names in prompts**: `%.100s` for a key file, `%.30s` for a
  user. `AskpassMatcher` matches a name at that length by prefix, and only when
  exactly one candidate fits. Never send a secret on a guess — a password given
  to the wrong host has left.
- **A Unix socket path must fit in 104 bytes.** The connection's work directory
  is `$TMPDIR/sb-xxxxxxxx` for that reason; a UUID-named one was close to the
  limit.
- **With `SSH_ASKPASS_REQUIRE=force`, every question goes to the helper** —
  including host-key yes/no. The helper hides input unless the prompt is a
  plain confirmation, and askpass is only switched on when the chain has a
  stored or one-use secret.
- **A stored secret may be needed once per hop.** The same passphrase-protected
  key on a bastion and a target is asked for by two ssh processes;
  `AskpassMatcher.uses(of:)` sets how many answers each secret gets before the
  terminal takes over.
- **A tunnel goes to its master after login, from a client with no config.**
  On the command line a port already taken was only a warning in the
  terminal and the tunnel still looked open. A client asking with
  `-O forward` sends every tunnel its own config names as well, so it runs
  with `-F /dev/null`; the terminal's ssh and every channel client run with
  `ClearAllForwardings=yes`, so a `LocalForward` in the user's config is not
  opened behind Termstead's back — import puts those into the session. A
  "localhost" tunnel binds 127.0.0.1 *and* ::1 and counts as open if either
  works; a test that wants it to fail must take both. A test that checks an
  open connection is closed by Stop must not lean on the lab's httpd closing
  it: busybox httpd keeps an idle connection well past 10 s.
