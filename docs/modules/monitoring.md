# SSH server monitoring

## Missing readings

Trace the Show server load preference from `Sources/Views/MainView.swift`
to `Sources/SSH/ConnectionStore.swift`. Only the active tab gets
`watchesLoad`. In `Sources/SSH/Connection.swift`, the watch requires a
running, logged-in SSH session with an SFTP client. An RDP tunnel could
otherwise show the bastion's load as the desktop's. Unsupported hosts
stop the watch.

## Sampling and display

`Sources/SSH/ServerLoad.swift` contains the Linux /proc scripts, parser and
`ServerLoadWatch`. Two long-lived SSH channels avoid opening a new session
for each sample. Main counters arrive every 3 seconds. Disk readings run
independently every 10 seconds and expire if the disk channel stalls.
Reopening a channel per sample would flood the server authentication log.
Keep these channels free of PTYs so Follow the terminal ignores them.
The remote loop stops on write after disconnection. An unsupported response
ends polling for this connection.

CPU share and network rates need two samples. Regressing counters must
not produce spikes. When a watch restarts, `Connection` fills the status
display from the previous reading while appending the new sample's actual
values to history. Keep that distinction when editing charts in
`Sources/Views/StatusBarView.swift`. The chart covers 60 seconds and breaks
the line at gaps of 7 seconds or more.

## Checks

Run `make test`. `Tests/ServerLoadTests.swift` covers parsing, counter
resets, chart boundaries and tab selection. Launch with
`-sb-route serverLoadStress` and omit `-sb-store` to inspect the layout
with synthetic readings.
