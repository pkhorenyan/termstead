"""Run RemoteClipboardTests against TestLab and a loopback SFTP server without copy-data.

Start lab.sh and s3.py first. Install asyncssh in the S3 lab environment,
then run python TestLab/remote_clipboard.py from the project root. With command
arguments, keep the same fixtures alive for that command instead of the default suite.
"""
import asyncio
from contextlib import contextmanager
import os
from pathlib import Path
import subprocess
import sys
import tempfile

import asyncssh
from asyncssh.sftp import SFTPServerHandler


class LocalServer(asyncssh.SSHServer):
    def begin_auth(self, user):
        return False


@contextmanager
def master(folder, name, port, public_key, identity=""):
    hosts = folder / (name + "_hosts")
    hosts.write_bytes(f"[127.0.0.1]:{port} ".encode() + public_key)
    config = folder / (name + "config")
    config.write_text(f"""Host lab
 HostName 127.0.0.1
 Port {port}
 User lab
 UserKnownHostsFile {hosts}
 StrictHostKeyChecking yes
 BatchMode yes
 IdentitiesOnly yes
 {identity}
""")
    command = ["/usr/bin/ssh", "-S", str(folder / (name + ".sock")), "-F", str(config)]
    subprocess.run(command + ["-MNf", "lab"], check=True)
    try:
        yield
    finally:
        subprocess.run(command + ["-O", "exit", "lab"], check=False)


async def main():
    key = asyncssh.generate_private_key("ssh-ed25519")
    # Change only the capabilities of this disposable server process.
    SFTPServerHandler._extensions = [
        pair for pair in SFTPServerHandler._extensions if pair[0] != b"copy-data"
    ]
    direct = Path(__file__).parent / ".state/hostkeys/direct.pub"
    with tempfile.TemporaryDirectory(dir="/tmp") as directory:
        folder = Path(directory)
        root = folder / "empty"
        root.mkdir()
        async with await asyncssh.create_server(
            LocalServer, "127.0.0.1", 0, server_host_keys=[key],
            sftp_factory=lambda channel: asyncssh.SFTPServer(channel, chroot=str(root)),
        ) as server:
            with master(folder, "ssh", 2201, direct.read_bytes(), "IdentityFile ~/.ssh/termstead-lab"):
                # The event loop must remain available for the test client.
                def test():
                    with master(folder, "legacy", server.get_port(), key.export_public_key()):
                        env = dict(os.environ, TEST_RUNNER_TERMSTEAD_SFTP_FIXTURE=directory,
                                   TEST_RUNNER_TERMSTEAD_SFTP_LEGACY=directory, TEST_RUNNER_TERMSTEAD_S3_LAB="1")
                        command = sys.argv[1:] or [
                            "xcodebuild", "-project", "Termstead.xcodeproj", "-scheme", "Termstead",
                            "-configuration", "Debug", "-derivedDataPath", "build",
                            "-destination", "platform=macOS", "test",
                            "-only-testing:TermsteadTests/RemoteClipboardTests",
                        ]
                        return subprocess.run(command, env=env).returncode
                return await asyncio.to_thread(test)


if __name__ == "__main__":
    sys.exit(asyncio.run(main()))
