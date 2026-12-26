#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
MAC_CONFIG="${HOME}/Library/Application Support/ShabbyTouchpadMac/receiver.json"
IOS_PLIST="${ROOT}/apps/iOS/ShabbyTouchpad/Generated/PrivateDeployment.plist"
WRITE_MAC=1
WRITE_IOS=1
FORCE=0
ROTATE=0
DEACTIVATE_ID=""

usage() {
  printf '%s\n' \
    "Usage: scripts/provision.sh [--mac-config PATH] [--ios-plist PATH] [--no-mac] [--no-ios]" \
    "                              [--force | --rotate | --deactivate KEY_ID]" \
    "" \
    "Default: generate one random 256-bit PSK and its independent public key identifier" \
    "(32 lowercase hex), then replace the targeted files with that single entry." \
    "  --force                 Overwrite existing targets as a fresh single-key deployment." \
    "  --rotate                Add a fresh key entry to existing targets, retain all explicitly" \
    "                          preset entries, and advertise/preselect the new key on Mac." \
    "                          Build and install the updated phone before retiring the old key." \
    "  --deactivate KEY_ID     Remove one explicit entry from targeted existing configurations;" \
    "                          the remaining enabled entry becomes advertised if necessary." \
    "Targets default to the owner-only Mac receiver JSON and the private iOS plist resource." \
    "Secret material is never printed. --mac-config, --ios-plist, --no-mac and --no-ios" \
    "isolate targets for staging or verification."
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
    --rotate)
      ROTATE=1
      shift
      ;;
    --deactivate)
      [[ $# -ge 2 ]] || { usage >&2; exit 2; }
      DEACTIVATE_ID="$2"
      if [[ ! "$DEACTIVATE_ID" =~ ^[0-9a-f]{32}$ ]]; then
        printf 'Invalid public key id for --deactivate: %s\n' "$DEACTIVATE_ID" >&2
        exit 2
      fi
      shift 2
      ;;
    --deactivate=*)
      DEACTIVATE_ID="${1#*=}"
      if [[ ! "$DEACTIVATE_ID" =~ ^[0-9a-f]{32}$ ]]; then
        printf 'Invalid public key id for --deactivate: %s\n' "$DEACTIVATE_ID" >&2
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

if [[ $WRITE_MAC -eq 0 && $WRITE_IOS -eq 0 ]]; then
  printf 'Nothing to provision: both --no-mac and --no-ios were given.\n' >&2
  exit 2
fi

if [[ $FORCE -eq 1 && ( $ROTATE -eq 1 || -n "$DEACTIVATE_ID" ) ]]; then
  printf '%s\n' '--force cannot be combined with --rotate or --deactivate.' >&2
  exit 2
fi
if [[ $ROTATE -eq 1 && -n "$DEACTIVATE_ID" ]]; then
  printf '%s\n' '--rotate and --deactivate cannot be combined.' >&2
  exit 2
fi
if [[ -n "$DEACTIVATE_ID" && ! "$DEACTIVATE_ID" =~ ^[0-9a-f]{32}$ ]]; then
  printf 'Invalid public key id for --deactivate: %s\n' "$DEACTIVATE_ID" >&2
  exit 2
fi

if [[ $ROTATE -eq 1 || -n "$DEACTIVATE_ID" ]]; then
  if [[ $WRITE_MAC -eq 1 && ! -f "$MAC_CONFIG" ]]; then
    printf 'Mac credential does not exist at %s; initialize it before rotating or deactivating.\n' "$MAC_CONFIG" >&2
    exit 1
  fi
  if [[ $WRITE_IOS -eq 1 && ! -f "$IOS_PLIST" ]]; then
    printf 'iOS private resource does not exist at %s; initialize it before rotating or deactivating.\n' "$IOS_PLIST" >&2
    exit 1
  fi
elif [[ $FORCE -eq 0 ]]; then
  if [[ $WRITE_MAC -eq 1 && -e "$MAC_CONFIG" ]]; then
    printf 'Mac credential already exists at %s; use --rotate to add an entry or --force for a fresh deployment.\n' "$MAC_CONFIG" >&2
    exit 1
  fi
  if [[ $WRITE_IOS -eq 1 && -e "$IOS_PLIST" ]]; then
    printf 'iOS private resource already exists at %s; use --rotate to add an entry or --force for a fresh deployment.\n' "$IOS_PLIST" >&2
    exit 1
  fi
fi

umask 077
KEY_ID=""
PSK_BASE64=""
ACTION="replace"
if [[ $ROTATE -eq 1 ]]; then
  ACTION="rotate"
elif [[ -n "$DEACTIVATE_ID" ]]; then
  ACTION="deactivate"
fi

if [[ "$ACTION" != "deactivate" ]]; then
  KEY_ID="$(openssl rand -hex 16 | tr -d '\r\n')"
  PSK_BASE64="$(openssl rand -base64 32 | tr -d '\r\n')"
  if [[ ! "$KEY_ID" =~ ^[0-9a-f]{32}$ || -z "$PSK_BASE64" ]]; then
    printf 'Failed to generate deployment credentials.\n' >&2
    exit 1
  fi
fi

prepare_target() {
  local kind="$1"
  local source_path="$2"
  local destination_path="$3"
  local temporary_path="${destination_path}.tmp.$$"
  local destination_directory
  destination_directory="$(dirname "$destination_path")"
  mkdir -p "$destination_directory"
  if [[ "$kind" == "mac" ]]; then
    chmod 700 "$destination_directory"
  fi
PROVISION_KEY_ID="$KEY_ID" \
PROVISION_PSK_BASE64="$PSK_BASE64" \
python3 - "$kind" "$ACTION" "$source_path" "$destination_path" "$temporary_path" "$DEACTIVATE_ID" <<'PY'
import base64
import json
import os
import plistlib
import re
import sys

kind, action, source_path, destination_path, temporary_path, deactivate_id = sys.argv[1:]
new_id = os.environ.get("PROVISION_KEY_ID", "")
new_psk = os.environ.get("PROVISION_PSK_BASE64", "")


def fail(message):
    print(message, file=sys.stderr)
    raise SystemExit(1)


def read_document(path):
    try:
        with open(path, "rb") as source:
            if kind == "mac":
                document = json.load(source)
            else:
                document = plistlib.load(source)
    except Exception:
        fail(f"Existing credential target is missing or malformed: {path}")
    if not isinstance(document, dict) or type(document.get("formatVersion")) is not int or document.get("formatVersion") != 1:
        fail(f"Existing credential target has an unsupported format: {path}")
    keys = document.get("keys")
    active = document.get("activeKeyID")
    if not isinstance(keys, dict) or not keys or not isinstance(active, str) or active not in keys:
        fail(f"Existing credential target is missing enabled entries: {path}")
    for key_id, key_value in keys.items():
        if not isinstance(key_id, str) or re.fullmatch(r"[0-9a-f]{32}", key_id) is None:
            fail(f"Existing credential target has an invalid public key id: {path}")
        if not isinstance(key_value, str) or not key_value:
            fail(f"Existing credential target has an invalid credential entry: {path}")
        try:
            decoded_key = base64.b64decode(key_value, validate=True)
        except Exception:
            fail(f"Existing credential target has an invalid credential entry: {path}")
        if len(decoded_key) != 32:
            fail(f"Existing credential target has an invalid credential entry: {path}")
    return {"formatVersion": 1, "activeKeyID": active, "keys": dict(keys)}


try:
    if action == "replace":
        if re.fullmatch(r"[0-9a-f]{32}", new_id) is None or not new_psk:
            fail("Missing generated credential material.")
        document = {"formatVersion": 1, "activeKeyID": new_id, "keys": {new_id: new_psk}}
    elif action == "rotate":
        document = read_document(source_path)
        if re.fullmatch(r"[0-9a-f]{32}", new_id) is None or not new_psk:
            fail("Missing generated credential material.")
        if new_id in document["keys"]:
            fail("Generated public key id collided with an existing entry; retry.")
        document["keys"][new_id] = new_psk
        document["activeKeyID"] = new_id
    elif action == "deactivate":
        document = read_document(source_path)
        if deactivate_id not in document["keys"]:
            fail(f"Public key id is not an explicit entry in {source_path}: {deactivate_id}")
        if len(document["keys"]) == 1:
            fail("Refusing to remove the only credential entry; use --force for a fresh single-key deployment.")
        del document["keys"][deactivate_id]
        if document["activeKeyID"] == deactivate_id:
            document["activeKeyID"] = sorted(document["keys"])[0]
    else:
        fail("Unsupported credential operation.")
    if kind == "mac":
        encoded = (json.dumps(document, sort_keys=True, separators=(",", ":")) + "\n").encode("utf-8")
    else:
        encoded = plistlib.dumps(document, fmt=plistlib.FMT_XML, sort_keys=True)
    with open(temporary_path, "wb") as destination:
        destination.write(encoded)
except SystemExit:
    raise
except Exception:
    fail(f"Failed to prepare credential target: {destination_path}")
PY
  chmod 600 "$temporary_path"
}

TMP_MAC=""
TMP_IOS=""
if [[ $WRITE_MAC -eq 1 ]]; then
  TMP_MAC="${MAC_CONFIG}.tmp.$$"
  prepare_target "mac" "$MAC_CONFIG" "$MAC_CONFIG"
fi
if [[ $WRITE_IOS -eq 1 ]]; then
  TMP_IOS="${IOS_PLIST}.tmp.$$"
  prepare_target "ios" "$IOS_PLIST" "$IOS_PLIST"
fi
if [[ -n "$TMP_MAC" ]]; then
  mv -f "$TMP_MAC" "$MAC_CONFIG"
fi
if [[ -n "$TMP_IOS" ]]; then
  mv -f "$TMP_IOS" "$IOS_PLIST"
fi

case "$ACTION" in
  replace)
    printf 'Generated public key id: %s\n' "$KEY_ID"
    if [[ $WRITE_MAC -eq 1 ]]; then
      printf 'Installed Mac receiver credential: %s (mode 600)\n' "$MAC_CONFIG"
    fi
    if [[ $WRITE_IOS -eq 1 ]]; then
      printf 'Installed iOS private resource: %s (mode 600)\n' "$IOS_PLIST"
    fi
    printf 'The PSK was written only to the owner-only destinations above and was not printed.\n'
    ;;
  rotate)
    printf 'Generated new public key id: %s\n' "$KEY_ID"
    if [[ $WRITE_MAC -eq 1 ]]; then
      printf 'Updated Mac receiver credential: %s (mode 600; previous entries retained)\n' "$MAC_CONFIG"
    fi
    if [[ $WRITE_IOS -eq 1 ]]; then
      printf 'Updated iOS private resource: %s (mode 600; previous presets retained)\n' "$IOS_PLIST"
    fi
    printf 'The PSK was written only to the owner-only destinations above and was not printed.\n'
    ;;
  deactivate)
    printf 'Deactivated public key id: %s\n' "$DEACTIVATE_ID"
    if [[ $WRITE_MAC -eq 1 ]]; then
      printf 'Updated Mac receiver credential: %s (mode 600)\n' "$MAC_CONFIG"
    fi
    if [[ $WRITE_IOS -eq 1 ]]; then
      printf 'Updated iOS private resource: %s (mode 600)\n' "$IOS_PLIST"
    fi
    printf 'Existing installed clients retain their own bundles; update them explicitly before retiring a key.\n'
    ;;
esac
