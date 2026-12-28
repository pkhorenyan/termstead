# Terminal, input and tab lifecycle

Start in `Sources/SSH/Connection.swift` for PTY lifetime, `SSHTerminalView`
and `ProcessReaper`. Inspect `Sources/Views/Terminal/` for pane and tab
interaction. Keep SwiftTerm changes recorded in the [patch list](../../Vendor/SwiftTerm/PATCHES.md).
See [workspaces](workspaces.md) for parked tabs and restoration.
For selection and find regressions check `TerminalSelectionTests` and `TerminalFindTests`.

## Broadcast and search

`ConnectionStore` routes input to eligible front tabs in participating panes.
A pane needs a terminal. SFTP, S3, RDP and VNC cannot receive broadcast.
Check both focus and exclusions when changing keyboard or search behavior.
Keep match highlighting separate from the active selection so navigation
can show the match count without writing to the clipboard.

## Commands and logging

- **Snippets** (`SnippetStore`, beside `sessions.json`; in memory, with
  samples or none, whenever the tree is not the user's own). Sent with
  `SSHTerminalView.sendSnippet`, which marks them as a paste is: a
  double-click in the sidebar has a mouse event in progress, and typing
  during one is not broadcast (`aSnippetIsBroadcastLikeTyping`). Lines go
  as typed. `Snippet.pressReturn` controls the final Return. Bracketed paste
  would hold the command until Return. `Snippet.fillingVariables` substitutes
  whole shell arguments once, removes control characters and quotes each value. The keyboard goes back to the terminal after a send.
  ⌃⌥1–⌃⌥9 take the first nine: ⌃ and a digit alone never reached the
  terminal, and ⌃6 is a key in nvim.
- **Logs** (`SessionLog`, `Connection.startLog`): a session's "Log to
  file" (`Session.logs`) starts one as its tab opens, before ssh, so the
  login is in it; Start Logging in the tab's or the Session menu does it
  for any tab. `SSHTerminalView.onOutput` hands every piece of output to
  `LogLineFilter`, which keeps plain lines: escape sequences dropped, a
  lone `\r` starts the line again (a progress bar keeps its last state),
  `\b` takes a character back, and what runs on the alternate screen
  (`?1049h` … `l`) is left out but for the command line that opened it.
  Lines are written on a queue of their own. The folder is
  `ThemeStore.logFolderPath`, a new file per log; prompts that move the
  cursor about (powerlevel10k's right prompt) come out jumbled — the log
  is the stream, not the screen.

## Telnet and local shells

- **A Telnet tab** (`SessionKind.telnet`, `Connection.startTelnet`) runs
  `termstead-telnet` (`Helpers/Telnet`, beside the app's executable) in
  the terminal as ssh would be: macOS has had no `telnet` since High
  Sierra. The protocol is `Shared/TelnetProtocol.swift`, compiled into the
  helper and the app (for the tests): ECHO and SGA from the server, TTYPE
  (XTERM-256COLOR) and NAWS from us, everything else refused, each answered
  once. Until the server says WILL ECHO the terminal is canonical and
  echoes, Telnet's default; raw after. Return goes as CR LF, as PuTTY
  sends it. No login of its own (the server asks on screen), no Files
  tab, no reconnecting by itself. Exit 0 when the server closes, 1 when
  it cannot be reached, 255 when the link is lost. Every lab host runs
  busybox telnetd: `direct`'s on 127.0.0.1:2323 (`lab-telnet`), `app`'s
  through the bastion (`lab-telnet-via-bastion`); user lab, password lab.
- **Telnet through jump hosts.** Unlike a desktop, Telnet needs the terminal
  ssh logs in on, so `termstead-telnet --via socket host port ssh …` is the
  tab's process and ssh its child (`SSHLaunch.plan(tunnelFor:)`, `-N`). It
  leaves the terminal alone while ssh asks for host keys and passwords, and
  waits with no time limit, as a person may be typing. `Connection` sees the
  login by the control socket as usual and forwards the server to a Unix
  socket in the work folder; the helper connects to that and goes on as
  ever. A server the last hop cannot reach shows as ssh's "open failed" and
  an immediate close. ssh ends with the helper, and with the terminal when
  the tab closes.
- **A local terminal** (`Connection.isLocalShell`,
  `ConnectionStore.openLocalTerminal`, ⌥⌘T) runs the account's login shell
  (`getpwuid`, started as `-zsh` so it reads the profile — an app launched
  from Finder has no `PATH` of the user's) in the home folder instead of
  ssh. No plan, no work directory, no login: server load and tunnels have
  nothing to ride, and Return after `exit` starts the shell again. The
  Files tab browses this Mac instead (`LocalFiles`, behind the same
  `FileSource` as `SFTPClient`): "follow the terminal" asks the kernel for
  the folder of the terminal's foreground process (`tcgetpgrp`,
  `PROC_PIDVNODEPATHINFO`), and paths go through `realpath`, which names
  `/private/var` as the kernel does — `URL.resolvingSymlinksInPath` drops
  `/private`, and every Return looked like a move. The shell's start
  calls `onLogin`, so the sidebar turns to SFTP as after a server login. `TabMemory` keeps it as `local`.

## Known pitfalls

### Process exit and rendering

- **SwiftTerm 1.11 may never report that the process exited.** When the pty
  hits end-of-file before its exit monitor fires, `LocalProcess` cancels the
  monitor and the `processTerminated` call is commented out. `Connection`
  watches the pid with its own `DispatchSource`. SwiftTerm's exit code is also
  the raw `waitpid` status: decode it (`Connection.exitCode(fromWaitStatus:)`).
- **A closed tab's ssh must still be collected.** SwiftTerm's `terminate`
  signals the process and stops watching it at once, and `Connection.close`
  ends the tab's own watch, so nobody called `waitpid`: every tab closed
  while connected, every Save & reconnect and every stopped tunnel left a
  zombie until Termstead quit (four after a few minutes of use; the limit
  is 2666 processes per user). `close` hands the pid to `ProcessReaper`.
  `aClosedTabLeavesNoZombie` checks it — a zombie still answers
  `kill(pid, 0)`.
- **SwiftTerm's delegate protocols are not actor-isolated** (the package is
  Swift 5 mode) but call back on the main queue. The relay copies what it needs
  into locals and uses `MainActor.assumeIsolated`; capturing `self` there is a
  Swift 6 error.
- **Shift-drag in mouse-tracking apps** is handled locally by the vendored
  SwiftTerm. `SSHTerminalView.mouseUp` copies on release or preserves the
  text for manual copying across redraws. Other selections use
  `selectionChanged(source:)` and poll the mouse button to copy once on release.
- **SwiftTerm's `Attribute` has no public initialiser.** Keyword highlighting
  (`HighlightPainter`) gets coloured attributes by feeding an SGR sequence to a
  private scratch `Terminal` and reading the cell back; it recolours only cells
  whose foreground is `.defaultColor`, and never on the alternate screen.
- **SwiftTerm sets the I-beam over its whole view**, scroll bar included, and
  both `resetCursorRects` and `cursorUpdate` are closed to overriding.
  `TerminalPane` lays `ScrollerShield` over the scroll bar for the arrow and
  forwards the mouse to it.

### Pane focus and keyboard routing

- **Undo belongs to the running program.** AppKit routes Edit → Undo to
  `SSHTerminalView`. A program such as Codex CLI can request enhanced keys
  with `CSI > 7 u`. When disambiguation or reporting all keys is enabled,
  ⌘Z sends `CSI 122 ; 9 u` (Super+Z).
  Check each broadcast destination independently. On process launch clear both
  screens' keyboard modes so a new SSH session starts with ordinary keys.
  To test, type a prefix in the composer, paste twice, then press ⌘Z once.
  The prefix and first paste should remain. Exit to a shell without enhanced
  keyboard input and verify Undo is disabled.

- **A row of tabs cannot shrink below its icons and buttons.** With enough
  tabs the strip's minimum width passed the window's, and SwiftUI widened the
  whole content instead: the sidebar slid off the left edge and every title
  was squeezed to nothing. `TabBarView` lays the tabs out plainly while they
  fit and in a horizontal `ScrollView` once they do not (`ViewThatFits`). The
  strip carries `layoutPriority(1)` so that it, not the `Spacer` beside it, is
  offered the room first. A horizontal scroll view ignores a mouse wheel
  (only Shift or a sideways swipe moves it), and over SwiftUI's own parts of
  a tab the event never reaches a view of ours, so `TabStripScrolling` takes
  the wheel for the whole strip in a local event monitor.
- **A menu shortcut matches by character, Shift included.** "Bigger" is
  ⌘+, and ⌘= alone — the key people press — matched nothing, since `+` takes
  Shift on most layouts. `AppDelegate.plusForEquals` rewrites ⌘= as ⌘+ in a
  local event monitor, so the menu item still decides whether it is enabled.
  The same rule the other way round: ⇧⌘] and ⇧⌘[ type "}" and "{", so "Show
  Next/Previous Tab" are declared as ⌘} and ⌘{, as Terminal's are —
  `.keyboardShortcut("]", modifiers: [.command, .shift])` never fired
  (`TabKeysTests` checks against the real menu items).
- **Only the focused pane's terminal may take the keyboard.**
  `TerminalPane.Container.mount` used to make every mounted terminal first
  responder; with four panes they took turns. It now does so only with
  `takesFocus`, again when the focus comes to the pane, and once more from
  `viewDidMoveToWindow` — SwiftUI can mount before the view is in a window,
  and the request was lost (it failed one test run in the full suite).
  The other way round: SwiftTerm's `mouseDown` does not take the keyboard,
  so a click into another pane's terminal changed nothing — not the focus,
  not the keyboard. Each container sees clicks on their way in (a local
  event monitor; `mouseDown` is `public`, not `open`) and, when the click
  lands on its terminal, focuses the pane and makes the terminal first
  responder. The find bar lies over the terminal, so the check is a hit
  test, not the bounds. Any other way the terminal takes the keyboard is
  caught by KVO on the window's `firstResponder`. A test that clicks must
  go through `NSApp.sendEvent`: local monitors never see `window.sendEvent`.
  `log stream --level debug --predicate 'subsystem == "com.pavelkhorenyan.Termstead"
  AND category == "panes"'` shows every click into a terminal (and whether
  it was claimed), the keyboard moving, each change of focused pane, and
  Find opening — which is how a report of Find opening in the wrong pane
  was checked.
- **A terminal view moves between containers.** It belongs to its
  `Connection`, so a tab moved to another pane is added to that pane's
  container, which takes it out of the old one. The old container must
  then neither remove it nor size it in `layout` (`holdsMounted`), or the
  two fight over one view. Switching layouts is worse: SwiftUI mounts the
  terminals in the new panes, then updates the old panes once more — with
  the new state — before removing them, and those took the terminals back
  (or the new panes' ones) and carried them out of the window: empty
  panes no click could focus. So `mount` never re-takes a view it lost,
  and a container entering the window reclaims its own; the panes that
  stay have the last word (`PaneWindowTests`).
- **Broadcast input must not carry the terminal's own replies.** A
  program asking the terminal something (cursor position, colours, focus
  in and out) is answered through the same `send(source: TerminalView, …)`
  that typing goes through. `SSHTerminalView` overrides the other entry,
  `send(source: Terminal, …)`, to mark those replies, and also leaves out
  what is sent during a mouse event (mouse reports in vim, htop, the wheel
  on the alternate screen). Snippets are marked explicitly so they can be
  broadcast when invoked with the mouse. Other panes receive those bytes
  through `receiveBroadcast`. An arrow key in application-cursor mode
  arrives in that form everywhere. Clipboard paste forwards the normalized
  text through `receivePaste`, which applies each pane's own bracketed
  paste mode.
- **Dropping a tab on another pane uses SwiftUI's global space.** Strips
  and tabs report `frame(in: .global)` to `AppState.paneStrips` /
  `tabFrames` (not observed), and `TabInteractionView` converts the pointer
  to the same top-left space through the window's content view.
  Off its own strip the tab is *carried*: `AppState.carriedTab` (set once)
  and `carryPoint` (every move, read only by `TabGhostLayer` over the panes
  area, held inside it) draw a copy under the pointer. The pointer is reported before the
  travel, so a tab leaving the strip never takes a slot on its way out. In
  a test window without `.fullSizeContentView` SwiftUI's global space sits a
  titlebar below the content view's: take test points from the frames
  SwiftUI reports, not from the views.
- **SwiftUI drops a command's shortcut when a stock item has it.** File ▸
  Close kept ⌘W and Session ▸ Close Tab showed none, so ⌘W closed the main
  window and left the app windowless — no warning anywhere. The stock group
  is replaced with nothing (`CommandGroup(replacing: .saveItem)`); the forms
  (`FormWindow.performKeyEquivalent`) and Settings (a hidden ⌘W button
  beside Cancel) close on ⌘W themselves. `TabKeysTests` checks the real menu
  for one ⌘W item.

### Find, fonts and the screen buffer

- **A find match is a selection.** SwiftTerm shows it through the selection
  service, so `selectionChanged` fires with no mouse button down and
  copy-on-select would copy every match. `SSHTerminalView.find` sets
  `isFinding` around the call; search through it, not `findNext` directly.
  The match has a style of its own (`Theme.findMatch` / `onFindMatch`, a
  solid fill with its own text color, through the vendored
  `selectedTextForegroundColor` patch); the view swaps it for the
  translucent selection style when a selection is made any other way.
- **SwiftTerm counted a new font's columns over its whole width**, scroll
  bar included, while a resize counts them without it: after a tab was put
  in its pane or zoomed, two or three columns ran under the scroll bar
  until the window was resized. Fixed in the vendored `resetFont`
  (PATCHES.md); `theColumnsFitBesideTheScrollBar` checks it with
  SwiftTerm's own `getOptimalFrameSize`.
- **Prompt icons come from a cascade list.** powerlevel10k and the like draw
  icons from Nerd Fonts' private use area; `ThemeStore.withSymbols` adds the
  bundled "Symbols Nerd Font Mono" (by PostScript name, `SymbolsNFM`) to the
  terminal font's `.cascadeList`, and the vendored `FontSet.withFeatures` carries it to the
  bold and italic faces, which `NSFontManager.convert` derives without it.
  JetBrains Mono has the powerline arrows itself; test with a glyph it
  lacks (U+F07C).
- **`getBufferAsData` is not the screen in order.** Its lines can come out
  rotated: nvim's first line came last, and a fish session looked as if
  nothing it printed reached the terminal. To see what a user sees, render
  the view (`cacheDisplay`) or read `getCharData` by row.
- **fish on the far end.** Commands go through `sh -c`, and `shellQuote`
  keeps backslashes out of the single quotes, which fish reads differently
  from `sh`. fish 4 also sends `CSI = 5 u` at every prompt; see the
  `dispatchCsi` entry in PATCHES.md. It is not in the lab: a throwaway
  container with `apk add fish` is enough to try it.
- **SwiftTerm's `font` setter clears the selection**, even for the same
  font. `TerminalStyle` sets it only when it changed; otherwise every theme
  change dropped a find match or the user's selection.
- **SwiftTerm 1.11 leaked a read op per partial delivery** (fixed in the
  vendored copy): DispatchIO calls the read handler several times per op, and
  re-arming on each call multiplied the read chains. One tab after 300k lines
  held 37k pending ops and 468 MB; with the patch, 126 MB. `ReadChainTests`
  checks that at most one read is outstanding.
