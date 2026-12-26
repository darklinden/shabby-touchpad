#!/usr/bin/env bash
set -euo pipefail
umask 077

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DERIVED_DATA="${ROOT}/build/DerivedDataReleaseIOS"
ARCHIVE="${DERIVED_DATA}/Archives/ShabbyTouchpadIOS.xcarchive"
EXPORT_DIR="${ROOT}/build/ios-release"
EXPORT_OPTIONS="${DERIVED_DATA}/ShabbyTouchpadReleaseExport.plist"
IPA="${EXPORT_DIR}/ShabbyTouchpad.ipa"
BUNDLE_ID="dev.shabby.touchpad.ios"
DEVICE=""
PAYLOAD_DIR=""

usage() {
  printf '%s\n' \
    "Usage: scripts/build-ios-release.sh [--device UDID]" \
    "" \
    "Archives ShabbyTouchpadIOS with the Release configuration, exports a" \
    "development-signed IPA to ${IPA}," \
    "and installs and launches that IPA payload on a connected physical iPhone." \
    "--device UDID  Select the target iPhone; defaults to the unique paired, booted physical iPhone."
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --device|-d)
      if [[ $# -lt 2 || -z "$2" ]]; then
        printf '%s\n' '--device requires a UDID.' >&2
        usage >&2
        exit 2
      fi
      DEVICE="$2"
      shift 2
      ;;
    --device=*)
      DEVICE="${1#*=}"
      if [[ -z "${DEVICE}" ]]; then
        printf '%s\n' '--device requires a UDID.' >&2
        usage >&2
        exit 2
      fi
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

if [[ -z "${DEVICE}" ]]; then
  if ! DEVICE="$({
    xcrun devicectl list devices --json-output - 2>/dev/null
  } | python3 -c '
import json
import sys

try:
    payload = json.load(sys.stdin)
    devices = payload["result"]["devices"]
except Exception:
    print("Unable to read connected devices from devicectl.", file=sys.stderr)
    raise SystemExit(1)

eligible = []
for device in devices:
    properties = device.get("properties") or {}
    hardware = properties.get("hardware") or device.get("hardwareProperties") or {}
    connection = properties.get("connection") or device.get("connectionProperties") or {}
    state = properties.get("state") or device.get("deviceProperties") or {}
    fidelity = hardware.get("fidelity") or hardware.get("reality")
    if fidelity != "physical" or hardware.get("productFamily") != "iPhone":
        continue
    if connection.get("pairingState") != "paired":
        continue
    if state.get("bootState") is not None and state.get("bootState") != "booted":
        continue
    identifier = hardware.get("udid") or device.get("identifier")
    name = hardware.get("marketingName") or state.get("name") or "iPhone"
    eligible.append((name, identifier))

if not eligible:
    print("No paired, booted physical iPhone found. Connect, unlock and trust this Mac, and enable Developer Mode.", file=sys.stderr)
    raise SystemExit(1)
if len(eligible) > 1:
    print("Multiple paired, booted physical iPhones found; select one with --device UDID.", file=sys.stderr)
    for name, identifier in eligible:
        print(f"  {name}: {identifier}", file=sys.stderr)
    raise SystemExit(1)

print(eligible[0][1])
')"; then
    exit 1
  fi
fi

move_to_trash() {
  local path="$1"
  if command -v trash >/dev/null 2>&1 && trash "${path}" >/dev/null 2>&1; then
    return 0
  fi
  osascript - "${path}" >/dev/null <<'APPLESCRIPT'
on run argv
  tell application "Finder" to delete POSIX file (item 1 of argv)
end run
APPLESCRIPT
}

cleanup_payload() {
  if [[ -n "${PAYLOAD_DIR}" && -e "${PAYLOAD_DIR}" ]]; then
    if ! move_to_trash "${PAYLOAD_DIR}"; then
      printf 'Could not move temporary IPA payload to Trash: %s\n' "${PAYLOAD_DIR}" >&2
    fi
  fi
}
trap cleanup_payload EXIT

mkdir -p "${DERIVED_DATA}" "${EXPORT_DIR}"
chmod 700 "${DERIVED_DATA}" "${EXPORT_DIR}"

cat > "${EXPORT_OPTIONS}" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>destination</key>
	<string>export</string>
	<key>method</key>
	<string>debugging</string>
	<key>signingStyle</key>
	<string>automatic</string>
</dict>
</plist>
PLIST
plutil -lint "${EXPORT_OPTIONS}" >/dev/null

xcodebuild -project "${ROOT}/ShabbyTouchpad.xcodeproj" \
  -scheme ShabbyTouchpadIOS \
  -configuration Release \
  -destination 'generic/platform=iOS' \
  -archivePath "${ARCHIVE}" \
  -derivedDataPath "${DERIVED_DATA}" \
  -allowProvisioningUpdates \
  archive

ARCHIVE_APP="${ARCHIVE}/Products/Applications/ShabbyTouchpad.app"
if [[ ! -d "${ARCHIVE_APP}" ]]; then
  printf 'Expected archived app was not produced: %s\n' "${ARCHIVE_APP}" >&2
  exit 1
fi

xcodebuild -exportArchive \
  -archivePath "${ARCHIVE}" \
  -exportPath "${EXPORT_DIR}" \
  -exportOptionsPlist "${EXPORT_OPTIONS}" \
  -allowProvisioningUpdates

if [[ ! -f "${IPA}" ]]; then
  printf 'Expected IPA was not produced: %s\n' "${IPA}" >&2
  exit 1
fi
chmod 700 "${EXPORT_DIR}"
chmod 600 "${IPA}"
unzip -tq "${IPA}" >/dev/null

PAYLOAD_DIR="$(mktemp -d "${DERIVED_DATA}/ExportedPayload.XXXXXX")"
ditto -x -k "${IPA}" "${PAYLOAD_DIR}"
PAYLOAD_APP="${PAYLOAD_DIR}/Payload/ShabbyTouchpad.app"
if [[ ! -d "${PAYLOAD_APP}" ]]; then
  printf 'Exported IPA does not contain the expected app: %s\n' "${PAYLOAD_APP}" >&2
  exit 1
fi
codesign --verify --deep --strict --verbose=2 "${PAYLOAD_APP}"

xcrun devicectl device install app --device "${DEVICE}" "${PAYLOAD_APP}"
xcrun devicectl device process launch --device "${DEVICE}" --terminate-existing "${BUNDLE_ID}"

printf '\nRelease iPhone IPA: %s\n' "${IPA}"
printf 'Installed and launched %s on %s\n' "${BUNDLE_ID}" "${DEVICE}"
