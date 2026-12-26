#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
exec python3 - "$ROOT" "$@" <<'PY'
import argparse
import base64
import pathlib
import re
import subprocess
import sys

parser = argparse.ArgumentParser()
parser.add_argument("default_root")
parser.add_argument("--root")
parser.add_argument("--mac-app")
arguments = parser.parse_args()

root = pathlib.Path(arguments.root or arguments.default_root).resolve()


def fail(message):
    print(message, file=sys.stderr)
    raise SystemExit(1)


def run_git(*git_arguments):
    try:
        return subprocess.run(
            ["/usr/bin/git", "-C", str(root), *git_arguments],
            check=True,
            capture_output=True,
        ).stdout
    except Exception:
        fail("FAIL source credential hygiene: repository index is unreadable")


fixture_source = run_git("show", ":Tests/ShabbyProtocolTests/TestSupport.swift")
fixture_encoded_needles = re.findall(rb'"([A-Za-z0-9+/]{43}=)"', fixture_source)
try:
    fixture_raw_needles = [
        base64.b64decode(encoded, validate=True)
        for encoded in fixture_encoded_needles
    ]
except Exception:
    fixture_raw_needles = []
range_fixtures = re.findall(rb"Array\((\d+)\.\.\.(\d+)\)", fixture_source)
for low, high in range_fixtures:
    low, high = int(low), int(high)
    if 0 <= low <= high <= 255:
        fixture_raw_needles.append(bytes(range(low, high + 1)))
if len(fixture_encoded_needles) < 2 or len(fixture_raw_needles) < 3 or any(len(key) != 32 for key in fixture_raw_needles):
    fail("FAIL source credential hygiene: test fixture source does not define all three 256-bit fixtures")
base64_32_bytes = re.compile(rb"(?<![A-Za-z0-9+/])[A-Za-z0-9+/]{43}=(?![A-Za-z0-9+/=])")


def credential_violations(data, include_raw, include_arbitrary=True):
    violations = set()
    needles = fixture_encoded_needles + fixture_raw_needles if include_raw else fixture_encoded_needles
    if any(needle in data for needle in needles):
        violations.add("contains a fixture PSK")
    if include_arbitrary:
        for match in base64_32_bytes.finditer(data):
            try:
                if len(base64.b64decode(match.group(0), validate=True)) == 32:
                    violations.add("contains a base64 256-bit key")
            except Exception:
                pass
    return violations


violations = []
for raw_path in run_git("ls-files", "-z").split(b"\0"):
    if not raw_path:
        continue
    relative = raw_path.decode("utf-8", errors="replace")
    path = root / relative
    basename = path.name
    if basename in {"receiver.json", "PrivateDeployment.plist"}:
        violations.append(f"{relative}: credential material must not be tracked")
        continue
    if relative.startswith(("backups/", "deployments/")):
        violations.append(f"{relative}: deployment output must not be tracked")
        continue
    if relative.startswith("apps/iOS/ShabbyTouchpad/Generated/") and relative != "apps/iOS/ShabbyTouchpad/Generated/.gitkeep":
        violations.append(f"{relative}: generated private resources must not be tracked")
        continue
    is_production = relative.startswith(("Sources/", "apps/Mac/", "apps/iOS/"))
    if not is_production and relative.startswith("Tests/"):
        continue
    data = run_git("show", f":{relative}")
    for violation in sorted(credential_violations(data, include_raw=True, include_arbitrary=is_production)):
        violations.append(f"{relative}: {violation}")

if violations:
    for violation in violations:
        print(f"FAIL source credential hygiene: {violation}")
    raise SystemExit(1)
print("PASS source credential hygiene: non-test tracked files contain no fixture PSK; production sources contain no embedded PSK")

if arguments.mac_app:
    mac_app = pathlib.Path(arguments.mac_app).resolve()
    if not mac_app.is_dir():
        fail(f"FAIL receiver artifact hygiene: app bundle does not exist: {mac_app}")
    artifact_violations = []
    scanned = 0
    for path in sorted(mac_app.rglob("*")):
        if path.is_symlink() or not path.is_file():
            continue
        relative = path.relative_to(mac_app)
        if "_CodeSignature" in relative.parts:
            continue
        scanned += 1
        if path.name in {"receiver.json", "PrivateDeployment.plist"}:
            artifact_violations.append(f"{relative}: embedded credential resource is forbidden")
            continue
        data = path.read_bytes()
        for violation in sorted(credential_violations(data, include_raw=False)):
            artifact_violations.append(f"{relative}: {violation}")
    if artifact_violations:
        for violation in artifact_violations:
            print(f"FAIL receiver artifact hygiene: {violation}")
        raise SystemExit(1)
    print(
        "PASS receiver artifact hygiene: "
        f"{scanned} non-signature file(s) scanned; no embedded deployment resource or encoded fixture PSK"
    )
PY
