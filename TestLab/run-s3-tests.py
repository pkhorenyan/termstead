"""Run a command against disposable S3, SSH jump and fault injection servers.

Usage: build/s3-venv/bin/python TestLab/run-s3-tests.py COMMAND [ARG ...]
"""
from contextlib import contextmanager
import os
from pathlib import Path
import select
import signal
import socket
import subprocess
import sys
import tempfile
import time


def check_ports():
    # 19992 must stay unreachable except through the SSH jump.
    for port in (19091, 19093, 19991, 19992):
        with socket.socket() as probe:
            probe.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
            try:
                probe.bind(("127.0.0.1", port))
            except OSError as error:
                sys.exit(f"Cannot reserve 127.0.0.1:{port} ({error}). "
                         "Stop the existing lab or conflicting listener first.")


@contextmanager
def child(command, **options):
    process = subprocess.Popen(command, start_new_session=True, **options)
    try:
        yield process
    finally:
        if process.poll() is None:
            # Both lab scripts clean up their temporary resources on Ctrl-C.
            os.killpg(process.pid, signal.SIGINT)
            try:
                process.wait(timeout=5)
            except subprocess.TimeoutExpired:
                os.killpg(process.pid, signal.SIGKILL)
                process.wait()


@contextmanager
def lab(script, prefix):
    # Only trust our own child's readiness message, after seeding or binding
    # both routes. A successful TCP connection alone could be another lab.
    command = [sys.executable, "-u", str(Path(__file__).with_name(script))]
    env = dict(os.environ, NO_PROXY="127.0.0.1", no_proxy="127.0.0.1")
    with tempfile.TemporaryFile() as log, child(
        command, env=env, stdout=subprocess.PIPE, stderr=log, bufsize=0
    ) as process:
        deadline = time.monotonic() + 30
        with process.stdout as output:
            while select.select([output], [], [], max(0, deadline - time.monotonic()))[0]:
                line = output.readline().decode().strip()
                if not line:
                    break
                if line.startswith(prefix):
                    yield process, line[len(prefix):]
                    return
        log.seek(0)
        sys.stderr.write(log.read().decode(errors="replace"))
        sys.exit(f"{script} failed to become ready within 30 seconds. "
                 "Check the lab ports and run make setup-s3 to install dependencies.")


def main(command):
    if not command:
        sys.exit(__doc__)
    check_ports()
    with lab("s3.py", "S3 lab on ") as (server, _), \
            lab("s3_routes.py", "TEST_RUNNER_TERMSTEAD_S3_JUMP=") as (routes, hosts):
        env = dict(os.environ, TEST_RUNNER_TERMSTEAD_S3_LAB="1",
                   TEST_RUNNER_TERMSTEAD_S3_JUMP=hosts, TEST_RUNNER_TERMSTEAD_S3_FAULTS="1")
        with child(command, env=env) as test:
            while test.poll() is None:
                if server.poll() is not None or routes.poll() is not None:
                    sys.exit("An S3 lab server stopped unexpectedly. Stopping the test command.")
                time.sleep(0.1)
            return test.returncode if test.returncode >= 0 else 128 - test.returncode


def interrupted(signum, frame):
    sys.exit(128 + signum)


if __name__ == "__main__":
    for sig in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
        signal.signal(sig, interrupted)
    try:
        sys.exit(main(sys.argv[1:]))
    except OSError as error:
        sys.exit(str(error))
