# RDP tabs and the XPC engine

For native dependency changes see [FreeRDP patches](../../scripts/rdp-patches/README.md).
Run `make test-all` to exercise xrdp, tunnelling and clipboard behavior.

- **RDP sessions** use `Session.kind`. Older records without this key default to SSH. An RDP tab is a `Connection` with
  a `desktop` (`RDPDesktop`); it keeps its terminal, which shows how
  connecting went and why it ended, and Return reconnects as in any tab.
  Find, the Files tab, server load and broadcast input leave it out.
- **The engine is FreeRDP in `TermsteadRDP.xpc`**, a process of its own
  and not sandboxed, as RDP clients on the Mac mostly are not. It was: no
  network, no files. A shared folder ended that — a sandboxed service can
  be handed a folder the user picked only through libsandbox's private
  extension calls — and Pavel chose to drop the sandbox. The app opens
  the connection — TCP straight to the server, or,
  with jump hosts, a Unix socket in the tab's private folder that ssh
  forwards from the last hop (`SSHLaunch.plan(tunnelFor:)`, then
  `ssh -O forward` once logged in) — and hands the socket over; FreeRDP's
  `TCPConnect` returns it. A crash in FreeRDP ends the remote desktops, not
  the app. All desktops share the one engine process (see pitfalls).
- **Frames are never copied.** FreeRDP draws straight into an IOSurface the
  engine makes and sends once per size; the app's layer shows it, and is
  handed it again for each changed area (at most 60 a second).
- **Size**: the desktop fits the tab at its pixels with Windows at 200% on
  a Retina screen ("Sharp on Retina"), and follows the tab through Display
  Control once its size holds for 0.3 s. A fixed size is only scaled.
- **Zoom** is the session's (100–300%) and ⌘+ / ⌘− / ⌘0 in the tab (the
  menu's font size items, for a desktop). With "Sharp" on, Windows zooms:
  it is asked for a larger scale at the same pixels (up to its 500%).
  Off, this Mac does: fewer pixels, stretched. xrdp ignores the scale, so
  only the second works there — there is no telling from the client which
  kind of server it is, and the form says so.

## Input and certificates

- **Keys go by position** (`RDPKeyboard`, WinPR's Apple table with fixes),
  ⌘ stays with the Mac — except the Edit menu's commands, which the
  desktop view takes and sends as Ctrl and the same key (⌘V hands the
  clipboard over first) — and the session always starts in US English (see
  pitfalls). Ctrl+Alt+Del and the Windows key are in Session and the tab's
  menu.
- **The pointer is the server's.** FreeRDP's `rdpPointer` hands each shape
  over once (RGBA, under an id) and then only which one to show;
  `RDPDesktopView` makes the `NSCursor` at the desktop's scale, so a
  64-pixel pointer from Windows at 200% is 32 points. It is set through
  cursor rects, again on each mouse move (SwiftUI may put its arrow back),
  and at once when the server changes it under a still mouse. The server
  moving the pointer is ignored: the Mac's mouse is the user's.
- **Certificates are the app's** (`ExternalCertificateManagement`): trusted
  by macOS for the host, or by the user before (`rdp_known_hosts` in
  Application Support), or asked in the tab — a change in red. TLS or
  nothing: legacy RDP security has no certificate, and whoever answered
  would get the stored password, so it is off (`FreeRDP_RdpSecurity`).
  FreeRDP then also refuses a server that picks it unasked (`nego_recv`);
  `RDPLegacySecurityTests` plays that server. **A login**
  missing or refused is asked in the tab too, and can be saved to the
  Keychain under the session's password account.

## Clipboard and shared folders

- **The clipboard** carries text and files, both ways, while "Share the
  clipboard" is on. The Mac's pasteboard is looked at once a second, but offered to the
  server only while the keyboard is in the desktop (`RDPDesktopView.hasKeyboard`,
  and again the moment it arrives): a desktop in a background tab never sees
  what is copied elsewhere. Content marked transient or generated
  (nspasteboard.org) is never offered; concealed — a password manager's —
  only on ⌘V, so a password can still be pasted into a Windows login.
- **Files** (`RDPClipboardFiles.swift`). Copied on the Mac, they are offered
  as a flat list, folders first (`RDPLocalFiles`); the server reads them by
  index as it pastes, and the app reads only files in that list, off the
  main thread (`RDPOfferedFiles`) — a server can ask for nothing else on
  the Mac through the clipboard. (An engine gone wrong could, now that it
  is not sandboxed: it reads the disk with the user's rights.) Links are
  left out. Copied on the server, they
  are fetched once the keyboard leaves the desktop (a copy and paste within
  the server fetches nothing) into `$TMPDIR/Termstead Clipboard`
  (`RDPFileDownload`), with the Mac's clipboard emptied meanwhile so a
  paste does not take what was there before; then the clipboard gets the
  files. Progress and a stop button are in the status bar, whatever tab is
  in front. Names from the server that would leave that folder (`..`, an
  absolute path) stop the download.
- **A shared folder** (`RDPOptions.sharedFolder`) is a drive on the
  server, named after the folder (xrdp keeps its first eight characters,
  the DOS name). FreeRDP's `drive` device opens it in the engine. A folder gone since the session was saved is said in the tab, and the
  desktop connects without it.
- **FreeRDP's log** goes to the unified log:
  `/usr/bin/log show --predicate 'subsystem == "com.pavelkhorenyan.Termstead.rdp"'`
  (in zsh, `log` alone is a shell builtin).

## Known pitfalls

- **An app gets one instance of an XPC service.** `_MultipleInstances` in
  the service's Info.plist is honoured for WebKit only: tried, and every
  connection landed in the one process. So all remote desktops share
  `TermsteadRDP`. It also ignores SIGTERM while it has work (libxpc holds
  it back), so a test that wants a crash sends SIGKILL — to its own build's
  engine only. After a crash launchd waits about ten seconds before it
  starts the service again; the crash itself is noticed in milliseconds.
- **xrdp draws before a resize is finished.** After a Display Control
  resize it sends updates while the client is still finalizing the
  reactivation, and stock FreeRDP 3 ended the session over them about one
  time in two. `scripts/rdp-patches/freerdp-reactivation-updates.patch`
  lets them through.
- **Sending the Mac's keyboard layout broke xrdp.** With Russian, keys in
  the session typed no letters at all — only the login screen, which xrdp
  draws itself, took them. Every session starts in US English
  (`RDPKeyboard.sessionLayoutID`); a test types a command into an Xfce
  terminal and checks that it ran.
- **xrdp gives a second login as the same user the first one's desktop**,
  and drops the first with "logged off by user" (Windows does the same
  unless several sessions per user are allowed); `RDPDesktop.explanation`
  says the server's reasons plainly. So `lab-rdp-via-bastion` logs in as
  `lab2`, and both can be open together. A session per connection
  (`Policy=UBC`) was tried and dropped: this xrdp never ends a disconnected
  Xorg session, `KillDisconnected` or not, and test runs filled the lab
  with desktops until its 50-session limit refused logins.
- **FreeRDP asks for a login before the certificate** over TLS (xrdp), and
  after it with NLA (Windows). An empty password must reach FreeRDP as none
  (`NULL`), or xrdp tries to log in with it and shows a black screen.
- **FreeRDP's root log is one per process.** Each session set up its
  appender in `tsr_new`, and two desktops starting together freed it under
  each other: a crash in `WLog_SetLogAppenderType` that ended both, seen
  only now and then in the two-desktop test. It is set up once
  (`pthread_once`).
- **xrdp 0.9 copies no folders**, either way ("skipping directory not
  supported" in `~/.local/share/xrdp/xrdp-chansrv.*.log`), and shows files
  from the client through FUSE, so the lab's container gets `/dev/fuse`.
  The lab tests files only; folders are covered by a test with a pretend
  server, and by Windows.
- **FreeRDP's channels go away on the session's thread.** The clipboard
  and Display Control are used from XPC's queues; a pointer read before
  the session ended and used after was a use-after-free. They are used
  and dropped under `channel_lock`. A clipboard data answer does not say
  what it answers, so a copy made before the last answer came marks that
  answer stale (`pending_stale`): taken as the new copy's, a file list
  became text on the Mac. And a tab closed before the engine's session
  existed must stop it once it does (`stopRequested`).
- **Nothing may reach FreeRDP while it disconnects.** Its input functions
  check that the session runs only on their way in, and
  `freerdp_disconnect` frees the transport and fast-path state they go on
  to use (`rdp_reset`): a mouse move from XPC's queue as the server ended
  the session would use them freed. `tsr_run` calls `closing` first, and
  the engine drops its `session` under `lock`, which `withSession` holds
  through every call into FreeRDP.
- **FreeRDP's threads need autorelease pools of their own.** The
  session's thread and drdynvc's last as long as the session, and what a
  call to the app autoreleases on them stays until the thread ends: every
  512 KB piece of a file copied from the server was kept until the tab
  closed — three copies of 47 MB took `TermsteadRDP` from 22 to 162 MB.
  Each callback in `RDPEngine.run` that talks to the app drains its own
  `autoreleasepool`, and a new one must too. To check, read
  `ri_phys_footprint` (`proc_pid_rusage`) of `TermsteadRDP` across repeated
  copies; it counts the whole process, so desktops other tests open at the
  same time add to it.
- **A URL sent over XPC gives a sandboxed service no access**, which is
  why the engine is no longer sandboxed. Sending the shared folder as an
  `NSURL` looked like it worked: the test read the Mac's file through the
  drive — only through the `temporary-exception.files.absolute-path.read-only`
  on `/` that Xcode adds to a Debug build's sandboxed targets. Writing was
  refused (`deny(1) file-write-create` in the kernel's log), and
  `files.user-selected.read-write` changed nothing. Only a token from
  `sandbox_extension_issue_file`, private API, let it in. Should a target
  be sandboxed again, check its file access in Release, or by writing.
- **xrdp says the user logged on before saying it can.** FreeRDP 3
  announces drives only after the server's User Logged On packet, and
  checks that the server's capabilities offer it; xrdp sends the packet
  before its capabilities, so it was dropped and no drive was ever
  announced. `scripts/rdp-patches/freerdp-rdpdr-early-logon.patch` keeps it
  in mind.
- **A new `Vendor/rdp` does not relink the engine.** The libraries come in
  through `OTHER_LDFLAGS`, which Xcode does not track: after
  `build-rdp-deps.sh`, touch `Helpers/RDP/rdp_bridge.c`, or the engine keeps
  the old FreeRDP.
- **A question the engine waits on must be cancellable.** FreeRDP's thread
  blocks in the callback until the app answers; closing the tab meanwhile
  left it blocked for good. `RDPEngine.disconnect` gives up the question.
- **OpenSSL does not build in a path with a space**, and build paths end up
  in the libraries. `build-rdp-deps.sh` builds in `/tmp/termstead-rdp-deps`
  with `-ffile-prefix-map` and installs under a neutral prefix; no home
  folder path may appear in `Vendor/rdp`.
- **FreeRDP's headers warn**, and `os/log.h` next to WinPR makes `TRUE` and
  `FALSE` ambiguous. `rdp_bridge.c` silences warnings for FreeRDP's includes
  only, and the unified-log forwarding lives in `rdp_log.c` on its own.
