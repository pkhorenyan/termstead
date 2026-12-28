# Design system

## Deliberate departures from the mockup

Use the original mockup for visual comparison. These differences are intentional.

- **The sidebar is denser**, and follows a second reference Pavel supplied: no
  tree guides, no per-row session counts or "+" buttons — a group's context
  menu offers "New Connection…" and "New Subgroup…" instead — bare glyphs
  rather than tiles behind the icons, and session names tinted with their
  group's color. Rows are 35pt for a session and 24pt for a group, and the tree
  indents by 8pt per level from a 14pt base.
- **The sidebar is resizable**, 230–434pt including its 34pt tab rail
  (double-click the divider to reset), and its width is remembered. The rail
  switches between Sessions, files and Snippets. The session list
  stays mounted, hidden, while SFTP shows, so it comes back scrolled where it
  was (`SidebarView.panel`; hidden it takes no clicks, and the tree's
  keyboard is let go). It can be hidden
  (⌃⌘S, or the button after the window's name — an accessory of its own,
  since a press on the name's view moves the window), and stays hidden
  across launches (`AppState.isSidebarHidden`).
- **The sidebar can sit on the right** (`ThemeStore.sidebarSide`, Settings ▸
  General ▸ Window). The rail keeps to the window's edge, and the divider and
  the resize strip keep to the edge facing the terminal.
- **The session form** is a single 1170pt column in the mockup, which cannot fit
  on an 800pt window. The same fields run in two columns here — connection on
  the left, authentication and the jump chain on the right. The form is a fixed
  820×648 and only the right column scrolls, so adding jump hosts never pushes
  the footer buttons out of reach.
- **There is no toolbar.** The mockup drew a 50pt bar carrying a quick-connect
  field, "New session" and "Theme". Sessions are opened from the tree and
  created from the sidebar footer, ⌘N or a group's context menu; "Theme" became
  a gear at the trailing end of the titlebar, opening Settings. Connecting by
  address lives on the first-launch screen, which is built around it, and
  behind ⌘K / ⌘T.
- **Both ends of the titlebar are accessory views**, so it keeps its standard
  height: the app name leading, the gear trailing (see [Windows](windows.md)).

## Themes

`Theme` carries the full set of semantic tokens. Graphite is written out value
for value from the reference and is what fidelity is measured against; the
others are expanded by `Theme.derived(...)` from the nine tokens the Settings
screen publishes, using ratios calibrated so that feeding it Graphite's nine
seeds reproduces Graphite exactly.

## Group colors

`GroupColor.palette` carries two values per swatch. The pastels are tuned for
the dark themes; as text on a light sidebar they fall to roughly 3:1, and
darkening them enough to read (a 0.73 mix towards the text color) drains so much
chroma that the eight stop being distinguishable. The light themes therefore get
their own dark-on-light variants, the same way each theme defines its own ANSI
colors. Every variant clears 4.5:1 against both light themes' sidebar and
selected-row backgrounds — re-check that if you change one. Custom colors derive
theirs the same way (see the color-id pitfall).

## Typefaces

JetBrains Mono and IBM Plex Sans are bundled under the SIL Open Font License 1.1.
The license texts travel with them in `Resources/Licenses/` and are copied into
the app bundle. The static TTFs register Medium and SemiBold as separate
families, so `SBFont` addresses every weight by its own PostScript name.

The same folder carries Termstead's own license (GPL-3.0-or-later, a copy of
`LICENSE`), the MIT notices of SwiftTerm and Sparkle, and the Apache-2.0 texts
of FreeRDP and OpenSSL, which the RDP engine links statically: GPLv3 wants its
text with every copy of the app, MIT its notice and Apache its license. Refresh
`MIT-Sparkle.txt` when Sparkle is updated, and the two `Apache-2.0-*.txt` from
the pinned archives when `build-rdp-deps.sh` moves to another version.

**Symbols Nerd Font Mono** (`SymbolsNerdFontMono-Regular.ttf`, PostScript
`SymbolsNFM`, 2.5 MB) is bundled too, unchanged from Nerd Fonts v3.4.0's
`NerdFontsSymbolsOnly.zip` (sha256 `8e617904…a564c47`): the cascade list
behind the terminal font, for prompt icons, which most Macs have no font
for. Nerd Fonts is MIT; its icons come from thirteen projects under MIT,
CC BY 4.0, Apache 2.0, OFL and the like, all listed, with the OFL text, in
`MIT-NerdFontsSymbols.txt`. Replace both together, from the same release.

## Known pitfalls

- **`NSApp.appearance` must follow the theme**, not just the window's: sheets and
  popovers are their own `NSWindow`s and otherwise take AppKit's text, selection
  and placeholder colours from macOS. Consequently `ThemeStore` reads the system
  appearance from `AppleInterfaceStyle`, not from `NSApp.effectiveAppearance`.
- **Scroll bars follow the input device, not the design.** With a mouse
  attached macOS gives every scroll view the legacy 15pt scroller, and the
  overlay one swells on hover. Put `ThinScroller` inside a SwiftUI
  `ScrollView`: it installs `SlimScroller` (a fixed 5pt knob, no track) and
  re-applies it when the system preference changes. The sidebar and the Files list pass
  `alwaysVisible: true` (the legacy style with `autohidesScrollers`): Pavel
  wants the bar in sight whenever the list overflows.
  The two styles differ in where the knob goes: the overlay style draws it
  over the content, the legacy (always-visible) one narrows the visible area
  by `SlimScroller.lane` while the bar shows. To keep a form's margins even,
  give the content a fixed width held to the leading edge — a ScrollView
  centres narrower content — make the scroll view one lane wider, and take
  the lane out of the trailing margin. In `SessionSheet` the right column
  keeps a visible legacy scroller on overflow. The outer frame stays aligned
  to the leading edge and the document reserves the lane only when it fits.
- **The app icon must fill its whole canvas.** macOS 26 rounds an app icon
  itself; one drawn on Apple's older grid (a body inset in transparent margins)
  lands on a light plate in the Dock. `AppIcon.appiconset` is full bleed, square.
  The README's `docs/images/icon.png` is not: nothing rounds it on GitHub, so
  it is the artwork clipped to a rounded square, 256 px with a 57 px radius
  and transparent corners, as macOS shows the icon.
- **Let macOS render the Dock icon, including development launches.** Setting
  `NSApp.applicationIconImage` to the full-bleed `AppIcon.icns` bypasses the
  system's normal icon treatment: the Dock shows a square tile with hard
  corners. Do not use that property to work around a stale development icon.
- **A color id is a palette id, `"none"` or `#RRGGBB`.** Groups and sessions
  store one in `colorID`; `GroupColor.swatch(for:)` resolves all three, so
  code that resolves ids handles custom colors without knowing. A colored
  group decides for every session in it; a session's own id shows only where
  no group colors it (`GroupColor.sessionColorID`, used by the flattening and
  `sessionIndex`) — Pavel's rule, and the session form hides its swatches
  there. Custom colors derive their per-theme
  variants in `GroupColor.readable` and are cached. They are picked in
  `ColorPickerWindow`, a Photoshop-style dialog, not the system color panel
  (a screen corner, crayons, web-safe lists). It opens over a form that is
  already app-modal, so it runs a **nested** modal session started from the
  modal-panel run-loop mode — `AppModal.begin` waits for the default mode,
  which never comes while the form's session runs — and its window title is
  the system's own (a SwiftUI title row sits under the titlebar or, at 28pt,
  does not paint).
