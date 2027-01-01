# Build and run

Use macOS with full Xcode selected. Install command-line dependencies once.

```sh
brew install xcodegen cmake ninja
make build
make run
```

`make build` includes `make setup`, refreshes the generated project using
XcodeGen's cache and builds both native dependencies before Release.
`make generate` just refreshes the project. `make run` starts a new instance
with sample sessions. For an empty session tree use `make clean-run`.
Both launch modes share normal app preferences and can access Keychain.
They protect the real session file but do not simulate a new macOS account.

For a manual launch from another working directory use an absolute app path.
A launch without development flags opens the real session tree. Only use
that mode when testing the installed user experience intentionally.

## Kubernetes

Release builds do not download or bundle kubectl. The Kubernetes tests
that run real CLI commands use a separate Homebrew installation in
`/opt/homebrew/bin` or `/usr/local/bin`. Run `brew install kubectl` before
running those tests. They do not use the application's saved choice.

The managed installer pins the version and both macOS SHA-256 digests in
`KubectlManager.swift`. Update all three together. The update check compares
the installed file with the version pinned in this release. Each managed
workspace verifies a private copy before launch and keeps it until the last
shell closes. System and custom installations run from the confirmed path.
Verify the resulting app
has no `Contents/MacOS/kubectl`, including after incremental builds.

## Dependencies

- **SwiftTerm is vendored** in `Vendor/SwiftTerm` — 1.11.2, the library
  target only, with patches listed in `Vendor/SwiftTerm/PATCHES.md`. It is held at 1.11: 1.12 added Metal shaders, which
  need Xcode's separately downloaded Metal Toolchain to build. Change it only
  through a new entry in PATCHES.md, and keep it free of warnings like the rest
  of the build.
- **Sparkle comes through Swift Package Manager** (a binary framework), so the
  first build fetches it from GitHub. If macOS then asks for the login keychain
  password on behalf of xcodebuild for "github.com", deny it: the repository is
  public, and a stored GitHub login is only being offered.
- **The RDP engine's C libraries are built by a script**, not committed:
  `scripts/build-rdp-deps.sh` (needs `brew install cmake ninja`) downloads
  OpenSSL and FreeRDP at pinned versions and sha256 sums, applies
  `scripts/rdp-patches/`, and builds static universal archives into
  `Vendor/rdp`. About a minute and a half the first time; afterwards it
  returns at once unless a version, a flag or a patch changed. The
  `TermsteadRDP` target refuses to build without it, and says so.
- `Termstead.xcodeproj` is generated from `project.yml` and is **not** committed.
  Adding a source file means re-running `xcodegen generate`.
- The build must stay free of warnings as well as errors.
- Run `scripts/build-vnc-deps.sh` after the RDP script because they share
  OpenSSL. See [VNC](../modules/vnc.md) for library patches and runtime details.
- Use Release to assess interactions. Drag start took 105 ms in Debug
  and 67 ms in Release in an earlier measurement.

## Debug routes

`open build/Build/Products/Release/Termstead.app --args -sb-route <name>` lands
straight on a screen: `newSession`, `newGroup`, `sessionSettings` and
`portForwarding` (with `-sb-session <name>`), `groupSettings` (with `-sb-group <id>`), `quickConnect`,
`empty`, `appearance`.
`-sb-color-picker YES` opens the custom color dialog over the main window.
`-sb-connect a,b,c` opens those sessions' tabs at launch (the first in front), `-sb-layout sideBySide|stacked|grid` splits the window first and then deals those tabs out to the panes in turn, `-sb-broadcast YES` turns broadcast input on over them, `-sb-tunnels a,b` starts those sessions' port forwarding, `-sb-sidebar files`
shows the Files tab, and `-sb-ssh-prefix <file>` puts that file's ssh options
ahead of the generated config (trust settings for a throwaway local sshd; start
one with `Subsystem sftp /usr/libexec/sftp-server` to look at the Files tab).
Appearance can be forced with `-appearance.theme <id> -appearance.followSystem NO`.
Arguments live in the volatile domain and never persist.

A route normally supplies an in-memory sample tree. The `empty` route
supplies no sessions. Routes and test hosts do not reopen saved tabs.
`-sb-sample YES` has its own sample tab and workspace memory.
An explicit `-sb-store <path>` overrides a route's tree and uses a file.
Keep fixture paths separate from user data. Check `SessionStorage.forThisLaunch`
and `MainView.onAppear` when changing restoration.
Use `-sb-route importSessions` or `exportSessions` for transfer forms.
`appearance` opens Settings via MainView. `serverLoadStress` supplies synthetic metrics.

**The Debug menu** (Load Sample Data, Add Test Lab Sessions, Clear All
Sessions — the last without asking) exists only in Debug builds or when any
`-sb-*` flag is given (`DevelopmentLaunch`). Users never see it.

How each screen is reached in normal use:

| Screen | How to reach it |
|---|---|
| Main window | default |
| First launch | a fresh install, `-sb-route empty`, or Debug ▸ Clear All Sessions |
| Connect | double-click a session, its context menu, or ⌘O |
| New session | ⌘N, "Session" in the sidebar footer, or a group's context menu (New Connection…) |
| Session settings | a session's context menu, or ⌘I |
| New group | ⇧⌘N, "Group" in the sidebar footer, or a group's context menu (New Subgroup…) |
| Group settings | a group's context menu |
| Port forwarding | a session's context menu, in the sidebar or on its tab |
| Quick connect | ⌘K (the first-launch screen's own field, otherwise a form); ⌘T for a new tab |
| Local terminal | ⌥⌘T, Session ▸ New Local Terminal, the terminal button beside the tab strip's +, the sidebar's blank-space menu, or the welcome screen's button |
| Settings | ⌘, or the gear at the trailing end of the titlebar |
| Files | the file tab on the sidebar rail, on the side selected in Settings |
| Snippets | the Snippets tab on the rail, or Session ▸ Snippets ▸ Show Snippets; a snippet's form from its "+" or context menu (`-sb-route snippet`, `-sb-sidebar snippets`) |
| Logs | Settings ▸ Terminal ▸ Logs (the folder), a session's "Log to file", Start Logging in a tab's or the Session menu |

The forms are windows of their own, not sheets, so they can be moved aside. A
group's color and a session's icon are set in them; the sidebar only shows them.

## Known pitfalls

- **An ad-hoc build cannot run under the hardened runtime.** Sparkle.framework
  is a separate library, and library validation refuses to load it into an
  ad-hoc app: "mapping process and mapped file have different Team IDs", and
  the app dies at launch. So `Config/Signing.xcconfig` turns the hardened
  runtime off for ad-hoc Release builds, and a real identity in the gitignored
  `Config/Signing.local.xcconfig` turns it back on. Pavel's builds are signed
  with his Developer ID there.
- **Keychain access is tied to the binary.** An ad-hoc build gets a new
  signature on every rebuild, so the first read of an existing item shows an
  access dialog. Builds signed with a stable identity (the local xcconfig
  above) keep their access. That
  is why the helper asks the app instead of reading the Keychain itself, and why
  it waits up to 60 s for an answer. `KeychainStore.contains` reads attributes
  only, which never prompts.
- **"no debug symbols in executable" after an `Info.plist` change is Xcode's,
  not ours.** The dSYM carries a copy of `Info.plist`, so an incremental
  Release build regenerates it from the executable it did not relink — one
  that has already lost its debug information — and warns per architecture.
  A clean build (and so `release.sh`'s archive) has no warning; check there.
