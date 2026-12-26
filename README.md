<p align="center">
  <img src="docs/images/icon.png" alt="Termstead app icon" width="128">
</p>

<h1 align="center">Termstead</h1>

<p align="center">
  <a href="https://github.com/pkhorenyan/termstead/releases/latest"><img src="https://img.shields.io/badge/version-0.18.0-2F6FB5" alt="Version 0.18.0"></a>
  <img src="https://img.shields.io/badge/macOS-14%2B-2F6FB5?logo=apple&logoColor=white" alt="macOS 14 or later">
  <a href="https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution"><img src="https://img.shields.io/badge/Apple-Notarized-3DA639?logo=apple&logoColor=white" alt="Notarized by Apple"></a>
  <img src="https://img.shields.io/badge/universal-Apple%20Silicon%20%2B%20Intel-2F6FB5" alt="Universal: Apple Silicon and Intel">
  <img src="https://img.shields.io/badge/Swift-6-F05138?logo=swift&logoColor=white" alt="Swift 6">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-GPL--3.0--or--later-3DA639" alt="License: GPL-3.0-or-later"></a>
  <a href="https://github.com/pkhorenyan/homebrew-tap"><img src="https://img.shields.io/badge/brew-pkhorenyan%2Ftap-FBB040?logo=homebrew&logoColor=white" alt="Homebrew: pkhorenyan/tap"></a>
</p>

<p align="center">
  A native macOS SSH, SFTP, S3, RDP, VNC and Telnet client for people who keep a lot of servers
  in their head — sessions in a tree, jump hosts, SFTP next to the terminal,
  remote desktops in tabs, your Mac's own shell beside them, and passwords in
  the macOS Keychain. Built for anyone coming
  from MobaXterm who wants the same way of working, as a real Mac app.
</p>

![Termstead with a live session](docs/images/main-window.png)

## Features

- **Sessions in a tree.** Groups and subgroups, colors that the sessions inside
  take on, an icon per session, pinned favorites at the top, search, drag and
  drop to reorder — and the keyboard, as in Finder: arrows to move, Return to
  connect.
- **Tabs you can arrange.** Each carries its session's icon in its group's
  color; drag tabs into any order, step through them with ⇧⌘[ and ⇧⌘], and
  right-click one to reconnect, duplicate or close the rest. When there are
  more than fit, the strip scrolls with the mouse wheel — and if you like,
  the tabs open at quit connect again the next time Termstead starts.
- **Split the window.** Two panes side by side or stacked, or four, from the
  buttons beside the gear. Each pane has its own tabs; drag a tab onto
  another pane's strip to move it there. Broadcast input types into every
  visible pane at once — a yellow line marks each pane that takes it, and
  any pane can be left out.
- **Workspaces.** Save the current tabs, pane layout, sidebar and file folders
  from File → Workspaces. Switch between named workspaces using the title bar
  while established connections stay live in the background. Update a saved
  workspace when its layout changes. With tab reopening enabled, the last
  active workspace returns at launch.
- **Your Mac's own terminal, in a tab** (⌥⌘T, or the terminal button beside
  the tab strip's +): your shell, at home, beside the servers — in any pane,
  part of broadcast input like the rest, with this Mac's files in the SFTP
  tab, following its `cd`.
- **Snippets.** Commands you type often, kept in a Snippets tab beside
  Sessions and SFTP and sent with a double-click or ⌃⌥1–⌃⌥9 to the tab in
  front — or to every pane with broadcast input. A snippet can stop short
  of Return, to finish the command by hand.
- **Terminal session logs.** An SSH, Telnet or local terminal's output to a
  plain-text file with the time on each line — no colors or control codes —
  for a session always, or for any terminal tab when you choose.
- **Tabs come back by themselves.** A connection dropped by sleep, Wi-Fi or
  a VPN reconnects on its own once there is a network again; `exit` stays
  closed.
- **Launch at login.** Enable Open at login in Settings → General and save.
- **Jump hosts.** Chain as many as you need; a jump host can be a saved session,
  with its own user, key or password. Renaming it keeps its saved references
  and credentials working.
- **Import and export sessions.** Use File → Import Sessions / Export Sessions,
  or right-click a folder to export it with its required jump hosts. Review
  imports before adding them, keeping existing sessions or adding renamed
  copies. Import into an existing group with or without the file's folders.
  New exports use `.trstdsessions`. You can still import older `.termstead` files.
  Include saved passwords in an encrypted export for a move to another
  Mac, or leave them out when sharing connection settings. SSH key files are
  not included; check their paths on the destination Mac.
- **Import SSH hosts.** From an empty sidebar, choose Import → Review SSH Hosts
  to preview named hosts in `~/.ssh/config` before adding them.
- **Switch from another client.** Choose File → Import Sessions and select
  a MobaXterm export (.mxtsessions or MobaXterm.ini), an Xshell .xsh file
  or folder, a PuTTY Sessions registry export (.reg), or a CSV file.
  CSV requires a Host column and accepts Name, User, Port, Protocol and
  Folder. Use SSH, SFTP, RDP, VNC or Telnet and separate nested folders
  with slashes. The preview flags skipped entries and key references.
  Set local keys in Session settings. Third-party passwords and commands
  are ignored.
- **Remote desktops (RDP) in tabs.** An RDP session opens as a tab like any
  other, in any pane, and through its jump hosts if it has them. The desktop
  fits the tab and follows it as the window is resized, sharp on Retina
  screens; zoom with ⌘+ and ⌘−. Text and files copy both ways — from Finder
  into Explorer and back — a Mac folder can be shared as a drive, and
  Ctrl+Alt+Del and the Windows key are in the Session menu. The server's certificate is checked as a browser would, and
  one you have not seen before is asked about in the tab.
- **Telnet** for switches, routers and older gear, in a tab like the rest,
  through your jump hosts if need be, with logs, snippets and broadcast input
  — macOS ships no telnet of its own any more, so Termstead brings one.
- **VNC desktops in tabs**. Connect directly or through SSH jump
  hosts using a VNC password or Apple Remote Desktop credentials. The server's
  existing desktop fits the pane or scrolls at a chosen scale. Use View for
  100%, zoom, a full screen tab, or an explicit server resolution request
  (when supported). Option-scroll pans the local viewport; ordinary scrolling
  reaches the remote app. macOS, Windows and Linux keyboard profiles, Balanced /
  Sharp / Fast picture profiles, directional clipboard, view-only mode
  and bounded automatic reconnect are available in session settings. The tab's
  menu can send remote Command-Tab, Alt-Tab and other system shortcuts that
  macOS normally keeps for itself. Direct VNC connections use shorter TCP
  keepalive intervals to detect silent network drops and start reconnecting.
  Require TLS uses X.509 VeNCrypt with certificate and hostname verification;
  Standard VNC needs a trusted network or SSH jump hosts. VNC settings
  can be exported, with saved passwords included in encrypted exports if selected.
  Native macOS Screen Sharing supports Unicode text. File transfers use SFTP.
  To upload or download files on a VNC computer, enable **SSH file transfer
  (SFTP)** inside that VNC session's settings and enter its SSH host, port,
  user and key or password there. An existing saved SSH session is not required.
  The SFTP sidebar then browses that computer's files without opening an SSH
  terminal tab. Paste files from Finder into the sidebar or use
  **Copy for Finder** (⌥⌘C) for the other direction. Drag and drop and
  Upload/Download also work.
  VNC and SSH authenticate separately; the remote desktop's own clipboard
  continues to handle text.
- **Port forwarding.** Local, remote and SOCKS tunnels through every jump
  host on the way, started from a session's context menu on a connection of
  their own, with no terminal. Stop or start each one from the status bar.
- **Server load at a glance.** The status bar shows the CPU, memory, disk and
  network of the Linux server in front, read over the connection already open.
  Click the metrics for details, or enable hover previews in Settings → General.
- **HashiCorp Vault.** Set up a Vault address and a token, Userpass or OIDC login
  in Settings → Integrations. In SSH, SFTP, RDP or VNC session settings,
  choose Vault under Authentication and select a profile. Enter a KV v2 path
  such as `secret/servers/web-01` and the field name, usually `password`.
  An optional username field reads the login from the same secret. For SSH
  and SFTP, choose **Vault → SSH Certificate** to sign the public key alongside your
  private key. Set the SSH mount and signing role. The server must trust the
  Vault SSH CA. Termstead requests a fresh certificate on each connection.
  For OIDC, enter the mount and role and use **Sign in with Browser**.
  Register `http://localhost:8250/oidc/callback` with Vault and the identity
  provider. Termstead shares the token in memory across the profile’s tabs
  and opens the browser for the next login after expiry.
  To try the sample session `lab-vault-oidc`, run `TestLab/lab.sh up` and
  then `TestLab/oidc.sh`. The optional local provider signs in a synthetic
  user automatically and runs until you stop the script.
  Advanced profile settings allow a custom Userpass mount and CA certificate.
  Profiles live in Keychain. Use HTTPS outside the local test lab.
- **Passwords and key passphrases in the Keychain**, entered for you when ssh
  asks — and only for the host they were saved for.
- **Standalone SFTP sessions.** Choose SFTP when setting up a session. Your
  Mac's files open in the sidebar on the side selected in Settings, and the
  server's files open in the connected tab. Drag files and folders between
  the panels to copy them. The transfer queue shows progress, supports
  cancellation and retry, and stays visible
  if the connection drops. Optional macOS notifications report transfer errors
  or completed batches while the app is in the background. Each file panel has
  its own view mode, column widths and optional horizontal scrolling.
  Before resuming an upload, Termstead checks that the partial file matches
  the start of the local file. If the server cannot calculate a checksum,
  Termstead downloads the partial file to temporary storage for this check.
- **S3-compatible storage.** Choose **S3** in New Session and enter the HTTPS
  endpoint, signing region, access key ID and secret. Temporary credentials
  also need a session token. Secrets and tokens are stored in Keychain.
  Enter a bucket to open it directly, or leave it blank to list buckets.
  Choose Anonymous access and enter a public bucket to browse and download
  without credentials. Anonymous sessions are read-only.
  From the bucket list, choose **New Bucket** and enter a name and region.
  The region defaults to the session region. Use a matching endpoint and
  credentials with permission to list and create buckets. Inside a bucket,
  the same toolbar button creates a folder.
  Auto addressing uses virtual hosts for standard AWS endpoints where possible
  and paths for custom endpoints. Both modes can be selected explicitly.
  Drag files or folders between the panels, filter by name, search subfolders,
  or copy an S3 URI. Double-click an object to open a working copy in its
  Mac app. When you save, choose **Replace** in the S3 panel to upload the
  changes or **Keep Local** to keep them on your Mac. Termstead checks the
  object's ETag before replacing it. Use the arrow to download to the Local
  panel or **Download to Downloads** to save directly to Downloads.
  For private endpoints, add **Jump hosts** in the S3 session. Use the
  endpoint name as seen from the last SSH host. Termstead keeps the
  original host name for HTTPS and request signing.

  Select an object or folder and choose **File → Copy on S3** or
  **File → Move on S3** to transfer it directly on the server.
  Enter a full path or end the path
  with `/` to keep the name. Paths start inside the configured bucket, or
  with `/bucket/` if the session lists buckets. Moves copy, verify and then
  delete the originals. If interrupted, check both locations before retrying.
  Right-click an item to rename it. S3 copies and renames preserve the
  storage class. Copies between S3 tabs also carry over supported headers
  such as Content-Type and Cache-Control, plus custom object metadata.
  **Properties** lets you copy the S3 URI. Opening it for a file requests
  the object's headers without downloading the file. Depending on the
  provider, you can see its content type, storage class, server-side
  encryption, version ID and custom metadata.

  Right-click a file and choose **Version History** to copy a version ID,
  download an earlier version to Downloads or restore it as the current
  version. To find deleted files, choose **Show Deleted Objects** in the
  file panel’s view menu. This includes subfolders. Open an entry to see
  its history. Restore creates a new version and keeps the existing ones.
  It requires active bucket versioning and permission to check its status.
  History requires permission to list versions. Some S3-compatible services
  do not support versioning.

  Select S3 files or folders, right-click and choose **Copy Presigned URL**
  or **Copy Presigned URLs**. Choose 15 minutes, 1 hour, 24 hours or 7 days.
  Termstead signs one download link per object locally and copies the links
  one per line. For folders, review the count before copying. The count
  includes hidden files in all subfolders. New objects added later are
  excluded. Anyone who has a link and can reach the endpoint
  can use it to download that object. The link can expire early if the
  credentials expire or access is revoked. Recipients need their own network
  access to private endpoints, including those you reach through a jump host.

  Termstead automatically retries reads and individual upload parts up to
  twice after temporary failures. It respects Retry-After delays of up to
  30 seconds. Longer delays leave the retry to you. If the connection drops
  during deletion or the final upload request, check the destination before
  retrying. The server may already have completed the operation.

  After a failed large file transfer, use **Retry** in the same tab to
  continue from the last completed part. Downloads use ranges and check
  the object ETag. Uploads over 16 MiB use multipart transfers with part
  sizes that grow for large files. Closing the tab discards retry state.

  Termstead checks a selected S3 file's ETag and size before deleting it.
  When you delete an S3 folder, review the number of objects first.
  This includes hidden files, nested folders and folder markers. Termstead
  only deletes keys in that list. It checks each object's ETag and size
  before deletion. If an object has changed or you stop the operation,
  earlier deletions stay in effect. Termstead does not delete buckets
  or purge older versions.
- **Copy between file panels.** In S3 and SFTP, ⌘C remembers the selection
  while the source tab is open. ⌘V starts the copy. S3 copies objects
  on the server, including between tabs and buckets with the same endpoint,
  region, addressing mode, credentials and connection route. SFTP uses the
  server’s `copy-data` extension within one connection when available.
  To move items within one connection, use
  **Cut** (⌘X) and **Paste** (⌘V), or press ⌥⌘V after copying. Cut leaves
  the originals in place until you paste. Press Escape in the source file
  list to cancel a cut. With the remote list focused, ⌘⌫ or Delete asks
  for confirmation before deleting the selected items.
  When a direct copy is unavailable, Termstead asks before streaming
  the data through your Mac in chunks.
  You can skip a conflicting name or keep both copies. Remote copies
  restart on retry. Completed S3 objects may remain after a folder transfer
  stops. To paste into Finder, hold Option in the menu and choose
  **Copy for Finder** (⌥⌘C). This downloads a local copy immediately.
- **SFTP beside the terminal and VNC desktop.** The SFTP tab reuses an SSH
  terminal's connection. A VNC tab opens its configured SSH file connection in
  the background, with separate credentials. When enabled, the sidebar opens on
  files after SSH login. It can follow the terminal's current folder, including
  in a local shell. Drag files in to upload and out to download, or copy and
  paste files with Finder.
- **Edit SFTP files in Mac apps.** Termstead uploads each save and retries
  offline edits when the same tab reconnects. If the server copy changed,
  Termstead keeps both versions. Find unsent SFTP and S3 edits, even after
  closing the tab, under **File → Show Local Edits in Finder**.
- **Import from `~/.ssh/config`** — your existing hosts become sessions in one
  click.
- **Find where you are** (⌘F or ⌥F). Search terminal output, or all participating
  terminals during broadcast input. In a file panel, filter the current folder
  as you type and press Return to search its subfolders.
- **Select through the scrollback.** Drag a text selection above or below
  the terminal to scroll automatically. Selections stay readable in light
  themes and stop before the scrollbar. In apps that capture the mouse,
  hold Shift as you start dragging to select text locally. Release the
  mouse to copy, or press ⌘C if you turned off **Copy text when selected**.
- **Keyword highlighting** of errors, warnings, IP addresses and URLs in output
  the server did not color itself — or, for network gear, interface names,
  up/down and MAC addresses too.
- **Eight themes** — Graphite, Midnight, Ember, High contrast, Nord,
  Synthwave, Daylight, Sepia —
  following macOS light and dark mode if you like, any monospaced font,
  with or without its ligatures, copy on select, Option as Meta. Prompt
  icons (powerlevel10k, oh-my-zsh, Starship) show with no Nerd Font to
  install.
- **It is the real OpenSSH.** Each tab runs the system `ssh`, so your agent,
  `~/.ssh/config`, `known_hosts` and `ProxyJump` all work exactly as in
  Terminal.

![Four servers in four panes, with broadcast input on](docs/images/panes.png)

![A remote desktop in a tab, reached through a jump host, next to ssh sessions](docs/images/rdp.png)

<p align="center">
  <img src="docs/images/sftp.png" alt="Standalone SFTP with Mac files on the left and server files in the connected tab" width="56%">
  <img src="docs/images/session-settings.png" alt="Session settings with S3 selected, including anonymous access and custom endpoints" width="42%">
</p>

## Install

Termstead needs **macOS 14 Sonoma or later**, on Apple silicon or Intel.

**Homebrew:**

```sh
brew install --cask pkhorenyan/tap/termstead
```

**Or download** the latest `Termstead.dmg` from
[Releases](https://github.com/pkhorenyan/termstead/releases/latest), open it and
drag Termstead to Applications. The release is signed with Developer ID and
notarized by Apple.

Termstead keeps itself up to date: it looks for a new version once a day, and
**Termstead ▸ Check for Updates…** does it on demand. Every update is verified
against the project's signing key before it is installed.

## Security and privacy

- Termstead has **no SSH code of its own**. Connections, keys, host
  verification and encryption are all OpenSSH's, as shipped with macOS.
- Passwords and passphrases are kept in your **login Keychain**. A password is
  handed to ssh only for the exact `user@host` it was saved for, and each saved
  secret is offered once — if the server refuses it, you are asked in the
  terminal as usual.
- The ssh configuration for each connection is written to a private temporary
  folder, readable only by you, and deleted when the tab closes.
- Remote desktops are drawn by **FreeRDP in a process of its own**: a crash
  in it ends the remote desktops, not Termstead or its ssh sessions. A
  shared Mac folder is the only one a remote desktop sees. A
  server that offers no TLS, and so cannot prove who it is, is not logged in
  to. Your clipboard reaches a remote desktop only while you are typing in it.
- **Telnet is not encrypted** — passwords included — and the session form
  says so. Through jump hosts, ssh protects it only as far as the last one.
  Use it for gear that speaks nothing else, on a network you trust.
- VNC runs in its own **LibVNCClient** process. Standard VNC password and
  Apple Remote Desktop authentication are supported; classic VNC passwords
  use only their first eight bytes. Servers with no authentication need an
  explicit opt-in. Standard VNC screen traffic is unencrypted; SSH jump hosts
  protect it up to the last hop. Require TLS refuses plaintext and anonymous
  TLS: it needs an X.509 VeNCrypt server. macOS verifies the certificate for
  the destination host; an untrusted or changed certificate asks in the tab.
  Approved fingerprints are saved separately from RDP. Clipboard has
  independent send and receive controls. Text synchronization requires
  keyboard focus and supports Unicode with macOS Screen Sharing.
  Optional SSH/SFTP file access lets a VNC tab browse and transfer files in
  the sidebar. SSH credentials are
  separate from VNC credentials; file copies stage locally until the app quits.
  Edit commands use Command on a remote Mac and Control
  on Windows/Linux; Termstead shortcuts stay local. Fast reduces colors;
  Balanced and Sharp preserve full color. No profile uses lossy JPEG.
- Terminal session logs are written only when you ask, to a folder you choose
  (`~/Documents/Termstead Logs` at first), readable only by you.
- Sessions and snippets are stored in `~/Library/Application Support/Termstead/`
  (`sessions.json`, `snippets.json`). Nothing is sent anywhere: no accounts,
  no analytics.

## Keyboard shortcuts

| | |
|---|---|
| New session / New group | ⌘N / ⇧⌘N |
| Connect to the selected session | ⌘O |
| Session settings | ⌘I |
| Quick connect by address | ⌘K |
| New tab / Close tab | ⌘T / ⌘W |
| New local terminal | ⌥⌘T |
| Send snippet 1–9 | ⌃⌥1 – ⌃⌥9 |
| Previous / next tab | ⇧⌘[ / ⇧⌘] |
| Split vertically / horizontally | ⌘D / ⇧⌘D |
| Previous / next pane | ⌘[ / ⌘] |
| Broadcast input to the visible panes | ⌥⌘I |
| Hide / show the sidebar | ⌘B |
| Find / Next / Previous | ⌘F / ⌘G / ⇧⌘G |
| Text size in the tab — or a remote desktop's zoom: bigger / smaller / default | ⌘+ / ⌘− / ⌘0 |
| Settings | ⌘, |

Double-click a session to connect. A closed tab keeps its output — press Return
to reconnect, or choose Reconnect from the tab's menu. Drag a tab to move it;
the middle mouse button closes it.

Once you click in the session tree, the keyboard moves through it:

| | |
|---|---|
| Move up / down; extend the selection | ↑ / ↓; ⇧↑ / ⇧↓ |
| Open a group, or go into it / close it, or go up | → / ← |
| Connect every selected session; open or close a group | Return |
| Delete the selection | ⌫ |
| Back to the terminal | Esc |

↓ in the search field goes to the first session found, so typing a few letters
and Return is enough to connect.

## Build from source

```sh
brew install xcodegen cmake ninja
scripts/build-rdp-deps.sh   # FreeRDP and OpenSSL for the RDP engine, once
scripts/build-vnc-deps.sh   # LibVNCClient for the VNC engine, once
xcodegen generate
xcodebuild -project Termstead.xcodeproj -scheme Termstead -configuration Release \
  -derivedDataPath build build
open build/Build/Products/Release/Termstead.app
```

Architecture, tests and development notes are in [CLAUDE.md](CLAUDE.md).

## License

Copyright © 2026 Pavel Khorenyan.

Termstead is free software: you can redistribute it and/or modify it under the
terms of the GNU General Public License as published by the Free Software
Foundation, either version 3 of the License, or (at your option) any later
version. It is distributed in the hope that it will be useful, but without any
warranty; see the [LICENSE](LICENSE) for details.

The Termstead name and the app icon are not covered by that license. Forks are
welcome, under a name and an icon of their own, so that nobody mistakes them for
this app.

It includes [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm) by Miguel de
Icaza (MIT), vendored with small patches,
[Sparkle](https://sparkle-project.org) for updates (MIT),
[FreeRDP](https://www.freerdp.com) for RDP,
[LibVNCClient](https://libvnc.github.io/) for VNC (GPL-2.0-or-later), and
[OpenSSL](https://www.openssl.org) for cryptography (FreeRDP and OpenSSL are
both Apache-2.0; FreeRDP is
built with small patches, in `scripts/rdp-patches`), and the typefaces
[JetBrains Mono](https://www.jetbrains.com/lp/mono/) and
[IBM Plex Sans](https://www.ibm.com/plex/), both under the SIL Open Font
License 1.1, with the icons of
[Nerd Fonts](https://www.nerdfonts.com)' Symbols Nerd Font (MIT, its icons
from projects under MIT, CC BY 4.0, Apache-2.0 and OFL). Their license
texts travel inside the app, in `Contents/Resources/Licenses`.
