"""Local serial console. Keep the PTY open across reconnects."""
import json
import os
import pty
import select
import subprocess
import sys
import tty

APP = "build/Build/Products/Release/Termstead.app"


def console(master):
    name = "Switch"
    config = False
    line = bytearray()
    previous_cr = False
    while data := os.read(master, 4096):
        for byte in data:
            # A CRLF pair is one Return, even across separate reads.
            skip_lf = byte == 10 and previous_cr
            previous_cr = byte == 13
            if skip_lf:
                continue
            if byte in (8, 127):
                if line:
                    line.pop()
                    os.write(master, b"\b \b")
            elif byte in (10, 13):
                command = line.decode(errors="replace").strip()
                line.clear()
                response = ""
                if command == "show version":
                    response = "Termstead virtual switch 1.0"
                elif command == "show interfaces":
                    response = "Ethernet1 up\r\nEthernet2 down"
                elif command == "configure terminal":
                    config = True
                elif command in ("exit", "end"):
                    config = False
                elif config and command.startswith("hostname ") and command[9:].isalnum():
                    name = command[9:]
                elif command == "?":
                    response = "show version, show interfaces, configure terminal, hostname NAME, end"
                elif command:
                    response = "Unknown command. Type ? for help."
                prompt = "(config)#" if config else ">"
                os.write(master, ("\r\n" + (response + "\r\n" if response else "") + name + prompt + " ").encode())
            elif 32 <= byte < 127 and len(line) < 1024:
                line.append(byte)
                os.write(master, bytes([byte]))


def check(path, master):
    for ending, expected in [("CR", b"\r"), ("LF", b"\n"), ("CRLF", b"\r\n")]:
        parent, child = pty.openpty()
        tty.setraw(child)
        args = [APP + "/Contents/MacOS/termstead-serial", path, json.dumps(
            dict(baud=9600, bits=8, parity="None", stop=1, flow="None", ending=ending))]
        process = subprocess.Popen(args, stdin=child, stdout=child, stderr=child)
        try:
            os.write(parent, b"show version\r")
            assert select.select([master], [], [], 4)[0], "No serial input"
            assert os.read(master, 128) == b"show version" + expected
            os.write(master, b"Switch> ")
            assert select.select([parent], [], [], 4)[0], "No terminal output"
            assert os.read(parent, 128) == b"Switch> "
            busy = subprocess.run(args, stdin=child, stdout=child, stderr=child, timeout=3)
            assert busy.returncode != 0, "Port was opened twice"
            print(ending, "passed")
        finally:
            process.terminate()
            process.wait(timeout=3)
            os.close(parent)
            os.close(child)


if __name__ == "__main__":
    master, slave = pty.openpty()
    tty.setraw(slave)
    path = os.ttyname(slave)
    if sys.argv[1:] == ["--test"]:
        check(path, master)
    else:
        print(f"Serial lab on {path}. Press Return in Termstead. Ctrl-C stops the lab.", flush=True)
        subprocess.run(["open", "-n", APP, "--args", "-sb-sample", "YES",
                        "-sb-serial-device", path, "-sb-connect", "lab-serial"], check=True)
        try:
            console(master)
        except KeyboardInterrupt:
            pass
