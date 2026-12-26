#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DERIVED_DATA="${ROOT}/build/DerivedDataReleaseMac"
APP="${DERIVED_DATA}/Build/Products/Release/ShabbyTouchpadMac.app"
INSTALL_DIR="/Applications"
INSTALLED_APP="${INSTALL_DIR}/ShabbyTouchpadMac.app"
STAGING_APP=""

usage() {
  printf '%s\n' \
    "Usage: scripts/build-mac-release.sh" \
    "" \
    "Builds ShabbyTouchpadMac with the Release configuration for arm64 macOS," \
    "verifies its signature, and installs it to ${INSTALLED_APP}." \
    "An existing running instance is quit normally and reopened after installation."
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

if [[ ! -w "${INSTALL_DIR}" ]]; then
  printf 'Cannot install to %s: directory is not writable.\n' "${INSTALL_DIR}" >&2
  exit 1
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

cleanup_staging() {
  if [[ -n "${STAGING_APP}" && -e "${STAGING_APP}" ]]; then
    move_to_trash "${STAGING_APP}" || true
  fi
}
trap cleanup_staging EXIT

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

codesign --verify --deep --strict --verbose=2 "${APP}"

STAGING_APP="${INSTALL_DIR}/.ShabbyTouchpadMac.app.installing.$$"
if [[ -e "${STAGING_APP}" ]]; then
  printf 'Staging path already exists: %s\n' "${STAGING_APP}" >&2
  exit 1
fi
ditto "${APP}" "${STAGING_APP}"
codesign --verify --deep --strict --verbose=2 "${STAGING_APP}"

app_is_running() {
  pgrep -f '[S]habbyTouchpadMac\.app/Contents/MacOS/ShabbyTouchpadMac' >/dev/null 2>&1
}

WAS_RUNNING=0
if app_is_running; then
  WAS_RUNNING=1
  if ! osascript -e 'tell application id "dev.shabby.touchpad.mac" to quit'; then
    printf 'Could not request a normal quit from ShabbyTouchpadMac; installed app was left unchanged.\n' >&2
    exit 1
  fi
  for _ in {1..50}; do
    if ! app_is_running; then
      break
    fi
    sleep 0.2
  done
  if app_is_running; then
    printf 'ShabbyTouchpadMac is still running; installed app was left unchanged.\n' >&2
    exit 1
  fi
fi

PREVIOUS_APP=""
if [[ -e "${INSTALLED_APP}" ]]; then
  PREVIOUS_APP="${INSTALL_DIR}/.ShabbyTouchpadMac.app.previous.$$"
  if [[ -e "${PREVIOUS_APP}" ]]; then
    printf 'Previous-app path already exists: %s\n' "${PREVIOUS_APP}" >&2
    exit 1
  fi
  mv "${INSTALLED_APP}" "${PREVIOUS_APP}"
  if ! mv "${STAGING_APP}" "${INSTALLED_APP}"; then
    if mv "${PREVIOUS_APP}" "${INSTALLED_APP}"; then
      printf 'Could not activate the newly built app; restored the previous installation.\n' >&2
    else
      STAGING_APP=""
      printf 'Activation and rollback both failed. Previous app: %s; staged new app: %s\n' "${PREVIOUS_APP}" "${INSTALL_DIR}/.ShabbyTouchpadMac.app.installing.$$" >&2
    fi
    exit 1
  fi
  STAGING_APP=""
else
  mv "${STAGING_APP}" "${INSTALLED_APP}"
  STAGING_APP=""
fi

if ! codesign --verify --deep --strict --verbose=2 "${INSTALLED_APP}"; then
  printf 'Installed app failed signature verification.' >&2
  if [[ -n "${PREVIOUS_APP}" ]]; then
    printf ' Previous app remains at %s\n' "${PREVIOUS_APP}" >&2
  else
    printf '\n' >&2
  fi
  exit 1
fi
if [[ "${WAS_RUNNING}" -eq 1 ]] && ! open "${INSTALLED_APP}"; then
  printf 'New app is installed but could not be reopened.' >&2
  if [[ -n "${PREVIOUS_APP}" ]]; then
    printf ' Previous app remains at %s\n' "${PREVIOUS_APP}" >&2
  else
    printf '\n' >&2
  fi
  exit 1
fi
if [[ -n "${PREVIOUS_APP}" ]] && ! move_to_trash "${PREVIOUS_APP}"; then
  printf 'New app is installed, but previous app could not be moved to Trash: %s\n' "${PREVIOUS_APP}" >&2
fi

printf '\nInstalled Release Mac app: %s\n' "${INSTALLED_APP}"
