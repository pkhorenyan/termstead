# Sidebar input and dragging

## The sidebar's mouse layer

Clicks and drags in the tree are handled by `RowInteraction`
(`Sources/Views/Sidebar/RowInteractionLayer.swift`), a small `NSView` mounted as
an `.overlay` on every row — not by SwiftUI gestures.

The reason is latency. A row used to carry a `Button` for its primary action and
`.onTapGesture(count: 2)` on the same view. SwiftUI resolves those exclusively,
so the single click could not fire until the double-click window had passed.
Measured on a stand-alone harness: **357 ms** for that pair against **3 ms** for
the button alone and **0.8 ms** for the AppKit layer. No CPU is burned during
the wait, which is why every profiler said the sidebar was idle while it felt
unusable. `NSEvent.clickCount` is known on the first `mouseDown`, so both
actions run on the press with nothing to wait for.

| Row | Click | Double-click | Drag source | Accepts |
|---|---|---|---|---|
| Session | select | connect | yes | above / below |
| Group | select | expand / collapse | yes | above / below / inside |
| Top-level header | select | expand / collapse | yes | inside |
| Pinned | select | connect | no | nothing |

There is **one icon column per depth**, shared by groups and sessions: a group's
folder sits in the same 18pt box as a session's glyph, at
`SessionStore.indentBase + depth * indentStep` (14 + depth × 8). The disclosure
chevron hangs in the indentation to the *left* of that column rather than in
front of it, which is why `indentBase` exists at all — it is the gutter the
chevron needs at the shallowest level, and at 14 it is exactly
`SidebarMetrics.chevronInset` with nothing to spare. Going lower makes that
spacer's width negative, SwiftUI clamps it to zero, and the section headers
silently stop lining up with the icons beneath them. Putting the chevron in
front instead pushes every row right by its width, and then a session (which
has no chevron) has to reserve the same space or its icon lands *left* of its
own parent folder.

The chevron stays a SwiftUI button underneath the layer, which hands its strip
back through `hitTest` (`RowInteraction.passthrough`). Right-clicks select the
row (`onContextClick`) and then pass through, so `.contextMenu` is still
SwiftUI's — and that menu is the only way to pin a session.

## Dragging

Sessions and groups are dragged with the mouse. The vertical position inside a
row decides what happens: on a session the upper and lower halves insert above or
below it; on a group the outer quarters do the same while the middle half moves
the item inside, the split `NSOutlineView` uses. The strip under the last row
pulls a group out to the top level.

`SessionStore.drop(_:to:)` takes a `DropTarget` — a parent and a child index — so
rows can be reordered within a group and not only re-parented. `canDrop(_:to:)`
holds the rules: a group cannot land inside its own subtree, a session always
needs a group, and landing on either side of your own slot is refused so nothing
flickers. Moving down inside one parent shifts the index by one, because
detaching the row first closes the gap.

Drawing the drop indicator inside the `NSView` keeps a drag from touching
SwiftUI state, so crossing rows invalidates nothing. Hovering over a collapsed
group for ~450 ms opens it, and a drag near the top or bottom edge scrolls the
list.

## Known pitfalls

- **`.overlay`, not `.background`, for an AppKit interaction layer.** As a
  background the view is hit-tested and returns itself, yet SwiftUI still
  swallows the `mouseDown`. On top, it must hand back the strips SwiftUI still
  owns (`RowInteraction.passthrough`, and right-clicks for `.contextMenu`).
- **A `Button` plus `.onTapGesture(count: 2)` on one view costs 357 ms** before
  the single click fires. Never pair them.
- **`SessionStore.flattened` must stay pure.** It runs from `body`; writing to
  observed state there invalidates the view drawing it.
- **The top-level drop zone must be a sibling of the rows**, not an ancestor.
- **`.dropDestination` resolves its payload asynchronously.** Read the pasteboard
  synchronously in `performDragOperation` if the drop should land on mouse-up.
- **Sidebar selection: one anchor, a set of rows.** `SessionStore.selection` is
  the anchor the commands act on; `selectedItems` is every highlighted tree row.
  A pinned session is also in the tree, so the Pinned strip is kept out of the
  set — selecting by id alone highlighted both rows once.
- Clicking the empty space below the rows clears the anchor, range and selected rows.
- **A plain press on a multi-selection must wait for mouse-up.** Clicks act on
  mouse-down (the 357 ms lesson), but narrowing the selection on the press made
  it impossible to drag several rows. `RowInteraction.isInMultiSelection` defers
  that one case.
- **Clicking a sidebar row hands the keyboard to the tree**, not to the row:
  `RowInteraction.keyboard` makes `TreeKeyView` — one view behind the list —
  the first responder, and it takes ⌫, the arrows, Return and Esc. A row is
  the wrong owner: the rows sit in a `LazyVStack`, and folding a group or a
  long scroll takes the row out of the window, the keyboard with it. The
  steps themselves are `SessionStore.step`, and the list is read when the key
  arrives, not from the last render. Rows without `keyboard` — the root drop
  zone — never take focus. A key event made in a test needs its characters
  as well as its key code: SwiftUI's `onKeyPress` (↓ in the search field)
  goes by the character.
