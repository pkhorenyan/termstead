# VNC engine and file access

See [native patches](../../scripts/vnc-patches/README.md), the [Linux lab](../../TestLab/vnc/README.md)
and the [macOS lab](../../TestLab/macos/README.md). Run `make test-vnc` for the Linux clipboard.

`scripts/build-vnc-deps.sh` builds LibVNCClient 0.9.15 as a static universal
library in `Vendor/vnc` (gitignored). Run it after `build-rdp-deps.sh`: it uses
that build's pinned OpenSSL for Apple Remote Desktop authentication. The new
target `TermsteadVNC.xpc` is separate from the RDP engine. Sources, checksum,
build flags and the RFB 3.3 authentication allowlist patch are kept in the
repository; the GPL-2.0-or-later license ships in `Resources/Licenses/`.

## XPC and rendering

- `SharedVNC/VNCProtocol.swift` is the XPC interface; the app hands over a
  connected TCP socket or the end of the existing SSH Unix-socket tunnel.
- `Helpers/VNC/` owns LibVNCClient on one thread. Input is queued onto that
  thread, never sent while a decoder is running on another queue. Shutdown
  interrupts partial reads; SO_NOSIGPIPE prevents closing one desktop from
  killing the shared VNC engine. Changed rectangles are copied into a shared
  BGRA IOSurface, with opaque alpha, and shown by the app's layer.
  Drain `rfbClient.buffered` and `SSL_pending` before waiting on the socket:
  both libraries read ahead, so select can strand a complete message.
- **The VNC worker waits on the network socket and a nonblocking input pipe.**
  `input-wakeup.patch` adds a wait hook in LibVNCClient's read path, so input
  is also flushed when a partially received frame waits for data. Library
  access remains on the same worker thread. Do not restore 10 ms idle polling
  or move library writes to XPC callback threads. Disconnect shuts down the
  network socket and wakes the pipe; the pipe descriptors outlive the worker.
  Direct TCP VNC configures 30-second keepalive idle, 10-second probes and
  three misses in `RDPSocket`; SSH tunnels already use ServerAliveInterval.
- **WITH_LZO=OFF does not remove Ultra/UltraZip:** LibVNCClient falls back to
  bundled minilzo. `disabled-ultra.patch` rejects both before decoding because
  Termstead does not request them and the bundled UltraZip parser has an
  out-of-bounds read (GHSA-87q7-v983-qwcj). Keep the unsolicited-encoding tests.
- **VNC cursors are local.** Advertise RichCursor/XCursor with
  `useRemoteCursor`, convert BGRA plus the decoded mask to RGBA, and send only
  the shape and hot spot through XPC. The app caches a native cursor at the
  desktop's displayed scale. Mouse movement must never wait for the server to
  paint a cursor into a frame. `empty-cursor.patch` forwards zero-sized cursor
  shapes too, so a server can hide the local cursor. Keep cursor changes and
  resizes invalidating the view's cursor rectangles, as in the RDP view.
- `Sources/VNC/` owns the tab's lifecycle, login questions, view, RFB keysyms
  (including Unicode), pointer mapping and text clipboard. The server's
  framebuffer fits the tab or lives in `VNCViewport` at 25–400% with native
  scrollbars. Option-scroll pans locally; ordinary scroll is remote. Rendering,
  cursor scale and pointer coordinates share `shownRect`. The persistent
  viewport moves with the tab; `TerminalPane.Container.keyboardView` focuses
  its document view. `presentsDesktop` hides other panes/chrome without
  modifying the layout; native fullscreen exit restores it.
  Server resizing is explicit, capability-gated and unavailable in view-only
  mode. Desktop dimensions are capped at 8192 per edge and 16M pixels.

## Authentication and clipboard

- Authentication is restricted to VNC password and Apple ARD, with an
  explicit option for no authentication. The patch applies the same allowlist
  to RFB 3.3 as to 3.7/3.8. Standard mode retains that policy. Require TLS
  permits VeNCrypt X509VNC/X509Plain (username required) and explicitly opted
  in X509None only. `verified-tls.patch` filters VeNCrypt subtypes and delivers
  the peer PEM chain before VNC credentials. macOS evaluates the original
  destination name, including through jump hosts, using `RDPCertificate`.
  VNC pins use `vnc_known_hosts`, separate from RDP. Changed pins always ask.
  Closing a tab cancels the engine's certificate semaphore under a lock.
  OpenSSL's deferred verification callback is safe only because the post-TLS
  app verification must succeed before authentication; keep that ordering.
  Pin OpenSSL's default provider for the engine's lifetime: the upstream DES
  helpers load/unload providers on classic VNC login, disabling automatic
  provider fallback and leaving later SSL_CTX_new without ciphers otherwise.
  Test alternating classic/TLS logins in the same engine process.
- Balanced (stored as `automatic` for old sessions) uses full color/ZRLE with
  compression 2, Sharp full color/compression 6, and Fast reduced RGB565 color
  ranges/compression 1 (32-bit storage on the wire).
  Convert to BGRA in a separate display buffer: never change the decoder's
  framebuffer, which CopyRect and subsequent updates still use. Cursor
  channels use the same pixel-format maxima. No JPEG is compiled in.
- Clipboard directions are enforced in both app and engine. Keyboard profiles
  map Edit commands to Super/Command on macOS, Control on Windows/Linux;
  app shortcuts stay local. The tab and Session menus send selected system
  shortcuts explicitly through `VNCDesktop.press`. `VNCDesktop` retries drops
  only after a successful connection, at 2/5/10/30/60 seconds, then ends.
  Authentication and certificate
  failures ask/stop, never retry automatically. Stopping cancels retries.
- **Apple Screen Sharing needs its own pasteboard messages.** Standard
  ClientCutText reaches the Mac but creates only legacy `TEXT`, not the
  Unicode flavor modern apps read. `server-version.patch` retains the
  original banner: use the Apple path only for `RFB 003.889`, even though
  the connection negotiates 3.8. ViewerInfo's command bit 20 plus AutoPasteboard
  (0x15, selector 1) enable change notifications (0x14, command 2).
  ClipboardFetch (0x0b, **eight bytes**) gets a ClipboardSend (0x1f) archive;
  sending the same archive with `public.utf8-plain-text` supports Unicode.
  `vnc_apple_clipboard.c` bounds decompression and every archive field. The
  archive is Z_SYNC_FLUSH-framed; ordinary end-of-stream-only decoding fails.
  Requests run only with keyboard focus, with one outstanding at a time.
  Carry the local pasteboard revision through XPC and discard stale replies;
  identical echoes must not rewrite the clipboard. Do not poll the server.
  Protocol reference: https://github.com/renegadelink/iShareScreen/blob/main/src/isharescreen/proxy/protocol/clipboard.py
  Verified on native macOS 26.6.2, including Unicode and focus transitions.
  Native macOS Screen Sharing synchronizes text only. File transfer uses the
  optional SSH/SFTP access configured inside the VNC session, displayed in the
  Files sidebar without an extra terminal tab. VNC and SSH authenticate
  separately. The isolated macOS VM under `TestLab/.state/macos` remains
  available for text clipboard and SFTP integration checks; preserve its disk
  and downloaded image when stopping the VM. `VNCMacOSTests` is opt-in and
  verifies Unicode text and focus. `VNCAppleClipboardTests` uses a socket peer
  and needs no external server. See `TestLab/macos/README.md` for lab details.
- Retry budgets are renewed after 30 seconds of **continuous** connection,
  measured with monotonic uptime when it ends. A long backoff must not count
  as stability. The SSH tunnel's budget follows the same rule, whichever
  disconnect callback arrives first.
  A manual reconnect starts a fresh budget; an automatic retry preserves it.
- `Session.vncOptions` is optional for old-file compatibility. Session
  archives already preserve protocol-specific fields and passwords. VNC is
  excluded from snippets, broadcast input and terminal Find.

## Linux file clipboard

- **Linux clipboard control pipes must suppress SIGPIPE per descriptor.**
  Closing the linked SSH tab used to terminate the app during a queued write;
  `try? FileHandle.write` cannot catch a signal. Set F_SETNOSIGPIPE on stdin,
  serialize writes/close, cancel the response read source before closing its
  descriptor and discard old-generation callbacks. The close-tab regression
  explicitly restores SIGPIPE's default action (XCTest launchers may ignore it):
  it crashed with "signal pipe" before the fix. Verify VNC stays connected and
  the clipboard can link to SSH again. Keep this check in the Linux lab suite.
- **Linux file clipboard uses an explicit SSH/SFTP connection.** TigerVNC's
  X11 clipboard exports text, not file-manager URI selections. The VNC tab's
  Linux File Clipboard menu selects saved SSH settings for the desktop user.
  VNCDesktop owns a background, tunnel-only Connection outside ConnectionStore:
  no extra tab or automatic port forwards. Its login terminal is mounted in
  VNCPane only while authenticating. Once logged in, VNCLinuxFiles runs
  Resources/VNC/linux-clipboard.py through that master; SFTP shares it.
  VNC close/disconnect stops helper then SSH. Automatic VNC reconnects keep the
  runtime SSH plan and start it again. Credentials stay in the saved session's
  Keychain accounts; renames update both running and retry plans. Python 3 +
  PyGObject + GTK 3 are required; X11 only. No remote service, listening port
  or automatic host matching. A new VNC tab needs its SSH settings selected.
  GTK serves text/uri-list, x-special/gnome-copied-files and KDE's copy marker.
  Check the returned selection's actual type: xclip answers unsupported URI
  requests with UTF8_STRING, which must remain text, even if it looks like a URL.
  Publication waits for GTK ownership and a TARGETS response/flush before its
  SSH acknowledgement, with a bounded fallback for desktops without watchers.
  Right clicks with local files prepare publication before forwarding the
  mouse down/up pair, without Ctrl+V; uploads can delay the menu. Never cache
  GTK's ownership acknowledgement alone: Thunar's can-paste is set on TARGETS
  replies, and otherwise the first menu remains grey. Context preparation must
  preserve concealed-clipboard protections. Cache the published revision, and
  invalidate on metadata-only owner-change events even in send-only mode.
  A synchronized local revision can be replaced by a remote file-manager Copy
  without requiring a local key event; a newly copied local selection is kept.
  SFTP writes unique private staging directories, never the visible
  destination; Thunar/Nautilus resolve collisions through their normal Paste UI.
  Roots retain their names. Reject links, special files and newlines (SFTP's
  batch protocol); cap roots/items/bytes. Completed uploads remain pasteable
  after closing the bridge, and marked, owned, private caches older than seven
  days are pruned on the next start. Incomplete uploads are removed on cancel.
  Direction and focus checks apply before reading selections. Explicit Copy
  keeps one bounded request alive after switching to Finder; a changed local
  clipboard invalidates it. Never publish background unsolicited changes.
  Expired URI selections are normal after files have been deleted: ignore
  FileNotFoundError in passive inspection, atomically discard the stale file
  selection and never fall back to sending its URI text. Upload/download
  failures still surface. Test fixtures must not poison the shared X11
  clipboard after cleanup. TestLab/vnc/test.py runs cleanup-clipboard.py in
  finally; it clears only typed URI selections under missing UUID fixture
  roots, never valid files, text or unrelated paths. A live regression starts
  with a deleted fixture URI, checks no error/text event, then downloads a
  subsequent valid selection through the same helper.
  Run `python3 -B TestLab/vnc/test_clipboard.py` and `python3 TestLab/vnc/test.py`;
  `--via-bastion` exercises the SSH/SFTP route through the jump host. Keep live
  clipboard suites sequential: they share the test desktop. Test credentials
  and SSH master live in a private /tmp directory, not Documents/TCC.

## Lab coverage

- The lab's `vnc` service reuses the RDP image's Xfce installation, adding
  TigerVNC, SSH and GTK: localhost:5901 directly, SSH localhost:2203
  (lab-vnc-ssh), vnc:5900 through lab-bastion,
  password `lab`. `lab-vnc`, `lab-vnc-tls` (self-signed X.509) and
  `lab-vnc-via-bastion` are sample sessions. Only rebuilding the VNC image is
  needed for entrypoint changes; do not discard the cached RDP base.
- `VNCSessionTests`, `VNCProtocolTests` and `VNCLabTests` cover persistence,
  encrypted transfer, legacy authentication policy, malformed dimensions,
  pixels, real connections and reconnects, jump hosts, keyboard and clipboard.
