# Windows and presentation

## The titlebar

Every window names itself through a leading `NSTitlebarAccessoryViewController`
installed by `WindowConfigurator` (`titlebarTitle` / `installTitle(on:text:)`),
with the gear as a second, trailing accessory on the main window. No window
draws a bar of its own: fake bars under the titlebar hit the 28pt painting trap
below. `TrafficLightCentering` has nothing to do at the standard 28pt, but it
stays: it keeps the buttons centred if a window ever asks for a taller bar.

## Known pitfalls

### Window chrome

- **A SwiftUI row whose height equals the ignored top safe-area inset does not
  paint.** A 28pt first row under `.ignoresSafeArea(.all, edges: .top)` reserves
  its layout and draws nothing — background included. 29 and 30 behave the same;
  40 paints. Every window in the app therefore names itself through a leading
  `NSTitlebarAccessoryViewController` (`WindowConfigurator.titlebarTitle`)
  instead of drawing a bar of its own.
- **SwiftUI backgrounds bleed into the safe area; overlays do not.** The window
  uses `.fullSizeContentView`, so any `.background(...)` at the top of the
  content paints up under the titlebar — which split the strip into the
  sidebar's tone and whatever the right column had on top (the terminal's
  near-black on the first-launch screen). `MainView` therefore `.clipped()`s the
  content row, and the titlebar strip is painted by the root background alone
  (`theme.sidebar`). Keep that clip; don't try to match tones column by column.
- **Windows move by their titlebar only** (`isMovableByWindowBackground` is
  off). While it was on, AppKit claimed drags from any view whose
  `mouseDownCanMoveWindow` is true, which is every plain SwiftUI view. The
  titlebar's name accessory is a `TitlebarDragHostingView` so the window can be
  grabbed by its name too.

### Forms and modal sessions

- **A sheet cannot be moved.** AppKit pins it to the parent's top edge for as
  long as it is up, and nothing in `presentationDetents`-land changes that on
  macOS. The forms are therefore plain titled windows added with
  `addChildWindow`, and they close by clearing `AppState.route` — SwiftUI's
  `dismiss` does nothing in a window it did not present, which is why the forms
  take a `\.closeForm` action from the environment instead.
- **`NSApp.runModal` must not start inside a main-queue block.** It is a nested
  run loop, and the serial main queue stays busy with the block that called it
  — terminal output and SwiftUI updates both come through that queue and would
  stall for as long as the form is open. `FormWindowHost` starts it from
  `RunLoop.main.perform` instead. Ending it: `stopModal` only takes effect after
  the current event, so a close that comes from a state change posts a wake-up
  event, and the form closes itself rather than waiting for SwiftUI to apply the
  cleared route.
- **Closing a form can update its presenter from inside the close.** The
  window hands the keyboard back to the main window, and SwiftUI may run
  `FormWindowPresenter.updateNSView` right there. While the route was still
  set, that update opened the form again — a second, modal window the host had
  already let go of, so nothing could close it. Escape over Session settings
  did it, with a sidebar row holding the main window's focus; tests (with the
  app inactive, so no key-window change) never saw it. `FormWindowHost` clears
  the route before closing and ignores `present` while a close is under way.
  `log stream --level debug --predicate 'subsystem == "com.pavelkhorenyan.Termstead"
  AND category == "modal"'` shows each form's open, modal begin and end, and
  where Escape went.
- **An NSWindow created in Swift must set `isReleasedWhenClosed = false`.**
  Otherwise closing releases it on top of ARC, and the close animation later
  touches freed memory — in the tests this crashed the host mid-suite and
  looked like a bug in the modal code.
- **Swapping an `NSHostingController`'s `rootView` leaves the window with no
  first responder.** The new fields draw normally, including the focus ring the
  form paints itself, and every keystroke is dropped until one is clicked;
  `makeFirstResponder(contentView.nextValidKeyView)` does not recover it. A
  window created with its content in place picks the first field by itself, so
  `FormWindowHost` opens a fresh window per form and carries the old one's
  top-left corner over.
- **From macOS 15, SwiftUI owns the pointer inside its hosting view.** An
  AppKit view's `cursorUpdate`/`NSCursor.set()` is overwritten with the arrow
  on the next mouse move. Declare cursors with `.pointerStyle(...)` (see
  `resizeCursor()`), keeping the AppKit path only for macOS 14.
- **Don't use `frameAutosaveName` on SwiftUI's windows.** SwiftUI names them
  itself (`NSWindow Frame appearance`, and type-name keys for a `WindowGroup`)
  and puts its name back, so anything keyed on "already set" runs on every
  update — the saved frame was re-applied each time a theme was picked.
  `FrameKeeper` applies a saved frame once per window and saves on move/resize.
- **AppKit window restoration is off** (`ApplePersistenceIgnoreState`,
  registered in `TermsteadApp.init`). A saved state with no windows in it
  brought the app up windowless — the process running, idle, and no window to
  bring forward. Frames are `FrameKeeper`'s job.
- **A view that reads a store from the environment crashes a test that
  builds it without one.** `SnippetStore` came in for the Snippets tab,
  and every test that mounts `MainView` or the sidebar died with "No
  Observable object of type SnippetStore found" — the whole test process,
  so the run restarted and reported only the tests after it. Give such
  tests the store (`SnippetStore(url: nil)`), and run the full suite after
  adding one: the suites of the feature alone passed.
- **A `LazyVGrid` outside a scroll view can stay empty in a form window.** The
  session form's icon grid kept its height and never made its cells, on
  screen only: an image of the same form taken with `cacheDisplay` (in a test,
  plain or modal, or built as `FormWindowHost` builds it) showed every icon,
  so no test caught it. It is a plain `Grid` now. Use `Grid` for small fixed
  sets; keep the lazy stacks for the long lists inside a `ScrollView`.
