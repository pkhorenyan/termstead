# Saved sessions, import and recovery

For external formats see `Sources/Model/ExternalSessionImport.swift` and
`Tests/ExternalSessionImportTests.swift`. OpenSSH aliases use the separate
`Sources/SSH/SSHConfigImport.swift` path. Review the destination group and
identity remapping when changing the shared import form.

## Session transfer files

- `SessionArchive` is a versioned interchange format separate from the internal
  `SessionSnapshot` version. New exports use `.trstdsessions` and older
  `.tstdsessions`, `.termstead` and JSON files remain readable. The archive uses the format identifier
  `com.pavelkhorenyan.termstead.sessions`, version 1, folders, pins and records
  with a string `type` and an open JSON `settings` object. Give a new protocol its own
  record type and session options. Do not bump the envelope
  version just to add a protocol. Older apps skip unknown record types before
  decoding their settings, prune their tree rows, and report the skipped count.
- Encrypted files wrap the entire document using AES-256-GCM (CryptoKit),
  a fresh 32-byte salt, PBKDF2-HMAC-SHA256 with 600,000 rounds (CommonCrypto),
  a random nonce and the format identifier as authenticated data. The envelope
  records the cipher and KDF; unsupported settings fail before deriving a key.
  Plain files cannot carry credentials. Neither export copies private-key files.
- Credential records name a session UUID, an optional hop UUID and a role,
  never an arbitrary Keychain account. `SessionTransfer` derives the account
  from the imported session. Generic session-password roles work for future
  desktop protocols too. Keep the existing Keychain service identifier.
- Folder export includes saved jump-host dependencies from other folders.
  First imports retain available session identities; additional copies get
  fresh ones. Hop and group identities are remapped. Keeping both sessions
  remaps the whole copied chain; skipping a same-name but unrelated jump host also
  skips its dependents. Missing references never bind to a coincidental local
  name or UUID. Existing Keychain values are never replaced; failed writes
  roll back newly inserted values before the session tree can change.
- In "Skip existing" mode, a saved UUID identifies a previously imported hop
  even after a local rename. Earlier development builds regenerated all UUIDs;
  their same-name SSH hops can be reused only when host, user, port and auth
  match (including the key path for key auth). Compare the settings a saved
  hop actually contributes to `SSHLaunch`, not its display metadata. A same-name
  hop with different endpoint settings still causes dependent sessions to skip.
- `SessionTransferSheet` uses the shared movable form window. Native file
  panels are sheets on that form. PBKDF2, file I/O and Keychain access run on
  `BlockingWork`; the form cannot close during a transfer. The tree is checked
  again after the Keychain operation in case another task changed it.
- Import can target an existing group, either nesting the archive's folders
  beneath it or adding the sessions directly. The target and its ancestors
  expand; a missing destination fails before any Keychain write. Group context
  menus preselect that destination, while the File menu follows the selection.
- Test all transfer operations with isolated trees, temporary export files
  and a private test Keychain service. Development routes `exportSessions`
  and `importSessions` open their forms over sample data.

## Local persistence and references

- **Names and permanent identities.** `Session.id` remains the display name
  and the historical tree/Keychain key. `persistentID` is a separate UUID;
  `JumpHost.sessionIdentity` links to it, while `host` keeps a readable label.
  `SessionReferences` assigns missing identities and binds legacy name-based
  links when a tree is loaded or edited. Changing a hop's host explicitly
  clears its link. A missing linked UUID is an error, never a literal host
  or another session that happens to reuse the old name.
- **Renaming and reconnecting.** The form and sidebar still move the named
  Keychain item. `ConnectionStore.renameSession` also updates password
  accounts in cached SSH, desktop/Telnet tunnel and forwarding plans.
- **Session files are version 2.** Before replacing an older file,
  `SessionPersistence` keeps its original bytes in a `before-v2-…` copy.
  `FileRecovery` gives each recovery file a unique name. An unreadable
  snippets file must be backed up before new edits can replace it; failure
  to create that copy continues to block replacement on subsequent saves.
- **Save failures remain visible.** SessionStorage and SnippetStore keep
  pending changes in memory. MainView shows the error; the status bar keeps
  a Retry button even if the alert is dismissed. A successful retry clears
  the unsaved state.

## Known pitfalls

- **An imported session's host is its `~/.ssh/config` alias**, not the address.
  The generated config reaches the user's block through `Include`, so the
  alias must stay the `Host` name; `user`/`port` are copied from `ssh -G`
  because Termstead's own block comes first and would override them. An empty
  key path means "let ssh choose".
