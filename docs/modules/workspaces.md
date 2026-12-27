# Workspaces

`Sources/Views/MainView.swift` captures and applies appearance.
`Sources/SSH/ConnectionStore.swift` owns the current tabs, parked live
workspaces and saved snapshots. Check which state a change should affect.

## Switching and deletion

`switchWorkspace` parks the outgoing connections, layout, front tabs,
focus and appearance. It stops load watches and resets broadcast. Returning
to a parked workspace reuses its connections. A saved workspace without
live tabs reopens from its snapshot. Use `connections` for current tabs
and `allTabs` when an operation must include background transfers.

Deleting the current workspace keeps its tabs open and folds in parked
Default tabs. Deleting a parked workspace closes its connections and
cleans up forwarding.

## Persistence

Save and Update write named snapshots under the tab memory key plus
`.workspaces`. Real and sample trees have separate keys. In
`Sources/SSH/TabMemory.swift`, an empty named workspace still has an
identity. Tunnel-only tabs are excluded. Preserve duplicate session tabs
and remap front indexes after filtering missing sessions. Focus can belong
to an empty pane.

`loadWorkspaces` binds legacy names to persistent session UUIDs before
edits. Missing names get a fresh UUID so reusing a deleted name cannot
silently redirect a connection. Never fall back to a name once bound.

## Checks

Run `make test`. See `Tests/TabMemoryTests.swift` for parked reconnects,
broadcast reset, migration and restoration, and `Tests/PaneTests.swift`
for layout changes.

## Known pitfalls

- **No sudden or automatic termination.** With `NSSupportsSuddenTermination`
  in Info.plist, Quit ran `applicationShouldTerminate` and then ended the
  process: `applicationWillTerminate` never came, so "Reopen tabs at launch"
  saved nothing. Automatic termination would end a windowless Termstead in
  the background, live ssh sessions and all. Both keys are gone, and
  `TabMemoryTests` checks they stay gone. The unit tests never quit the app,
  so only a real quit showed it (a marker file written from
  `applicationWillTerminate`).
