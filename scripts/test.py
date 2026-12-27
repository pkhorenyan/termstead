"""Run Swift Testing and summarize the resulting xcresult, including skipped labs."""
import json
import os
from collections import Counter
from pathlib import Path
import platform
import subprocess
import sys
import tempfile


def filters(scope):
    if scope == "local":
        suite = os.environ.get("SUITE")
        return [suite] if suite else []
    if scope == "s3":
        return ["S3Tests"]
    if scope == "vault":
        return [
            "VaultOIDCTests",
            "TestLabTests/vaultPasswordOpensAnSSHSession()",
            "TestLabTests/vaultCertificateOpensSSHAndSFTP()",
            "TestLabTests/vaultDesktopLogins()",
            "TestLabTests/vaultProfilesForJumpAndTarget()",
            "VNCLabTests/reconnectRefreshesVaultBeforeOpeningAnotherSocket()",
        ]
    if scope != "all":
        sys.exit(f"Unknown test scope: {scope}")
    return []


def read_result(path, kind):
    return json.loads(subprocess.check_output(
        ["xcrun", "xcresulttool", "get", "test-results", kind, "--path", path]
    ))


def cases(nodes):
    for node in nodes:
        if node["nodeType"] == "Test Case":
            yield node
        else:
            yield from cases(node.get("children", []))


def run(scope):
    output = Path("build/TestResults")
    output.mkdir(parents=True, exist_ok=True)
    directory = Path(tempfile.mkdtemp(prefix=scope + "-", dir=output))
    result = directory / "tests.xcresult"
    log = directory / "xcodebuild.log"
    selected = filters(scope)
    command = [
        "xcodebuild", "-project", "Termstead.xcodeproj", "-scheme", "Termstead",
        "-configuration", "Debug", "-derivedDataPath", "build",
        "-destination", f"platform=macOS,arch={platform.machine()}",
        "-resultBundlePath", result, "test",
        *["-only-testing:TermsteadTests/" + name for name in selected],
    ]
    print(f"Testing {scope} · log in {log}", flush=True)
    with log.open("w") as stream:
        status = subprocess.run(command, stdout=stream, stderr=subprocess.STDOUT).returncode
    if status:
        lines = log.read_text(errors="replace").splitlines()
        errors = [line for line in lines if "error:" in line or "failed" in line.lower()]
        print("\n".join((errors or lines)[-12:]), file=sys.stderr)
    if not result.exists():
        return status or 1
    summary = read_result(result, "summary")
    print(f"Passed {summary['passedTests']} · Failed {summary['failedTests']} · Skipped {summary['skippedTests']}")
    tests = list(cases(read_result(result, "tests")["testNodes"]))
    skipped = Counter(test["nodeIdentifier"].split("/")[0] for test in tests if test["result"] == "Skipped")
    if skipped:
        print("Suites with skips:", ", ".join(f"{name} ({count})" for name, count in sorted(skipped.items())))
    for failure in summary.get("testFailures", [])[:8]:
        print(failure.get("testName"), failure.get("failureText", "")[:300])
    if status:
        return status
    if not summary["passedTests"] or summary["failedTests"]:
        sys.exit("No passing tests or unexpected failures. Check the selection and log.")
    # Xcode can exit successfully for a filter that matched nothing.
    passed = {test["nodeIdentifier"] for test in tests if test["result"] == "Passed"}
    for name in selected:
        if not any(case == name or case.startswith(name + "/") for case in passed):
            sys.exit(f"No passing test matched {name}. Check the suite name and fixtures.")
    if scope in ("s3", "vault") and summary["skippedTests"]:
        sys.exit("A required integration test was skipped.")
    if scope == "all":
        if sum(skipped.values()) != summary["skippedTests"]:
            sys.exit("Unidentified skips. Inspect the result bundle before releasing.")
        # Linux clipboard tests have their own runner. Mac screen sharing needs a separate host.
        missing = set(skipped) - {"VNCLinuxFilesTests", "VNCMacOSTests", "TerminalFontTests", "VaultExpiryTests"}
        if missing:
            sys.exit("Unexpected skips in " + ", ".join(sorted(missing)))
    return 0


if __name__ == "__main__":
    sys.exit(run(sys.argv[1]))
