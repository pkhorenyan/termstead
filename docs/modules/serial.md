# Serial consoles

Serial sessions use the device path in Session.host and the line settings in
SerialOptions. The default is 9600 baud, 8N1, no flow control and CR on Return.
Choose a /dev/cu.* device from the macOS menu or enter the path manually.
Use Refresh to rescan after connecting a device. The local lab uses
/dev/ttysNNN. The numeric network port is unused.

Connection.startSerial starts the bundled termstead-serial tool in SwiftTerm.
The helper opens the device exclusively and configures termios. A closed
session reconnects on Return. The tab menu sends Break through SIGUSR1.
Keep serial consoles outside broadcast input and file browsing.

Run make run-serial to start a simulated switch and open lab-serial. Press
Return, then try ?, show version, show interfaces, configure terminal,
hostname Demo and end. Stop the simulator with Ctrl-C. The configuration
lasts only for the simulator process.

Run make test-serial for bidirectional traffic, line endings and exclusive
access. The hosted test also checks saved settings, tab reconnect and hangup.
A PTY cannot validate baud timing, electrical flow control or Break
on a physical adapter.
