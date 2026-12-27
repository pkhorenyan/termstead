# Termstead architecture

Termstead is a native macOS remote access client. SSH tabs run the system
OpenSSH in a pseudo-terminal rendered by SwiftTerm. The app supplies per-hop
configuration and answers credential prompts through `termstead-askpass`.
The session tree lives in `~/Library/Application Support/Termstead/sessions.json`.
Passwords and private service credentials belong in the login Keychain.
The original design mockup in `VisualReference/` is local and gitignored.

**Names.** The app was developed as "Shellbox"; that name survives only in
the private pre-release history. Everything says Termstead: the bundle, the
bundle id `com.pavelkhorenyan.Termstead` (and with it the UserDefaults domain),
the Keychain service of the same name, the Application Support folder,
`termstead-askpass`, the Xcode project, targets and Swift module. **The data
identifiers are fixed from the first release** — renaming any of them loses
users' sessions, settings or saved passwords. Development launch flags keep
their short `-sb-` prefix. The Help menu has no items of its own — there is no
help book — only macOS's menu search.

**Panes are one `ConnectionStore`.** Each `Connection` carries its `pane`;
`layout`, `focusedPane` and each pane's tab in front live in the store, and
`active` / `activeID` are the *focused* pane's. Everything that acts on "the
tab in front" — menus, status bar, SFTP, sidebar, forms — therefore works
unchanged; only the strips and terminals ask per pane (`tabs(in:)`,
`active(in:)`). Setting `activeID` focuses that tab's pane. A layout with
fewer panes moves tabs to the pane covering the same corner
(`PaneLayout.pane(_:from:to:)`) and closes nothing.

`SessionStore` is the centre of gravity: the tree, the flattening that turns it
into sidebar rows, and every mutation. Views hold no tree logic — rows arrive
with indentation, inherited colour and drop targets already resolved.
`ConnectionStore` is its runtime counterpart: which sessions have live tabs is
read from there, never stored on `Session`.

## Where to start

| Change | Entry points |
|---|---|
| Scenes, commands and forms | `Sources/TermsteadApp.swift`, `Sources/AppState.swift`, `Sources/Views/MainView.swift` |
| Saved tree, import, persistence | `Sources/Model/`, especially `SessionStore`, `SessionReferences`, `SessionPersistence`, `SessionTransfer` |
| Tabs and workspaces | `Sources/SSH/ConnectionStore.swift`, `TabMemory.swift`, `Sources/Views/Terminal/` |
| SSH, local terminals, Telnet | `Sources/SSH/SSHLaunch.swift`, `Connection.swift`, `Helpers/Askpass/`, `Helpers/Telnet/`, `Shared/` |
| Credentials and Vault | `Sources/SSH/KeychainStore.swift`, `AskpassServer.swift`, `Vault.swift`, `VaultOIDC.swift` |
| Forwarding and monitoring | `Sources/SSH/ConnectionStore+Forwarding.swift`, `ServerLoad.swift`, `Sources/Views/StatusBarView.swift` |
| Local, SFTP and S3 browsing | `Sources/SFTP/FileSource.swift`, `FileBrowser.swift`, `Sources/S3/`, `Sources/Views/Files/` |
| Desktop engines | `Sources/RDP/`, `SharedRDP/`, `Helpers/RDP/` and matching VNC directories. Each protocol uses its own XPC service. |
| UI and layout | `Sources/Views/` (Sidebar, Snippets, Sheets, Settings), `Sources/Window/`, `Sources/Components/`, `Sources/Theme/` |
| Resources and updates | `Resources/`, `Sources/AppUpdater.swift`, `AboutPanel.swift`, `scripts/release.sh` |
| Verification | `Tests/` hosted by the app, `TestLab/` fixtures and screenshot scripts, `docs/images/` published captures |

## UI ownership

- The main window coordinates routes and focus. `PaneLayoutView` mounts panes.
  `TabInteraction` handles selection and drag. `TerminalPane` hosts the active
  terminal. A live connection owns its terminal even as its pane changes.
- Sidebar rows arrive from `SessionStore`. The AppKit input layer lives in
  `RowInteractionLayer.swift`. The rail switches sessions, files and snippets.
- `Sources/Views/Sheets/` has a historical name. Forms use movable windows
  via `FormWindow` and `AppModal`. `WindowConfigurator` sets up titlebar accessories.
  `AppearanceView.swift` owns the Settings tabs including Vault integration.

See the [project guide](../../AGENTS.md) for focused reading and commands.
