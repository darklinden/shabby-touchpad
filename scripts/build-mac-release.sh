#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DERIVED_DATA="${ROOT}/build/DerivedDataReleaseMac"
APP="${DERIVED_DATA}/Build/Products/Release/ShabbyTouchpadMac.app"

usage() {
  printf '%s\n' \
    "Usage: scripts/build-mac-release.sh" \
    "" \
    "Builds ShabbyTouchpadMac with the Release configuration for arm64 macOS." \
    "Output: ${APP}"
}

while [[ $# -gt 0 ]]; do
  case "$1" in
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

xcodebuild -project "${ROOT}/ShabbyTouchpad.xcodeproj" \
  -scheme ShabbyTouchpadMac \
  -configuration Release \
  -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath "${DERIVED_DATA}" \
  -allowProvisioningUpdates \
  build

if [[ ! -d "${APP}" ]]; then
  printf 'Expected Release app was not produced: %s\n' "${APP}" >&2
  exit 1
fi

printf '\nRelease Mac app: %s\n' "${APP}"
