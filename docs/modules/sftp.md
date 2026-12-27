# SFTP and shared file browsing

The file UI in `Sources/Views/Files/` also serves local files and [S3](s3.md).
Check the active browser and its owning connection when diagnosing stale
folders, cross-tab actions or search. `Sources/SFTP/FileSource.swift` defines
the shared operations. `FileBrowser.swift` owns navigation and selection.
`RemoteClipboard.swift` records the source at copy or cut time. Revalidate it
at paste before choosing a direct copy or transfer. For interrupted uploads
inspect `SFTPStageJournal.swift` and the staging logic in `FileSource.swift`.
Changes to these paths need `FileBrowserOrderingTests` and the
`RemoteClipboardTests` fixtures in `make test-all`.

- **SFTP operations have an order.** Each folder load owns a request token;
  only the latest may update the files, path, error, retry or loading state.
  This includes initial-folder and follow-terminal queries. Saves from an
  external editor form a queue per remote path, each uploading an immutable
  local snapshot. Closing the browser invalidates loads and cancels queued
  saves.

## Known pitfalls

- **The Files tab rides the terminal's connection.** The terminal's ssh is
  started with `ControlMaster=auto` on the command line — not in the config,
  which `sftp` reads too, and `-o` is not passed on to `ProxyJump` hops — and
  `sftp` joins with `ControlMaster=no`, `BatchMode=yes`, `RemoteCommand=none`,
  `RequestTTY=no`. A config with a `RemoteCommand` otherwise makes ssh refuse
  the sftp subsystem. The control socket's temporary name adds 17 characters,
  which must still fit the 104-byte socket path limit.
- **`sftp` quoting**: inside double quotes it takes `*`, `?` and `[`
  literally — escaping them left a real backslash in the name. Only `\` and
  `"` are escaped (`SFTPClient.quote`). Standalone SFTP walks the directory
  and removes children before rmdir. Only shell-backed sessions can use
  a single remote removal command. Preserve that boundary for restricted accounts.
- **sftp's output depends on the locale.** Without a UTF-8 `LC_CTYPE` it
  prints every non-ASCII byte in a name as `\ooo` — and an app launched from
  Finder has no `LANG`. `SFTPClient` sets `LC_CTYPE=UTF-8`. Also, a failed
  `ls` inside a batch does not fail the batch: `list` reads stderr for it.
- **"Follow the terminal" asks the server, not the screen.** Every channel
  over the connection master is a child of one `sshd` session process, so
  `SFTPClient.terminalDirectory` climbs from its own shell to that process and
  reads `/proc/<pid>/cwd` of the child with a terminal. Prompts vary and a
  shell reports nothing by itself (OSC 7) unless set up to. Linux only.
