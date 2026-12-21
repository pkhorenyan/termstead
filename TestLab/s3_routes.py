"""Optional loopback routes for S3Tests. Run with TestLab/s3.py running.

Install asyncssh in the lab venv and run python TestLab/s3_routes.py.
Set TEST_RUNNER_TERMSTEAD_S3_JUMP to the printed known_hosts path and
TEST_RUNNER_TERMSTEAD_S3_FAULTS=1 on xcodebuild test.
"""
import asyncio
from collections import Counter
import http.client
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path
import tempfile
from threading import Thread
from urllib.parse import parse_qs, urlsplit

import asyncssh


class Jump(asyncssh.SSHServer):
    def connection_made(self, conn):
        self.conn = conn

    def begin_auth(self, user):
        return False

    def connection_requested(self, host, port, orig, origport):
        # Port 19992 has no listener. Only this test SSH route can reach it.
        if (host, port) == ("127.0.0.1", 19992):
            return self.conn.forward_connection("127.0.0.1", 19091)
        return False


class InterruptSecondPart(BaseHTTPRequestHandler):
    attempts = Counter()

    def relay(self):
        target = urlsplit(self.path)
        body = self.rfile.read(int(self.headers.get("Content-Length", 0)))
        if "/reject-copy-" in target.path and self.headers.get("x-amz-copy-source"):
            self.send_error(501, "CopyObject unsupported")
            return
        if "/direct-only-" in target.path and self.command == "GET":
            self.send_error(400, "The client must not download this object")
            return
        part = parse_qs(target.query).get("partNumber", [None])[0]
        if self.command == "GET" and "Range" in self.headers:
            part = "1" if self.headers["Range"].startswith("bytes=0-") else "2"
        if part:
            key = self.command, target.path, part
            self.attempts[key] += 1
            attempt = self.attempts[key]
            if part == "1" and attempt > 1:
                self.send_error(400, "Already transferred part 1")
                return
            if part == "2" and "/resume-manual-" in target.path and attempt <= 3:
                self.send_error(503, "Injected failure")
                return
            if part == "2" and attempt == 1:
                if self.command == "GET":
                    # Lose the connection before the response reaches the client.
                    self.close_connection = True
                else:
                    self.send_response(429)
                    self.send_header("Retry-After", "1")
                    self.end_headers()
                return

        conn = http.client.HTTPConnection("127.0.0.1", 19091, timeout=30)
        try:
            conn.request(self.command, self.path, body, dict(self.headers))
            response = conn.getresponse()
            self.send_response(response.status)
            for name, value in response.getheaders():
                if name.lower() not in ("connection", "transfer-encoding", "server", "date"):
                    self.send_header(name, value)
            self.end_headers()
            self.wfile.write(response.read())
        finally:
            conn.close()

    do_GET = do_HEAD = do_PUT = do_POST = do_DELETE = relay


async def main():
    key = asyncssh.generate_private_key("ssh-ed25519")
    with tempfile.TemporaryDirectory() as folder, HTTPServer(("127.0.0.1", 19093), InterruptSecondPart) as server:
        hosts = Path(folder) / "known_hosts"
        hosts.write_bytes(b"[127.0.0.1]:19991 " + key.export_public_key())
        Thread(target=server.serve_forever, daemon=True).start()
        async with await asyncssh.create_server(Jump, "127.0.0.1", 19991, server_host_keys=[key]) as jump:
            print(f"TEST_RUNNER_TERMSTEAD_S3_JUMP={hosts}", flush=True)
            await jump.wait_closed()


if __name__ == "__main__":
    asyncio.run(main())
