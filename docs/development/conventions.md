# Development conventions

- **Swift 6 strict concurrency** (`SWIFT_STRICT_CONCURRENCY: complete`) and
  `SWIFT_UPCOMING_FEATURE_EXISTENTIAL_ANY`. Protocol types need `any`.
- Observation (`@Observable`, `@MainActor`), not `ObservableObject`.
- **Comments say why, not what.** Most comments in this codebase exist because
  something non-obvious was tried and failed; keep that reason in the comment
  rather than describing the line below it.
- Colours are `RGB` tokens from `Theme`, never literals and never system colours.
  Group colours carry a separate light-theme variant (`GroupColor`) chosen to
  clear WCAG 4.5:1.
- Fonts come from `SBFont`, which addresses every weight by PostScript name —
  `.weight(.medium)` on the base family silently synthesises a weight instead of
  using the real face.
- Layout constants live in `SidebarMetrics` and `Metrics`, not inline.
- Write English in code, comments and documentation.
- Measure before claiming a speed-up, and say what was measured.

## Known pitfalls

- **Blocking work goes to GCD, not to a task** (`BlockingWork`).
  `Task.detached` runs on Swift's shared pool — a thread per core, none
  added for a thread that blocks — and `sftp` transfers held theirs for as
  long as they ran: with a few at once a local terminal's Files tab sat
  loading past 15 s (seen in the full test suite). Processes to wait for,
  copies, sockets, `ssh -G` and certificate checks all go through it.
