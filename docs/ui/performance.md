# Performance notes

## Kubernetes

On macOS arm64, a standalone Swift 6 optimized benchmark sorted 2,000
synthetic pods by CPU in 68.5 ms before computing each sort key once and
1.7 ms afterwards (median of 12 runs). Filtering 18,000 log lines took
about 33 ms. The table and log views now do that work off the main thread.
These measurements cover data processing and exclude rendering and API latency.

The sidebar is not CPU-bound: ~10 µs of app CPU per pointer move and ~0.2–0.5 ms
per group expand on the sample tree, Release build. When it feels slow, look for
something waiting rather than something computing — the 357 ms [double-click delay](sidebar.md) cost
nothing and dominated everything. Keep a measuring workload state-neutral: a
script that drags hosts around leaves the tree different on every run, so the
traces are not comparable.

**Panes cost little by themselves.** Measured 2026-10-13 on the Release
build against the Docker lab, four tabs, app CPU over 10 s
(`ps cputime`): idle 0.4–1.4% with one pane, 1.7–2.5% with four; a log of
50 lines/s in every tab 36–43% with one pane, 35–47% with four; output
without pause ~150–160% either way. The cost is SwiftTerm's: parsing
every tab's output, visible or not, and redrawing the whole visible
screen on each scroll, up to 60 times a second, building a `CTLine` per
row. Two things tried: redrawing unfocused panes at 20 fps (a
`displayInterval` patch to SwiftTerm) changed nothing measurable and was
dropped; turning off the font's ligatures (`liga`/`calt`) cut
`CTLineCreateWithAttributedString` samples by 77% and the main thread's
busy share from 87% to 78%. That became Settings ▸ Appearance ▸
Ligatures, off by default (`ThemeStore.withoutLigatures`; SwiftTerm's
bold and italic fonts needed a patch to keep the setting). SwiftTerm 1.12's Metal renderer is the larger lever (see [Build](../development/build.md)).

`SessionStore.flattened` is walked once per render and read for both the rows
and the pinned strip; the lighter `sessionIndex` (no rows, and no read of
`collapsedGroupIDs`) serves the tab strip and status bar, so expanding a group
does not invalidate them.

## Known pitfalls

- **The sidebar is not CPU-bound.** When something feels slow and the profiler
  shows nothing, look for a gesture or a timer, not a hot loop. Measure with
  `proc_pid_rusage`; `xctrace` totals disagreed with it by ~40× here.
