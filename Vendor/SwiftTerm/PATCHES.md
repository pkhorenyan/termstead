# Changes to SwiftTerm 1.11.2

Vendored from github.com/migueldeicaza/SwiftTerm at tag `v1.11.2` (MIT, see
`LICENSE`). Termstead stays on 1.11: 1.12 added a Metal renderer whose shaders
need Xcode's separately downloaded Metal Toolchain to build.

Only `Sources/SwiftTerm` is kept (without `Documentation.docc`), and
`Package.swift` declares the library alone.

## Distinguish keyboard modes from cursor restore

Plain `CSI u` restores the cursor. Private forms of `CSI u` used by the
[kitty keyboard protocol](https://sw.kovidgoyal.net/kitty/keyboard-protocol/#progressive-enhancement)
leave the cursor alone. Each screen keeps a bounded stack of keyboard flags
for push, pop and set. Termstead uses the disambiguation and report-all-keys
flags to decide when to send ⌘Z. Queries remain unanswered because the
rest of the keyboard protocol is incomplete. Font changes and resizing
preserve the mode. A remote soft reset clears the current screen's stack.
Starting a new PTY clears both stacks and any incomplete escape sequence.

## Shift-drag in mouse-tracking applications

On macOS, Shift at mouse-down keeps the press, drag and release local while
an application tracks the mouse. The selection can scroll past the viewport
and survives incoming output during the drag. Termstead overrides `mouseUp`
to copy on release or call `preserveShiftSelection()` for manual copying.
In the latter case the highlight survives redraws and ⌘C reads the text
as it was on release. Changing the selection, disabling mouse tracking or
switching screen buffers discards the saved text. Outside mouse tracking,
Shift-click still extends the current selection.

## Keep reverse navigation in sync with the match counter

When two literal matches overlap, reverse search uses the same left-to-right
non-overlapping ranges as forward search and the counter. This keeps the
selected match numbered when searching for repeated text. Cycling back from
the first match also covers the bottom row and wrapped continuations.

## Highlight every visible search match

The macOS renderer draws secondary search matches separately from the active
selection. For literal searches SearchService scans the visible rows plus
enough wrapped text to match across either edge. It maps UTF-16 offsets to
terminal cells in one pass, including wide glyphs. Scrolling reuses the rows
still visible. Output and resizing invalidate the cache. Forward navigation
skips continuation rows already searched as part of the same logical line.
Regex and whole-word previews use SearchEngine with an exclusive end row.
A separate literal count scans logical lines in scrollback, yielding between
batches and discarding a count if new output changes the buffer mid-scan.
`clearSearch(clearSelection:)` allows closing a preview without
discarding a manual selection. The existing navigation and copy behavior stays
separate from the secondary highlights.

## Resize the canvas separately from the terminal grid

The macOS view offers `setFrameSize(_:resizeTerminal:)` so the host can move
the canvas and its trailing scrollbar on every drag event while throttling
scrollback reflow. Applying the grid size also works when the frame already
matches, allowing the last deferred resize to settle correctly. The standard
`setFrameSize(_:)` continues to resize both immediately.

## Redraw the macOS caret when focus tracking changes

Changing `caretViewTracksFocus` invalidates the caret immediately. Termstead
uses this to highlight panes receiving broadcast input as the group changes.
It also reapplies the blink style when focus or broadcast participation changes,
so broadcast recipients keep blinking after another pane takes the keyboard.
Blinking pauses when the terminal's own window loses key status and resumes
when it becomes key again. Steady cursor styles remain steady.

## Scroll down uses the full width with horizontal margins disabled

`CSI Ps T` used the stored horizontal margins even when margin mode was off.
In a fresh alternate screen this could move only the first column, leaving
stale text after nano inserted rows. The command now uses the full width when
margin mode is off and respects explicit margins when it is on.

## Mouse wheel input for terminal applications

`TerminalView.scrollWheel` sends wheel events using the application's mouse
protocol and pointer position. In the alternate screen without mouse reporting,
`scrollWithArrowKeys` allows cursor-key scrolling with the negotiated cursor
mode. Trackpad deltas accumulate by cell height. DEC private mode 1007 can be
set, reset and queried by applications and defaults to enabled after a reset.
The normal buffer also accumulates precise deltas by cell height, including
momentum. Discrete mouse wheels retain the existing scrollback acceleration.
Fractional line deltas from non-precise scrolling devices accumulate before
applying that acceleration or sending application input. A partial positive
step previously truncated to zero and incorrectly scrolled downward. Remainders
are cleared when switching between pixel and line units.
Legacy mouse coordinates are clamped before conversion to a byte so wide
terminal windows can report wheel input without an integer overflow.

## Keep the scrollback viewport on new output

`Terminal.scroll` now derives whether to follow new output from the active
buffer's viewport and live position before it appends a line. Wheel and
scrollbar movements already update the viewport. If the buffer is full, the
viewport index moves back as old lines are discarded to keep the same text
visible for as long as that text is retained. See Termstead issue #7.

## LocalProcess: one read at a time

`LocalProcess.childProcessRead` re-armed `io.read` on every call of its
DispatchIO handler. DispatchIO calls that handler several times per read op —
partial deliveries with `done == false`, then a final `done == true` — so each
partial delivery started another read chain. Under fast output the chains
multiplied: after 300k lines one tab held 37k pending `OS_dispatch_operation`s
and serial queues, and ~380 MB of heap pages they pinned (45 MB live).

The next read is now armed only when `done` is true. `readsArmed` and
`readsCompleted` count them for Termstead's tests. Upstream fixed the same bug
in later releases (see the "Two gates on re-arming the next read" comment in
v1.20's `LocalProcess.swift`).

## Warnings

`MacTerminalView.swift`: `case .moveWindowTo(let newX, let newY)` bound values
it never used, a warning that the remote package used to hide. Termstead's
build is kept free of warnings, so the bindings are dropped.

## TerminalView.setNeedsDisplay(rows:)

A public way to redraw a range of screen rows, computed as `updateDisplay`
computes its own region. Termstead's keyword highlighting recolours cells
itself and used to redraw the whole view each time; `cellDimension`, which
the row geometry needs, is internal.

## TerminalView.selectedTextForegroundColor

A selection only ever changed the background of its cells, and their text kept
its own color. Termstead draws a find match as a solid fill, which in a dark
theme sits under light text, so the fill needs a text color of its own. `nil`,
the default, keeps the upstream behaviour; when set, the glyphs of selected
cells (box drawing and block elements included) take it.

## FontSet: bold and italic keep the base font's features

`FontSet` derives the bold, italic and bold-italic fonts with
`NSFontManager.convert(_:toHaveTrait:)`, which drops the base font's feature
settings. Termstead turns ligatures off through those settings (Settings ▸
Appearance ▸ Ligatures), and bold or italic text still drew them.
`FontSet.withFeatures(of:_:)` carries the base font's `.featureSettings` over to
each derived font, and its `.cascadeList` with them: the fonts glyphs the
base font lacks come from (Termstead's Nerd Font symbols, for prompt icons).


## resetFont: columns less the scroll bar

Setting a font recomputed the columns from the view's whole width, while a
change of size (`processSizeChange`) counts it less the scroll bar
(`getEffectiveWidth`). After every font change — a tab put in its pane, ⌘+
and ⌘− — the terminal had two or three columns too many, and their text ran
under the scroll bar until the window was resized. `resetFont` counts the
way `processSizeChange` does.


## windowCommand: two cases named resizeTo

`WindowManipulationCommand` had `resizeTo(cols:rows:)` and `resizeTo(lines:)`.
In `TerminalView.windowCommand`, `case .resizeTo(_):` matched only the second,
yet the compiler still took the switch for exhaustive (and refused
`.resizeTo(cols: _, rows: _)`). `CSI 8 ; rows ; cols t`, which any program on a
server may print, reached the trap for an unexpected enum case and ended the
app with all its tabs. The second case, which nothing sends, is now
`resizeToLines`, and the switch names both.


## DECRQSS: a request that is not ASCII

`DECRQSS.unhook` force-unwrapped the request to log it as unknown, and the
request is nil when its bytes are not ASCII. `ESC P $ q 0xFF ESC \\` from a
server ended the app. Found by feeding the terminal random sequences.


## terminate: stop the read in progress

`terminate` closed its `DispatchIO` without `.stop`, which waits for the read
in progress, and on a quiet terminal that read never ends. The pseudo-terminal
stayed open, so the program got no hangup, and `SIGTERM` alone does not end an
interactive zsh: every local terminal closed left its shell running, and every
tab its descriptor.


## dispatchCsi: a prefix makes another command

`dispatchCsi` picks a handler by the final byte, and the cursor movement,
scroll and restore handlers never look at `collect`. `CSI = 5 u`, the kitty
keyboard protocol's request that fish 4 sends at every prompt, ran as `CSI u`,
restore the cursor: typing and output landed at the top of the screen, over
what was there. `CSI ? u`, `CSI > 1 u`, `CSI < u`, `CSI ? 1 ; 1 S` and the
like did the same. Private `CSI u` sequences now have a separate handler
for keyboard modes. The other finals with a prefix or an intermediate
go to the fallback, which logs them.

## Selection: rectangular blocks

Option-drag selects the same columns across physical rows. Shift-Option-drag
uses the local selection override during mouse reporting. Drawing and copying
share the column range, including wide glyphs at either edge.

## Selection: scroll while dragging past the viewport

The selection computed an autoscroll speed but never started a timer; its
unused callback scrolled upward in both directions and did not extend the
selection. A weak timer on the main run loop's common modes now scrolls in
the pointer's direction and extends to each newly visible edge, even while
the pointer is still. Distance past the edge controls the speed, capped at
twelve lines per tick. Reentering, releasing, removing the view, reaching
the buffer's end, or handing the mouse to a terminal application stops it.
The initial press is kept as the selection's anchor, including when the
first drag event is already outside the view.

## Selection: double-click on a symbol

A double-click selects the whole glyph for emoji and other symbols,
including when it lands on the second cell of a wide glyph.

## Drawing: leave the scroll bar outside the terminal canvas

The last cell's background was extended to the view's full width, painting
the selection underneath the scroll bar and showing through its track.
The macOS renderer is clipped to `getEffectiveWidth`, the same width used
to calculate columns, so text, backgrounds and images stay in the canvas.
