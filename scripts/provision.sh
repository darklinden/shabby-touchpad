#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
MAC_CONFIG="${HOME}/Library/Application Support/ShabbyTouchpadMac/receiver.json"
IOS_PLIST="${ROOT}/apps/iOS/ShabbyTouchpad/Generated/PrivateDeployment.plist"
WRITE_MAC=1
WRITE_IOS=1
FORCE=0

usage() {
  printf '%s\n' \
    "Usage: scripts/provision.sh [--mac-config PATH] [--ios-plist PATH] [--no-mac] [--no-ios] [--force]" \
    "" \
    "Generates one random 256-bit PSK and an independent public key identifier (32 lowercase hex)." \
    "Writes an owner-only JSON credential file for the Mac receiver and a private plist resource" \
    "for the iOS app. Neither destination is committed to Git. Secret material is never printed." \
    "Existing destinations are preserved unless --force is given; --force rotates the deployment" \
    "and invalidates previously installed clients."
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --mac-config)
      [[ $# -ge 2 ]] || { usage >&2; exit 2; }
      MAC_CONFIG="$2"
      shift 2
      ;;
    --ios-plist)
      [[ $# -ge 2 ]] || { usage >&2; exit 2; }
      IOS_PLIST="$2"
      shift 2
      ;;
    --no-mac)
      WRITE_MAC=0
      shift
      ;;
    --no-ios)
      WRITE_IOS=0
      shift
      ;;
    --force)
      FORCE=1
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

if [[ $WRITE_MAC -eq 0 && $WRITE_IOS -eq 0 ]]; then
  printf 'Nothing to provision: both --no-mac and --no-ios were given.\n' >&2
  exit 2
fi

if [[ $FORCE -eq 0 ]]; then
  if [[ $WRITE_MAC -eq 1 && -e "$MAC_CONFIG" ]]; then
    printf 'Mac credential already exists at %s; use --force to rotate.\n' "$MAC_CONFIG" >&2
    exit 1
  fi
  if [[ $WRITE_IOS -eq 1 && -e "$IOS_PLIST" ]]; then
    printf 'iOS private resource already exists at %s; use --force to rotate.\n' "$IOS_PLIST" >&2
    exit 1
  fi
fi

umask 077
KEY_ID="$(openssl rand -hex 16 | tr -d '\r\n')"
PSK_BASE64="$(openssl rand -base64 32 | tr -d '\r\n')"
if [[ ! "$KEY_ID" =~ ^[0-9a-f]{32}$ || -z "$PSK_BASE64" ]]; then
  printf 'Failed to generate deployment credentials.\n' >&2
  exit 1
fi

if [[ $WRITE_MAC -eq 1 ]]; then
  MAC_DIR="$(dirname "$MAC_CONFIG")"
  mkdir -p "$MAC_DIR"
  chmod 700 "$MAC_DIR"
  TMP_MAC="${MAC_CONFIG}.tmp.$$"
  printf '{"formatVersion":1,"activeKeyID":"%s","keys":{"%s":"%s"}}\n' "$KEY_ID" "$KEY_ID" "$PSK_BASE64" > "$TMP_MAC"
  chmod 600 "$TMP_MAC"
  mv -f "$TMP_MAC" "$MAC_CONFIG"
fi

if [[ $WRITE_IOS -eq 1 ]]; then
  IOS_DIR="$(dirname "$IOS_PLIST")"
  mkdir -p "$IOS_DIR"
  TMP_IOS="${IOS_PLIST}.tmp.$$"
  printf '%s\n' \
    '<?xml version="1.0" encoding="UTF-8"?>' \
    '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">' \
    '<plist version="1.0">' \
    '<dict>' \
    '	<key>formatVersion</key>' \
    '	<integer>1</integer>' \
    '	<key>activeKeyID</key>' \
    "	<string>${KEY_ID}</string>" \
    '	<key>keys</key>' \
    '	<dict>' \
    "		<key>${KEY_ID}</key>" \
    "		<string>${PSK_BASE64}</string>" \
    '	</dict>' \
    '</dict>' \
    '</plist>' > "$TMP_IOS"
  chmod 600 "$TMP_IOS"
  mv -f "$TMP_IOS" "$IOS_PLIST"
fi

printf 'Generated public key id: %s\n' "$KEY_ID"
if [[ $WRITE_MAC -eq 1 ]]; then
  printf 'Installed Mac receiver credential: %s (mode 600)\n' "$MAC_CONFIG"
fi
if [[ $WRITE_IOS -eq 1 ]]; then
  printf 'Installed iOS private resource: %s (mode 600)\n' "$IOS_PLIST"
fi
printf 'The PSK was written only to the owner-only destinations above and was not printed.\n'
