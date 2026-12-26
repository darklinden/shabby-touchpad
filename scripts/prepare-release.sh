#!/usr/bin/env bash
set -euo pipefail
umask 077

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
REQUESTED_TEAM=""
RESET_CREDENTIALS=0
MAC_CONFIG="${HOME}/Library/Application Support/ShabbyTouchpadMac/receiver.json"
IOS_PLIST="${ROOT}/apps/iOS/ShabbyTouchpad/Generated/PrivateDeployment.plist"
OPENSSL_INFO="${ROOT}/vendor/openssl/OpenSSL.xcframework/Info.plist"

usage() {
  printf '%s\n' \
    "Usage: scripts/prepare-release.sh [--team TEAM_ID] [--reset-credentials]" \
    "" \
    "Prepares this checkout for scripts/build-mac-release.sh and scripts/build-ios-release.sh." \
    "Checks the Apple Silicon and Xcode requirements, builds OpenSSL if missing, selects a" \
    "signing team, configures the local project files, and creates or reuses deployment credentials." \
    "--team TEAM_ID          Use this Apple Developer Team ID; otherwise SHABBY_TEAM_ID, an" \
    "                        existing local configuration, or the unique Apple Development team is used." \
    "--reset-credentials     Replace both existing deployment targets with a fresh single-key deployment;" \
    "                        previously installed clients will no longer authenticate." \
    "" \
    "The selected real Team ID is written only to the local working tree. Do not commit or push it."
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --team)
      [[ $# -ge 2 && -n "$2" ]] || { usage >&2; exit 2; }
      REQUESTED_TEAM="$2"
      shift 2
      ;;
    --team=*)
      REQUESTED_TEAM="${1#*=}"
      [[ -n "$REQUESTED_TEAM" ]] || { usage >&2; exit 2; }
      shift
      ;;
    --reset-credentials)
      RESET_CREDENTIALS=1
      shift
      ;;
    --help|-h)
      usage
      exit 0
      ;;
    *)
      printf 'Unknown argument: %s\n' "$1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

fail() {
  printf 'prepare-release: %s\n' "$*" >&2
  exit 1
}

[[ "$(uname -s)" == "Darwin" ]] || fail "macOS is required."
[[ "$(uname -m)" == "arm64" ]] || fail "Apple Silicon is required."

for tool in codesign curl make openssl plutil python3 security shasum tar xcodebuild xcrun; do
  command -v "$tool" >/dev/null 2>&1 || fail "Required tool is missing: ${tool}"
done

XCODE_VERSION="$(xcodebuild -version | awk 'NR == 1 { print $2 }')"
XCODE_MAJOR="${XCODE_VERSION%%.*}"
[[ "$XCODE_MAJOR" =~ ^[0-9]+$ && "$XCODE_MAJOR" -ge 27 ]] || fail "Xcode 27 or newer is required; found ${XCODE_VERSION:-unknown}."

printf '[1/4] Checking OpenSSL...\n'
if [[ -f "$OPENSSL_INFO" ]]; then
  printf '  Reusing %s\n' "${OPENSSL_INFO#"${ROOT}/"}"
else
  "${ROOT}/scripts/bootstrap-openssl.sh"
fi
[[ -f "$OPENSSL_INFO" ]] || fail "OpenSSL XCFramework was not produced."

printf '[2/4] Selecting signing team...\n'
TEAM_ID="$(
  SHABBY_REQUESTED_TEAM="$REQUESTED_TEAM" SHABBY_PROJECT_ROOT="$ROOT" python3 - <<'PY'
import os
import pathlib
import re
import subprocess
import sys

root = pathlib.Path(os.environ["SHABBY_PROJECT_ROOT"])
requested = os.environ.get("SHABBY_REQUESTED_TEAM", "").strip()
if not requested:
    requested = os.environ.get("SHABBY_TEAM_ID", "").strip()
valid = re.compile(r"[A-Z0-9]{10}")


def fail(message):
    print(f"prepare-release: {message}", file=sys.stderr)
    raise SystemExit(1)


if requested:
    selected = requested.upper()
    if valid.fullmatch(selected) is None or selected == "YOUR_TEAM_ID":
        fail("--team and SHABBY_TEAM_ID must be a 10-character Apple Team ID.")
    print(selected)
    raise SystemExit(0)

project_text = (root / "project.yml").read_text(encoding="utf-8")
configured = re.findall(r"(?m)^[ \t]*DEVELOPMENT_TEAM:[ \t]*[\"']?([^\"'\s#]+)", project_text)
if len(configured) == 2 and len(set(configured)) == 1:
    existing = configured[0].upper()
    if valid.fullmatch(existing) is not None and existing != "YOUR_TEAM_ID":
        print(existing)
        raise SystemExit(0)

identity_result = subprocess.run(
    ["/usr/bin/security", "find-identity", "-v", "-p", "codesigning"],
    check=False,
    capture_output=True,
    text=True,
)
teams = set()
for line in identity_result.stdout.splitlines():
    match = re.match(r'\s*\d+\)\s+[0-9A-Fa-f]{40}\s+"(Apple Development: .+)"\s*$', line)
    if match is None:
        continue
    team_match = re.search(r"\(([A-Z0-9]{10})\)\s*$", match.group(1))
    if team_match is not None:
        teams.add(team_match.group(1))

if len(teams) == 1:
    print(next(iter(teams)))
    raise SystemExit(0)
if len(teams) > 1:
    fail("multiple Apple Development teams were found; rerun with --team TEAM_ID.")

installed = pathlib.Path("/Applications/ShabbyTouchpadMac.app")
if installed.is_dir():
    signature = subprocess.run(
        ["/usr/bin/codesign", "-d", "--verbose=4", str(installed)],
        check=False,
        capture_output=True,
        text=True,
    )
    team_match = re.search(r"^TeamIdentifier=([A-Z0-9]{10})$", signature.stderr, re.MULTILINE)
    if team_match is not None:
        print(team_match.group(1))
        raise SystemExit(0)

fail("no Apple Development team was found; sign in to Xcode or rerun with --team TEAM_ID.")
PY
)"

SHABBY_SELECTED_TEAM="$TEAM_ID" SHABBY_PROJECT_ROOT="$ROOT" python3 - <<'PY'
import os
import pathlib
import re
import sys

root = pathlib.Path(os.environ["SHABBY_PROJECT_ROOT"])
team = os.environ["SHABBY_SELECTED_TEAM"]


def fail(message):
    print(f"prepare-release: {message}", file=sys.stderr)
    raise SystemExit(1)


project_path = root / "project.yml"
project_text = project_path.read_text(encoding="utf-8")
project_pattern = re.compile(r"(?m)^([ \t]*DEVELOPMENT_TEAM:[ \t]*)([^#\r\n]+?)[ \t]*$")
project_values = [match.group(2).strip("\"'") for match in project_pattern.finditer(project_text)]
if len(project_values) != 2:
    fail("project.yml must contain exactly two DEVELOPMENT_TEAM settings.")
new_project = project_pattern.sub(lambda match: match.group(1) + team, project_text)
if [match.group(2) for match in project_pattern.finditer(new_project)] != [team, team]:
    fail("project.yml team configuration could not be updated safely.")

pbx_path = root / "ShabbyTouchpad.xcodeproj" / "project.pbxproj"
pbx_text = pbx_path.read_text(encoding="utf-8")
pbx_pattern = re.compile(r"(?m)^([ \t]*(?:DEVELOPMENT_TEAM|DevelopmentTeam) = )([^;\r\n]+)(;)")
pbx_values = [match.group(2).strip() for match in pbx_pattern.finditer(pbx_text)]
if len(pbx_values) != 6:
    fail("Generated project must contain exactly six team settings.")
new_pbx = pbx_pattern.sub(lambda match: match.group(1) + team + match.group(3), pbx_text)
if [match.group(2).strip() for match in pbx_pattern.finditer(new_pbx)] != [team] * 6:
    fail("Generated project team configuration could not be updated safely.")

if new_project != project_text:
    project_path.write_text(new_project, encoding="utf-8")
if new_pbx != pbx_text:
    pbx_path.write_text(new_pbx, encoding="utf-8")
PY

plutil -lint "${ROOT}/ShabbyTouchpad.xcodeproj/project.pbxproj" >/dev/null
printf '  Configured the local project for the selected Apple Development team.\n'

printf '[3/4] Checking deployment credentials...\n'
if [[ "$RESET_CREDENTIALS" -eq 1 ]]; then
  "${ROOT}/scripts/provision.sh" --force
elif [[ -f "$MAC_CONFIG" && -f "$IOS_PLIST" ]]; then
  prepare-release-validate-credentials() {
    SHABBY_MAC_CONFIG="$MAC_CONFIG" SHABBY_IOS_PLIST="$IOS_PLIST" python3 - <<'PY'
import base64
import json
import os
import pathlib
import plistlib
import re
import sys


def fail(message):
    print(f"prepare-release: {message}", file=sys.stderr)
    raise SystemExit(1)


def validate(document, label):
    if not isinstance(document, dict) or type(document.get("formatVersion")) is not int or document.get("formatVersion") != 1:
        fail(f"{label} has an unsupported credential format.")
    keys = document.get("keys")
    active = document.get("activeKeyID")
    if not isinstance(keys, dict) or not keys or not isinstance(active, str) or active not in keys:
        fail(f"{label} has no usable active credential.")
    decoded = {}
    for key_id, encoded in keys.items():
        if not isinstance(key_id, str) or re.fullmatch(r"[0-9a-f]{32}", key_id) is None:
            fail(f"{label} contains an invalid public key id.")
        if not isinstance(encoded, str):
            fail(f"{label} contains an invalid credential entry.")
        try:
            raw = base64.b64decode(encoded, validate=True)
        except Exception:
            fail(f"{label} contains an invalid credential entry.")
        if len(raw) != 32:
            fail(f"{label} contains an invalid credential entry.")
        decoded[key_id] = raw
    return active, decoded


try:
    with open(os.environ["SHABBY_MAC_CONFIG"], "rb") as source:
        mac_document = json.load(source)
except Exception:
    fail("the existing Mac receiver credential is unreadable or malformed.")
try:
    with open(os.environ["SHABBY_IOS_PLIST"], "rb") as source:
        ios_document = plistlib.load(source)
except Exception:
    fail("the existing iOS private resource is unreadable or malformed.")

active, mac_keys = validate(mac_document, "the existing Mac receiver credential")
_, ios_keys = validate(ios_document, "the existing iOS private resource")
if active not in ios_keys or ios_keys[active] != mac_keys[active]:
    fail("existing Mac and iOS credentials do not share the active key; run scripts/provision.sh --rotate before preparing, or use --reset-credentials for a fresh pairing.")
PY
  }
  prepare-release-validate-credentials
  printf '  Reusing the existing matching Mac and iOS credentials.\n'
elif [[ ! -e "$MAC_CONFIG" && ! -e "$IOS_PLIST" ]]; then
  "${ROOT}/scripts/provision.sh"
elif [[ -f "$MAC_CONFIG" ]]; then
  fail "the iOS private resource is missing while the Mac credential exists; restore it, remove the incomplete deployment, or use --reset-credentials."
else
  fail "the Mac receiver credential is missing while the iOS private resource exists; restore it, remove the incomplete deployment, or use --reset-credentials."
fi

printf '[4/4] Checking tracked-file credential hygiene...\n'
"${ROOT}/scripts/verify-release.sh"

printf '\nRelease preparation is complete.\n'
printf 'Next, run only:\n'
printf '  scripts/build-mac-release.sh\n'
printf '  scripts/build-ios-release.sh\n'
