# Changelog

All notable changes to Termstead are recorded here.

The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and
the project follows [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [0.22.0] - 2027-01-02

### Changed

- Show session validation errors in the form and simplify the Kubernetes YAML editor notice.

- Clear the sidebar selection when clicking below the session rows.
- Hide the square at the intersection of two slim scrollbars.

- Show the bucket requirement for anonymous S3 sessions in the field and on save.

- Manage Kubernetes port forwards alongside SSH tunnels in the status bar.

- Use native macOS menus for kubectl, session groups, serial devices and serial line settings.

- Highlight hovered kubectl sources and keep the picker readable when the session form first opens.

- Match the kubectl menu to its field width and place the actions beside it in Kubernetes settings.

### Added

- Explain unavailable Kubernetes node metrics and add clear buttons to resource and YAML searches.

- Preview the kubectl path before confirming a source in session setup and Kubernetes settings.

- Kubernetes sessions require a local kubectl installation. Choose it on
  first use. The source picker groups symlinks to the same
  executable and shows the selected path. Manage it in Settings → Kubernetes.

- Open a simulated container shell in the Kubernetes sample session.
- Browse Kubernetes Secrets and decode individual Base64 values in the details panel.

- Add Kubernetes node diagnostics, Cordon, Uncordon, Drain and Deployment revision comparison and rollback.

- Open Kubernetes YAML directly in one editor with version-checked updates and masked read-only previews for events.

- Show node utilization, roles and taints, Deployment revisions and controller scheduling details in Kubernetes.

- Select terminal columns with Option-drag or Shift-Option-drag in apps that capture the mouse.

- Show Kubernetes node properties, conditions, expandable metadata and capacity alongside allocatable resources.

- Link Kubernetes autoscalers to workloads, claims to volumes and role bindings to roles.

- Add Kubernetes sidebar icons and pod actions for previous logs, navigation and confirmed deletion with a UID precondition.

- Group Kubernetes resources in the sidebar and add 16 resource types across networking, storage, configuration and access control.

- Show failed container exits in Kubernetes pod details and open the affected container's logs directly.

- Highlight Overview warnings on hover and open event details when no pod is linked.

- Give all K8S resource tables row selection, action menus and resource-specific columns.
- Label pod owner and node links and show a single Pods action in workload details.
- Add workload actions for StatefulSets, DaemonSets, standalone ReplicaSets, Jobs and CronJobs, and pause or resume Deployment rollouts.
- Inspect StatefulSet pods and DaemonSet coverage by node.
- Dismiss Kubernetes resource details by clicking empty space in the list.
- Show controller-specific columns, row actions and status indicators in Kubernetes workload tables.
- Follow Ingress routes to Services and inspect their EndpointSlices, pod logs and ports.
- Show a pointing hand over Kubernetes resource rows, sidebar entries and workload cards.
- Restart and scale Kubernetes Deployments with confirmation and rollout progress.
- Show K8S icon highlights on hover without persistent outlines.
- Highlight bordered action icons and the Kubernetes pod menu on hover.
- Open active Kubernetes port forwards in the browser and use bordered action buttons.
- Follow Deployments to their ReplicaSets and pods, and inspect rollout progress.
- Copy forwarded addresses and see port forwarding errors in K8S. Shell tabs show the container name.
- Open the YAML viewer in a separate resizable window and use a wider hit area for the K8S horizontal scrollbar.
- Highlight YAML syntax, color namespace links and use a native menu for pod actions.
- Reorder K8S log tabs by dragging and identify namespace filters by their underlined names.
- Filter K8S resources by clicking their namespace and scroll to pods opened from Overview.

- Filter unhealthy pods from the K8S Overview, follow workload owners and inspect node usage.
- Search and copy YAML from K8S resource details or the context menu.
- Show the arrow cursor over the pod log scrollbar.
- View Kubernetes logs in separate read-only terminal tabs for each pod and container.
- Open Kubernetes pod logs in a resizable bottom panel and show pod status next to the name.
- Sort K8S resource tables by column and right-click a pod for actions.
- Resize K8S resource columns by dragging the dividers in the table header.
- Use IBM Plex Sans for K8S tables, resource details and Overview values.
- Follow pod logs, pause the stream and filter lines by text.
- Enable automatic refresh every 30 seconds in the K8S toolbar.

### Fixed

- Retry transient Kubernetes connection failures once before showing an empty Overview.

- Submit the group form with Return and release Kubernetes search focus when selecting a resource.

- Check the target UID before opening or reconnecting a Kubernetes shell or starting a port forward.
- Reload rotated Secrets, support RBAC names with colons and limit kubeconfig file reads to 8 MiB.

- Use the validated kubeconfig for Save & connect and report Keychain access errors separately from missing configurations.

- Stop Kubernetes Overview requests early when the API server is unreachable and show the connection error.

- Keep the last selected Kubernetes pod highlighted when dismissing details with Escape.
- Explain missing container logs when a pod is unscheduled, a container is waiting or a node cannot supply logs.

- Retry an unavailable Kubernetes Overview and show an error when the cluster does not respond.
- Explain missing logs for waiting containers and missing previous runs.
- Build Kubernetes resource menus on demand and skip unchanged table rows.

- Preserve Kubernetes table and inspector scroll positions when returning from a container shell.

- Scroll Kubernetes log tabs with the mouse wheel and reveal the active tab automatically.
- Move Kubernetes table sorting, search and log filtering off the main thread.

- Stop reconnecting Kubernetes log streams after a pod or container finishes.

- Show a waiting status for quiet Kubernetes log streams after checking the pod.

- Retry transient Kubernetes namespace lookups and distinguish network, DNS and certificate failures.

- Keep the active pod highlighted when opening its logs from Kubernetes details.

- Refresh Kubernetes namespaces from the toolbar or namespace menu and show lookup errors.

- Open logs for failed Kubernetes init and ephemeral containers.
- Keep Kubernetes log tabs and filters when switching to a shell and stream only the active tab.
- Limit Kubernetes refresh frequency, retry interrupted watches with backoff and page large lists.
- Stop Kubernetes requests and clean up temporary kubeconfigs when closing sessions or quitting.

- Preserve user keys named managedFields when editing Kubernetes YAML.
- Protect unsaved YAML when closing tabs, reconnecting or quitting.
- Clean up abandoned Kubernetes workspaces at launch.

- Show session validation errors after interaction or a save attempt.
- Watch pod changes by default and follow current container logs on opening.
- Keep the connection status steady during refreshes and offer one log action at a time.
- Show Kubernetes session validation and Keychain errors directly in the form.

- Improve contrast in Kubernetes dialogs and align node resource usage, requests and limits.

- Isolate Kubernetes sessions, protect navigation and workload updates from stale requests, and detect replaced pods and log stream overflow.

- Close the K8S details panel with Escape and use slim vertical scrollbars.
- Scroll long kubeconfigs within the session preview.

### Changed

- Align Kubernetes resource names with group titles and display the annotation count even when zero.

- Group Kubernetes node properties by address, system and scheduling and align expandable metadata counts.

- Show pod and controller actions as individual buttons in the Kubernetes details panel.
- Collapse and expand Kubernetes resource groups from the sidebar.

- Distinguish Kubernetes sidebar headings from resource rows and expand the Overview warning hover highlight.
- Show the selected kubeconfig filename in File mode and allow editable YAML in Paste mode.
- Show cluster navigation in the K8S sidebar and open resource details in a
  sliding panel on the right, keeping the list in place.

### Added

- Show cluster health, node resource usage, workload counts and recent warnings on the K8S Overview.

- Connect to Kubernetes with a kubeconfig file. Browse clusters,
  namespaces and resources, inspect pod logs, open container shells and
  forward ports with kubectl.

## [0.21.0] - 2026-12-29

### Added

- Configure SSH agent forwarding per session.
- View local SSH agent fingerprints from session settings and the Agent
  indicator in the route preview and status bar.
- Forward ⌘Z to terminal programs that request enhanced keyboard input.
  In Codex CLI this undoes the last edit, including a paste.

### Changed

- Use dropdowns for serial baud rate and line format, including custom data
  bits, parity and stop bits.
- Keep session fields aligned when the form gains a scrollbar.

### Fixed

- Close a serial dropdown when its field is clicked again.
- Remove the extra background behind the session group menu.

## [0.20.0] - 2026-12-27

### Added

- Connect to serial consoles with configurable line settings, device selection,
  terminal logging and Send Break. A local simulator provides a sample switch.

### Changed

- Split the contributor guide by feature and added Make commands for builds,
  isolated session trees, integration tests, screenshot staging and release checks.

### Fixed

- Keep the session form aligned when switching protocols.
- Fit the serial device menu and the CPU process preview to their contents.
- Allow a serial port to finish closing before reconnecting.
- Preserve Vault profile edits when selecting the same row again. Keep OIDC
  sign-ins across renames and use the new profile identity when testing a
  changed server address before saving.

## [0.19.0] - 2026-12-26

### Added

- Sign in to Vault via OIDC in the system browser. Profiles share an in-memory
  token across sessions and request a new login after expiry. Settings shows
  the remaining lifetime and warns before removing a profile used by saved sessions.

- Review hosts from ~/.ssh/config alongside session files in the Import dialog.
  The empty sidebar opens this dialog from a single Import button.

- Sign SSH and SFTP keys through Vault using short-lived OpenSSH certificates.
  Read an optional username from KV v2 and configure custom CA certificates
  and Userpass mounts. The test lab includes a certificate-only key and the
  lab-vault-cert session.

- Retrieve SSH, SFTP, RDP and VNC passwords from HashiCorp Vault KV v2 on
  connection and reconnect. Configure a token or Userpass login in Settings
  → Integrations and select Vault under Authentication. Named profiles support
  connection and secret access checks, saved SSH jump hosts and VNC file access.

- Open Termstead at login from Settings → General.

- Duplicate a session folder at any depth, including its subfolders, sessions and internal links.

- Import MobaXterm bookmarks, Xshell sessions and folders, PuTTY registry
  exports and CSV files through File → Import Sessions. Preview folder
  structure, conflicts, skipped entries and key references before importing.

### Changed

- Show Password, Key and Vault in that order for SSH and SFTP sessions.

- Show supported session formats in a compact list with file extensions and CSV requirements.

- Export sessions as `.trstdsessions` files. Older `.termstead` exports remain readable.

### Fixed

- Use the entered SSH or SFTP password immediately on Save & connect and Save & reconnect, even with Keychain saving disabled. Report password storage failures.

- Create a Vault profile without first clicking Load profiles in Settings.

- Queue browser logins across Vault profiles and cancel pending sign-in when the last waiting tab closes.
- Refresh Vault credentials on automatic VNC reconnect and clear stale access checks after SSH username or key changes.

- Extend the S3 version history row to the full available width when the list does not scroll.

## [0.18.0] - 2026-12-22

### Added

- Open public S3 buckets using anonymous, read-only access.

- Copy directly between compatible S3 tabs and buckets with ⌘C and ⌘V.
  Termstead asks before transferring data through your Mac if the server
  rejects a direct copy.
- View S3 file history, copy version IDs and download individual versions.
  Find deleted objects in the view menu and restore an earlier version
  without deleting the versions already in the bucket.
- Automatically retry temporary S3 failures up to twice for reads and
  individual upload parts. Respect server-requested delays up to 30 seconds.
- Open S3-compatible storage in a two-pane file browser. Connect to a
  specific bucket or list buckets, search folders, copy S3 URIs and transfer
  files and folders with the existing queue. Supports custom endpoints,
  temporary credentials and multipart uploads. Double-click an object to
  edit a working copy in a Mac app. Termstead asks before replacing the
  object and checks whether it has changed since you opened it.
- Create buckets from the S3 bucket list and folders inside a bucket.
- View content type, storage class, encryption, version ID and custom
  metadata in S3 file properties without downloading the object.
- Delete nonempty S3 folders after reviewing the object count. Termstead
  checks each object for changes and skips keys added after the scan.
- Connect to private S3 endpoints through one or more SSH jump hosts.
- Copy presigned S3 download links for files and folders, one link per
  object. Review the file count for folders and choose a lifetime of
  15 minutes, 1 hour, 24 hours or 7 days.
- Copy files between SFTP and S3 panels with ⌘C and ⌘V. Transfers start
  on paste. Termstead uses server-side copies when available and asks
  before streaming through the Mac. Use ⌥⌘C to download a copy for Finder.
- Move files and folders within an SFTP or S3 connection with Cut (⌘X)
  and Paste (⌘V) or Copy and ⌥⌘V. Press ⌘⌫ or Delete in the remote
  file list to review and confirm a deletion.
- Copy, move and rename objects and folders on the server. Retry interrupted
  large file transfers in the same tab from the last completed part.

### Changed

- Drag the Properties window by its title bar in local, SFTP and S3 panels.
- S3 uses the same context menu as SFTP. Select items to copy or move
  them on the server from the File menu. Copy the S3 URI from Properties.
- File properties now group details under the file name and path. Copy the
  full path, S3 URI or ETag directly from the properties window.
- Session settings have a simpler header. The S3 form explains Keychain
  storage alongside the secret key and session token.

### Fixed

- Align version download controls when restore is unavailable and hide null version IDs.

- Enable broadcast input only with at least two terminal panes.
- Highlight icon buttons in S3 version history on hover.

- Stop deletion if a selected S3 file's ETag or size has changed.
- Preserve the storage class on S3 copies and renames. Keep supported
  headers and custom metadata when copying between S3 connections.
- Report a missing S3 folder instead of downloading an empty directory.
- Highlight title bar controls on hover while keeping the active pane layout
  and broadcast input indicators visible.
- Highlight copy buttons on hover in file properties.
- Align the bottom edges of the New Bucket and Upload icons in the S3
  toolbar. Keep the copy buttons in one column when scrolling through
  object metadata.
- S3 now shows objects and folders with the same name separately, protects
  nonempty objects ending in a slash from empty-folder deletion and downloads
  gzip-encoded objects byte for byte.

## [0.17.0] - 2026-12-18

### Added

- Hold Shift and drag to select and copy text in terminal apps that capture the mouse, including Codex CLI, Vim and tmux.
- Save named workspaces with their tabs, pane layouts, sidebar settings and SFTP directories. Switch between them from the title bar or File → Workspaces while keeping established connections alive in the background.
- Restore the last active workspace and its current layout when reopening tabs at launch.
- Open the corresponding workspace and tab from an SFTP transfer notification. Highlight unresolved file conflicts in the workspace menu.
- Enable optional hover previews for CPU, RAM, disk and network details in Settings → General → Monitoring.

### Fixed

- Keep each SSH tab's browsed SFTP directory when switching tabs, including with Follow Terminal enabled.
- Restore workspace folders safely and block downloads while the local destination is unavailable.
- Preserve saved workspace sidebar visibility and avoid carrying broadcast input across workspace changes.
- Keep saved workspace sessions linked by their permanent identities when sessions are renamed or deleted.
- Apply Save & Reconnect to matching tabs in background workspaces while preserving their pane positions and focus.

## [0.16.0] - 2026-12-14

### Fixed

- Fit the snippet editor to its contents so the title and both footer buttons stay visible.
- Refresh terminal search results and broadcast pane counts as output changes. Keep repeated matches numbered when searching backwards.
- Ignore immutable package images in disk monitoring and suppress low-space warnings on read-only mounts.
- Prevent Copy to Downloads from copying a local folder into itself or a subfolder. Other files in the batch still copy.
- Preserve setuid, setgid and sticky bits in local file properties.
- Remove unchanged SFTP working copies on quit and keep pending edits available for recovery.
- Draw a complete minute of server metrics to the left edge of the chart when readings cover the whole minute.
- Keep only the root file system in the status bar and highlight the percentage when any monitored mount reaches 90% usage.
- Add space between link speeds and the scroll bar in the expanded network interface list.
- Align labels and values in server load details and write zero-byte readings as 0 B.
- Make the monitoring popover narrower and anchor it to the CPU and RAM button.
- Restore tabs and pane focus in the sample workspace using a snapshot separate from the user's saved sessions.
- Make the terminal find bar narrower and keep its width steady when moving between matches.
- Prevent server load details from clipping uptime and process rows.
- Follow the sidebar position setting during SFTP sessions and point transfer arrows toward their destination.
- Preserve the number, order and pane of open tabs when saving session settings and reconnecting. Ask before ending live connections.
- Download all selected files and folders from the file list's Download to Downloads action.
- Retry Mac editor saves when the same SFTP connection reconnects. If the remote file changed or the tab closed before upload, retrieve the local copy from File → Show Local SFTP Edits in Finder.
- Check the partial upload against the local file before resuming, including when a changed file has the same size and modification date.
- Keep terminal search responsive on long wrapped lines such as single-line JSON by calculating highlights only around the visible rows.

### Removed

- Remove terminal search marks and their reserved scrollbar gutter.

### Added

- Click the network metrics in the status bar to see one minute of traffic history and the primary interface's IPv4 addresses, MAC address and link speed. Expand the list to see all active interfaces.
- Click any disk indicator to see used and available space and free inodes for all monitored mounts.
- Show CPU I/O wait, available RAM and swap usage in the server load popover.
- Fill in snippet arguments such as `{{name}}` in labeled fields and click Send in the same dialog. Long lists scroll independently of the buttons.
- Open file properties from the context menu and edit Unix permissions in octal.
- Display live transfer speed and estimated time remaining for files with a known size.
- Count terminal search matches across scrollback and show the current match number in a single terminal.
- Click CPU or RAM in the status bar to see one minute of server metrics, load averages, uptime and the processes using the most CPU.
- Highlight every visible terminal search match as you type. Keep the current match bright and use a muted tint for the others across broadcast panes and scrollback. Text selection stays independent.

## [0.15.0] - 2026-12-07

### Added

- Enable optional horizontal scrolling in compact and detailed file lists, independently for each local or remote panel.
- Search terminal output across the broadcast group and show how many terminals have a match.
- Receive native macOS notifications for SFTP transfer errors or completed batches while Termstead is in the background. Choose Off, Errors Only (the default), or Completion and Errors in Settings → Files → Notifications, and allow notifications when prompted.
- Click a transfer notification to bring its open connection and file panel forward. Interrupted queued transfers remain available for retry after reconnecting.

### Changed

- Organize Settings into General, Appearance, Terminal, and Files tabs.
- Highlight SFTP toolbar icons and file view options on hover using the current theme.
- Reduce work in large SFTP folders and transfer queues, and update server metrics independently of the rest of the status bar.

### Fixed

- Accumulate fractional line scrolling events so tablet input does not stall or scroll in the wrong direction.
- Keep blinking cursors active in every terminal participating in broadcast input when switching pane focus.
- Keep the terminal scrollbar aligned with the pane during sidebar and window resizing while throttling scrollback reflow.
- Center the sidebar resize target on its visible divider.
- Keep horizontal scrolling independent for each file browser, alongside its view mode, sorting, and column widths.
- Keep compact file rows at least as wide as the panel when horizontal scrolling is enabled.
- Keep horizontal SFTP scrolling working when resized columns begin to overflow the panel.
- Show per-pane broadcast controls only on terminal tabs.
- Keep broadcast input active in the remaining panes when the focused pane leaves the group.
- Show active terminal carets in all panes receiving broadcast input.
- Reveal recursive search results after the file list has scrolled to the selected file, avoiding a flash of the previous directory or scroll position.
- Route Option-F, Command-F, and Option-Command-F to the active local file panel, remote file panel, or terminal. Local file panels now support folder filtering and subfolder search.
- Keep padding around the Settings terminal preview at larger font sizes and align the notification permission button with other settings rows.
- Use native macOS tooltips for SFTP toolbar buttons and file view options.

## [0.14.0] - 2026-12-03

### Added

- Filter remote files and folders by name as you type, or press Return to search the current SFTP folder and its subfolders.
- Open remote file search with Command-F in an SFTP tab or after clicking the SSH file sidebar. Option-Command-F opens the sidebar search from an SSH terminal.
- Resize columns in the detailed SFTP file list without shrinking neighboring columns.

### Changed

- Show server monitoring in compact cells with labeled icons, fixed widths, and dividers.
- Show local file system usage in the SSH status bar, with an expandable count for mounts that do not fit.
- Make the divider between port-forwarding sessions easier to see in dark themes.

### Fixed

- Verify resumed SFTP downloads with a checksum and restart from zero when remote checksums are unavailable.
- Keep the Name column's resize handle reachable when narrowing an SFTP panel.
- Keep CPU, memory, and network metrics updating when disk polling stalls.
- Scroll to a file when revealing it from recursive SFTP search results.
- Keep the title and status bars aligned at the main window's minimum height.
- Keep SFTP metadata columns visible in narrower detailed file lists.
- Focus the terminal search field when opening Find with Command-F.

## [0.13.0] - 2026-11-30

### Added

- Resume interrupted SFTP transfers of individual files on retry after reconnecting.

- Show sortable Permissions, Owner and Group columns in the detailed file list.

### Fixed

- Make trackpad scrolling through terminal history proportional to the gesture.

## [0.12.0] - 2026-11-27

### Added

- Choose what Enter sends per Telnet session: CRLF (default), LF, or CR.
- Sort local and remote file lists by name, size, or modification date in
  either direction. Switch between a compact list and a detailed list with
  sortable column headers.

### Changed

- Resize the sidebar across the available window width in terminal and SFTP
  sessions. The sidebar keeps the same width when switching tabs.

### Fixed

- Preserve server changes when saving a file opened for editing through SFTP.
- Keep the current folder when a new folder finishes creating after navigation.
- Keep both columns usable when expanding the sidebar in split layouts.
- Fix stale rows after pasting multiline text in nano, including when
  editing a drop-in with `systemctl edit`.

## [0.11.0] - 2026-11-25

### Added

- Scroll full-screen terminal apps with the mouse wheel or trackpad. Apps
  with mouse support receive wheel events. Other full-screen apps receive
  arrow keys, controlled by a new Terminal setting enabled by default.
  Scrolling stays in the pane under the pointer when Broadcast Input is on.

### Fixed

- Typing with Broadcast Input returns receiving panes from scrollback to the
  current input line. Panes excluded from broadcast keep their reading position.

## [0.10.0] - 2026-11-23

### Added

- Standalone SFTP sessions show the Mac's files on the left and the server's
  files in the connected tab. Transfer files directly between the open
  folders. Connect with a key or password, including through SSH jump hosts.
- Queue SFTP transfers with per-file progress, cancellation and retry. Files
  become visible under their final names after a successful transfer. Choose
  how to handle a name conflict for one file or the rest of the group.

### Fixed

- New terminal output keeps the current scrollback in view. Automatic
  scrolling resumes when the viewport returns to the bottom.
- Clicking blank space in a file list clears the selection. Dragging a local
  selection into SFTP carries every selected file and folder as a Mac drag item.
- File operations such as deleting and renaming use a file operations heading.
- The file browser deletes the entire selection after confirming the number
  of items.
- Drop remote files and folders onto the local browser or a local folder
  to download them through the SFTP queue using native macOS drop handling.
- Finder metadata alone no longer triggers the hidden-files message in the
  local browser. Folders with hidden files offer a button to reveal them.
- The SFTP focus and drop outline clears selected row corners, aligns with
  the path field, and uses a deeper blue in Sepia for better contrast.
- SFTP rename preserves existing files. Saves from external editors publish
  atomically, and changing a VNC session's SSH host ends its editor watches.
- Folder transfers report skipped links or special files, and retry asks
  again when the destination changed after a replacement was approved.
- SFTP cleans up abandoned upload folders when the same SSH connection is
  opened again, including after a tab closes or the app restarts.
- SFTP keeps the transfer queue visible while disconnected so failed
  transfers can be queued for retry before reconnecting.
- Drag files onto folders to move them within a file panel. Between the Mac
  and server, drop onto a folder or into blank space in the destination panel
  to copy. Drops onto files leave the selection in place.

## [0.9.1] - 2026-11-20

### Fixed

- Multiline clipboard paste preserves line breaks, blank lines, indentation,
  and Unicode text in terminal editors such as nano and Vim.
- Broadcast Input uses each pane's own bracketed paste mode, so pasting
  between different terminal programs sends the right input to each one.
- Pasting into an exited terminal no longer restarts its shell or connection.
- Double-clicking an emoji or other symbol selects the whole character.
  Copy with an empty selection leaves the clipboard intact.

## [0.9.0] - 2026-11-18

### Added

- VNC sessions in tabs and split panes. Connect directly or through SSH jump
  hosts, using a VNC password or Apple Remote Desktop credentials. Save
  passwords in Keychain and include VNC sessions in imports and exports.
- Fit, zoom and full screen controls for VNC, with explicit resolution changes
  on supported servers. VNC also supports view-only mode, macOS, Windows and
  Linux keyboard profiles, and remote shortcuts from the Session menu.
- VNC text clipboard sharing with separate controls for each direction,
  including Unicode text with macOS Screen Sharing.
- Optional SSH file access inside a VNC session. Upload and download through
  the SFTP sidebar without opening a terminal tab or creating a saved SSH
  session. Existing links to saved SSH sessions still work.
- Require TLS for VNC servers that offer X.509 VeNCrypt, with certificate and
  hostname checks and saved certificate fingerprints.
- VNC sample sessions and a server for the Docker test lab.

### Changed

- Press Command-B to toggle the sidebar.
- Terminal logging controls appear only in terminal sessions.
- The SFTP sidebar supports copying and pasting files between Finder and
  the server. Uploads skip files whose names already exist at the destination.

### Fixed

- VNC draws the cursor locally so pointer movement does not wait for the
  next remote screen update. Sending input no longer waits for a full frame.
- VNC detects silent drops on direct connections and limits automatic
  reconnect attempts. A stalled TLS handshake or write now times out.
- VNC refuses unsupported Ultra and UltraZip encodings before decoding.
- macOS Screen Sharing password errors reopen the login prompt.

## [0.8.2] - 2026-11-10

### Added

- Import and export Termstead sessions from the File menu or sidebar. Export
  all sessions or a folder, including its jump-host dependencies, colors,
  tunnels and pinned sessions. Preview imports and either rename conflicting
  sessions or skip them, keeping existing sessions and passwords. Import into
  an existing group, keeping folders from the file or adding sessions directly.
- Optional encrypted session exports include saved passwords and key
  passphrases. The complete file is protected by a file password; imported
  credentials go into the destination Mac's Keychain. Private-key files are
  not copied.

### Changed

- Return confirms the question before closing a live tab, or several.
- Dragging a text selection above or below the terminal scrolls through
  the output, faster the farther the pointer goes past the edge.

### Fixed

- Repeated imports in "Skip existing sessions" mode can add new sessions
  through a previously imported jump host, including one renamed locally.
  First imports preserve session identities; same-name SSH hops from older
  imports are reused only when their connection and authentication settings match.
- Renaming a saved jump host keeps the sessions that refer to it working,
  including reconnecting existing tabs and restarting tunnels with a saved
  password. Reusing a deleted session's name does not redirect its references.
- A slow SFTP response no longer returns the Files panel to an older folder
  or replaces a newer request's error and loading state.
- Saves from an external editor upload in order, using a separate copy for
  each upload, so an earlier save cannot overwrite a later one on the server.
- An unreadable snippets file is kept in a recovery copy before new snippets
  can replace it. A failed recovery copy leaves the original protected.
- Failures to save sessions or snippets are shown in the window. Unsaved
  edits stay in memory, with a Retry button in the status bar until saved.
- Selected terminal text stays readable in Daylight and Sepia: a light
  accent tint under dark text, including colored output. The terminal's
  backing layer follows theme changes instead of keeping its old color.
- A terminal selection stops before the scroll bar instead of coloring
  its track.

## [0.8.1] - 2026-11-01

### Added

- Telnet through jump hosts: a Telnet session takes a jump chain like any
  other, for gear that only a bastion can reach. ssh logs in to the jump hosts
  in the tab first, as usual, and protects the session as far as the last one.

### Changed

- With broadcast input on, every pane that typing reaches is drawn at full
  brightness, not just the focused one. A pane left out stays dimmed.
- Snippets 1–9 are sent with ⌃⌥1–⌃⌥9. ⌃1–⌃9 took keys from programs in the
  terminal, such as ⌃6 in nvim.

### Fixed

- Two kinds of terminal output crashed the app with all its tabs: a program
  asking the terminal to resize itself, and a settings
  query holding bytes that are not text. The first is now ignored and the
  second refused.
- Closing a local terminal left its shell running. Closing any tab now
  hangs up its terminal, so what runs there ends and its descriptor is freed.
- fish 4: typing and output landed at the top of the screen instead of at
  the prompt, as the terminal took its keyboard protocol request for "restore
  the cursor". Other prefixed sequences no longer move the cursor or scroll.
- With a narrow sidebar the tab rail slid past the window's edge while the
  Files tab showed a connected tab.
- Files tab on a server with fish as its login shell: deleting a folder whose
  name ends in a backslash or holds two in a row failed or did nothing.
- Broadcast input with an empty pane in focus: turning it on, or closing the
  focused pane's last tab, left the keyboard nowhere, so typing did nothing.
  The focus now moves to a pane with a terminal.

## [0.8.0] - 2026-10-27

### Added

- A local terminal: the terminal button beside the tab strip's +, Session ▸
  New Local Terminal (⌥⌘T) or the sidebar's menu opens your Mac's own
  shell in a tab, at home, beside the servers. It splits into panes, takes broadcast input, and comes back with
  "Reopen tabs at launch"; after `exit`, Return starts it again.
- A remote desktop can share a folder on this Mac: chosen in the session
  form, it shows up on the server as a drive, to open, save and copy files
  in while connected.
- Prompt icons, such as powerlevel10k's or oh-my-zsh's, show in the
  terminal — on this Mac and on servers alike — with nothing to install:
  glyphs the terminal's font lacks are drawn from Symbols Nerd Font Mono
  (Nerd Fonts 3.4.0), which comes with Termstead, and the text keeps its
  own font.
- The welcome screen opens a local terminal too: a button under the
  address field, and ⌥⌘T among its shortcuts.
- The Files tab browses this Mac for a local terminal, and follows its
  `cd` as it follows a server's shell. Deleting moves to the Trash, a file
  opens where it is, and dropping files copies them. Opening a local
  terminal turns the sidebar to them, as logging in to a server does
  (Settings ▸ Open SFTP after login).
- A tab whose connection drops after login — sleep, a change of Wi-Fi, a
  VPN going down — connects again by itself: after 2, 5, 10, 30 and then
  every 60 s, waiting meanwhile for a network, and Return connects at
  once. `exit` is left alone. Settings ▸ Terminal ▸ Reconnect when the
  connection drops, on by default.
- Telnet sessions, for switches, routers and other gear that speaks
  nothing newer: a session type of its own beside SSH and RDP, in a tab
  like any terminal — logs, snippets, broadcast input and Return to
  reconnect included. The server asks for its login on screen; the form
  says plainly that Telnet is not encrypted. macOS has had no `telnet`
  since High Sierra, so Termstead brings its own client.
- Snippets: saved commands, sent to the tab in front with a double-click —
  and to every pane while broadcast input is on — from a Snippets tab on
  the sidebar's rail, or Session ▸ Snippets, where the first nine have
  ⌃1 to ⌃9. A snippet types its lines as if typed, with Return after the
  last one unless it is left on the prompt to finish by hand.
- Session logs: a tab's output written to a file as plain text, with the
  time on each line — no colors or control codes, and nothing a
  full-screen program such as vim draws. "Log to file" in a session's form
  logs each of its tabs; Start Logging in any tab's menu or the Session
  menu logs that tab, a local terminal included. The status bar shows
  while a tab logs; the folder is set in Settings ▸ Terminal ▸ Logs
  (`~/Documents/Termstead Logs` at first).

### Changed

- ssh gives up on a connection gone quiet after a minute
  (`ServerAliveCountMax=2`) rather than ninety seconds, so a tab notices a
  dead network sooner.
- The RDP engine no longer runs in a sandbox, as RDP clients on the Mac
  mostly do not: a shared folder is opened by FreeRDP itself. It still runs
  in a process of its own, so a crash in it ends only the remote desktops.

### Fixed

- File transfers no longer hold up the rest of the app: sftp and other
  work that waits on a process, a socket or the disk runs on threads of
  its own instead of Swift's shared ones, which a few long transfers could
  use up.
- The terminal font list offers Nerd Fonts' plain variants (FiraCode Nerd
  Font and the like): their icons are double width, so macOS does not call
  them monospaced, and the list left them out though their letters are.
- Text no longer runs under the terminal's scroll bar after the font
  changes — a tab opening, or ⌘+ and ⌘−: the terminal counted its columns
  over its whole width, scroll bar included, until the window was resized.

## [0.7.0] - 2026-10-22

### Added

- Remote desktops (RDP) in tabs. A session is SSH or RDP, chosen at the top
  of the session form; an RDP session opens as a tab like any other, in any
  pane, through its jump hosts if it has them — ssh carries the desktop from
  the last hop, with host keys and passwords asked in the tab's terminal as
  usual. The engine is FreeRDP, in a sandboxed process of its own with no
  network access.
- The desktop fits the tab and follows it when the window is resized or the
  pane changes, sharp on Retina screens (Windows at 200%), or keeps a fixed
  size scaled to fit. Zoom, 100–300%, is set per session and changed in the
  tab with ⌘+, ⌘− and ⌘0: Windows redraws sharply at the larger size;
  for Linux servers, which ignore it, turn Sharp off and the picture is
  enlarged instead.
- Keyboard and mouse: keys by position, as Microsoft's client sends them,
  with ⌘ shortcuts kept for Termstead; ⌘C, ⌘X, ⌘V, ⌘A, ⌘Z and ⇧⌘Z in a
  remote desktop are Ctrl and the same key there; Send Ctrl+Alt+Del and Send
  Windows Key in the Session menu and the tab's menu; the wheel and
  trackpad scrolling both ways. The pointer takes the server's shapes —
  a text cursor over a field, resize arrows at a window's edge — at the
  size they have on the desktop.
- The server's certificate is checked against macOS's trust; one macOS does
  not trust is asked about in the tab, with its fingerprint, and remembered
  once trusted. A certificate that changed is asked about as a change.
  A server that offers only the old RDP security, which has no
  certificate to check, is not logged in to.
- A login the session has no password for, or the server refuses, is asked
  for in the tab, with Save to Keychain.
- Text and files copied on either side can be pasted on the other: files
  copied in Finder paste into Explorer, and files copied there paste into
  Finder once you switch to it, with progress in the status bar. The Mac's
  clipboard reaches a remote desktop only while you are typing in it, and
  a password copied from a password manager only when you press ⌘V there.

### Changed

- A new app icon.

### Fixed

- Closing a connected tab, reconnecting a session with Save & Reconnect, or
  stopping a tunnel left its ssh behind as a defunct process until
  Termstead quit. They are now cleaned up as they exit.

## [0.6.0] - 2026-10-20

### Added

- Port forwarding: local (`-L`), remote (`-R`) and SOCKS (`-D`) tunnels,
  set up from a session's context menu (Port Forwarding…) in the sidebar or
  on its tab, through the session's jump hosts. As in MobaXterm it is an
  option of its own: connecting opens a shell and no tunnels, and Start Port
  Forwarding in the context menu runs each tunnel on a connection of its
  own, with no tab. Stop Port Forwarding ends them all. If ssh needs an
  answer (a host key, a password not saved), that connection opens as a tab.
- Each tunnel shows whether it really opened, and can be stopped and
  started on its own while port forwarding runs. Stopping one also ends the
  connections already open through it, such as a browser's. A port already
  taken on the Mac reads "Port 8080 is already in use on this Mac".
- Open in Browser for a running local tunnel, in the Port Forwarding
  window and the status bar's list: its address on this Mac, https when it
  leads to port 443.
- A count of running tunnels in the status bar. Clicking it lists every
  session's tunnels with their state, Stop / Start, and Stop All.
- Import from ~/.ssh/config brings a host's LocalForward, RemoteForward and
  DynamicForward into the session, and so does the Port Forwarding window
  for sessions imported earlier.
- Duplicate, in a session's context menu: a copy right after it, named
  "… copy", with its name open for editing as in Finder. It connects as the
  original does — saved passwords come along — while its jump hosts and
  tunnels are its own, so deleting one session leaves the other's intact.
- A ⇄ beside the name of a session with port forwarding on: green while a
  tunnel runs, red when one failed, grey with all of them stopped.
- A right-click on the sidebar's empty space opens a menu: New Session,
  New Group, Quick Connect and Import from ~/.ssh/config.

### Changed

- Termstead no longer opens the tunnels a `~/.ssh/config` names by itself:
  it could neither show nor stop them, and a second tab of the session
  failed on each one. Import them into the session (see above).

### Fixed

- Back from the SFTP tab, the session list is where it was scrolled to,
  not at the top.
- In the Nord theme the text fields were the same color as the form around
  them; they are darker now.

## [0.5.0] - 2026-10-17

### Added

- The sidebar can be hidden, leaving the window to the terminals: View ▸
  Hide Sidebar (⌃⌘S), or the button beside the window's name. The choice is
  remembered.
- With the window split, a tab dragged off its strip follows the pointer
  anywhere over the panes, while the tab itself waits, faded, in its slot.
  Back over its own strip it slides along it as before.
- Two more dark themes: Nord, the calm grey-blue palette many people know
  from their editors, and Synthwave, 80s neon on deep violet.
- About Termstead links to the program's website and to its source on
  GitHub.

### Fixed

- In the session, group and quick-connect forms, the accent ring follows
  the field being typed in; it used to stay on the first field when Tab
  moved on.
- The Homebrew cask declares its macOS requirement as `depends_on macos:
  :sonoma`; newer Homebrew warned about the old `">= :sonoma"` form.

## [0.4.0] - 2026-10-14

### Added

- Panes: the terminal area splits into two panes side by side (⌘D), two
  stacked (⇧⌘D) or four, from buttons beside the gear or the View menu.
  Each pane has its own tab strip, with everything a strip has; the
  dividers can be dragged, and a double-click evens them out. A tab moves
  to another pane by dragging it onto that pane's strip, or with Move to
  Pane in its menu. The other panes are dimmed, and a quiet accent line
  sits under the focused pane's tabs. ⌘] and ⌘[ move between panes, and the status bar,
  the SFTP panel, Find and the menus follow the focused one. Going back to
  fewer panes closes nothing, and Reopen tabs at launch brings the layout
  back too.
- Broadcast input (⌥⌘I, or the antenna beside the layout buttons): what is
  typed or pasted in one pane goes to every visible pane's tab in front.
  The antenna on a pane's tab strip leaves that pane out, or brings it
  back. Every pane that takes the input has a yellow line under its tabs,
  and the status bar says how many there are. Closed tabs, empty panes,
  mouse clicks in programs such as vim, and the terminal's own replies to
  the program are never sent on; going back to one pane turns it off.

- Server load in the status bar: CPU, memory, disk and network of the
  server in front, every three seconds, with the load average and uptime
  in its tooltip. Figures past 90% turn yellow. It reads Linux's /proc over
  the tab's own connection, through any jump hosts, in one channel that
  stays open. Settings ▸ Terminal ▸ Window ▸ Show server load turns it off.

### Changed

- The terminal font's ligatures are off unless turned on in Settings ▸
  Appearance ▸ Ligatures: `->`, `!=` and `=>` read as typed, and fast
  output is cheaper to redraw. Until now they were always on.

### Fixed

- ⌘W closes the tab in front, as Session ▸ Close Tab says. It used to close
  the main window instead and leave Termstead running with no window: the
  stock File ▸ Close had the same shortcut and won. Settings and the forms
  still close on ⌘W.

## [0.3.1] - 2026-10-13

### Added

- The session tree works from the keyboard once a row is clicked, as
  Finder's list does: ↑ and ↓ move through the Pinned strip and the tree
  (⇧ extends the selection), → opens a group or goes into it, ← closes it
  or goes up, Return connects every selected session or opens and closes a
  group, and Esc hands the keyboard back to the terminal. ↓ in the search
  field goes to the first session found.

### Changed

- The status bar shows the terminal's size alone, without
  "UTF-8 · xterm-256color": every tab is the same on both counts.

### Fixed

- Reopen tabs at launch reopened nothing: Termstead declared sudden
  termination, so macOS ended it on Quit before the open tabs were written
  down. It no longer does, and is not ended silently in the background
  either, which would have dropped live ssh sessions.

## [0.3.0] - 2026-10-13

### Added

- A context menu on each tab: Reconnect, Duplicate Tab, Session Settings…,
  Close Tab, Close Other Tabs and Close Tabs to the Right. Closing several
  live tabs asks once.
- ⇧⌘] and ⇧⌘[ show the next and the previous tab (Session ▸ Show Next Tab /
  Show Previous Tab), wrapping round at the ends.
- Settings ▸ Terminal ▸ Window ▸ Reopen tabs at launch: the tabs open when
  Termstead quits connect again the next time it starts, in the same order
  and with the same one in front. Off unless turned on.

### Changed

- A dragged tab stops at the ends of the strip instead of sliding past the
  first slot or over the "+" button.
- A closed tab's icon is struck through, the way macOS marks something
  switched off, rather than only fading — which read as a color gone wrong.

### Fixed

- Escape in Session settings closed the form and opened it straight away
  again, in a window nothing could close, while the rest of the app ignored
  every click.

## [0.2.0] - 2026-10-12

### Added

- Tabs can be dragged along the strip to put them in another order; held
  near either end of a strip that scrolls, a tab scrolls it along. The middle
  mouse button closes a tab.

### Changed

- A tab shows its session's icon where the status dot was, in its group's
  color as in the sidebar; a closed tab fades instead of turning red, since red
  and green are group colors too. A quick connection gets the shell icon.

### Fixed

- With more tabs than fit, the strip pushed the sidebar off the window's left
  edge and squeezed every title out. It scrolls now — with a mouse wheel or a
  vertical swipe anywhere over it, too — and keeps the tab in front in view;
  a long title is shortened in the middle.

## [0.1.1] - 2026-10-12

### Fixed

- The icon picker in the session form came up empty: the space was there, the
  icons were not.

## [0.1.0] - 2026-10-08

The first public release, 0.1.0.

### Added

- Sessions in a tree of groups and subgroups: colors that sessions inside take
  on (a palette or any custom color), an icon per session, pinned sessions,
  search, and drag and drop to reorder or move several rows at once.
- Connections through the system OpenSSH, one tab each: the agent,
  `~/.ssh/config`, `known_hosts` and `ProxyJump` work as in Terminal.
- Jump-host chains of any length; a jump host can be a saved session.
- Passwords and key passphrases in the login Keychain, answered for ssh through
  a helper and handed only to the host they were saved for.
- The SFTP tab over the terminal's own connection: browse, follow the
  terminal's folder, upload and download (drag and drop both ways), rename,
  delete, create folders, and open a remote file in a Mac app with changes
  saved back. The sidebar turns to it once a connection has logged in (unless
  the server has no SFTP; Settings ▸ Terminal ▸ Window turns this off).
- Import of hosts from `~/.ssh/config`.
- Find in the terminal output (⌘F, ⌘G, ⇧⌘G), the match marked in a solid
  color that stands out in every theme, and a configurable scrollback.
- Keyword highlighting in output the server left uncolored: standard (errors,
  warnings, success, IP addresses, URLs) or network (plus interface names,
  up/down and MAC addresses).
- Six themes, Graphite (dark) by default and following macOS light and dark
  mode if chosen; any monospaced font; copy on select; a confirmation before
  pasting several lines; Option as Meta; a confirmation before closing a live
  connection.
- Quick connect by address (⌘K), and closed tabs that keep their output and
  reconnect on Return.
- A text size per tab: ⌘+ and ⌘− (⌘= too) zoom the tab in front, ⌘0 returns
  it to the size set in Settings.
- The sidebar on the left or the right of the window (Settings ▸ Terminal ▸
  Window); its Sessions / SFTP tabs keep to the window's edge.
- Updates through Sparkle: a check once a day and Termstead ▸ Check for
  Updates…; every update is verified against the project's signing key before
  it is installed.
