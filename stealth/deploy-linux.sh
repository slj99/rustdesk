#!/usr/bin/env bash
# First authorization + background activation for a stealth (隐密) Linux / macOS host.
# After this the machine never shows a window, tray icon or logo again.
#
#   sudo bash stealth/deploy-linux.sh -p S3cret-pw
#   sudo bash stealth/deploy-linux.sh -p S3cret-pw -i 123456789 -s rustdesk.example.com -k <pubkey>
#   sudo bash stealth/deploy-linux.sh -P                        # only print status + id
#   sudo bash stealth/deploy-linux.sh -p <pw> -a DeskRelay      # a build renamed at build time
set -euo pipefail

# The build's identity: what `HOSTCORE_STEALTH_APP_NAME` was set to. The boot service,
# the desktop/autostart entries and the config directory all carry that name
# (stealth/README.md §2.1), while the executable on disk may still be called `rustdesk`
# (flutter's CMake `BINARY_NAME`), hence the separate -b.
APP=rustdesk
BIN=""
PASSWORD=""
ID=""
SERVER=""
KEY=""
API=""
RELAY=""
PRINT_ONLY=0

while getopts "p:i:s:k:A:R:a:b:P" opt; do
  case "$opt" in
    p) PASSWORD="$OPTARG" ;;
    i) ID="$OPTARG" ;;
    s) SERVER="$OPTARG" ;;
    k) KEY="$OPTARG" ;;          # public key of the self-hosted server
    A) API="$OPTARG" ;;
    R) RELAY="$OPTARG" ;;
    a) APP="$OPTARG" ;;          # identity of this build (service / config names)
    b) BIN="$OPTARG" ;;          # explicit path to the executable
    P) PRINT_ONLY=1 ;;
    *) echo "usage: $0 -p <password> [-i <id>] [-s <server> [-k <key>] [-A <api>] [-R <relay>]] [-a <app name>] [-b <exe path>] [-P]"; exit 1 ;;
  esac
done

if [ "$(id -u)" != "0" ]; then echo "run as root (sudo)"; exit 1; fi

if [ -z "$BIN" ]; then
  # the identity first, upstream's name as the fallback: a renamed build still installs
  # its executable under whatever the toolchain produced, the package decides that
  for cand in "$APP" rustdesk "/opt/$APP/$APP" "/usr/bin/$APP" "/opt/rustdesk/rustdesk" "/usr/bin/rustdesk"; do
    found="$(command -v "$cand" 2>/dev/null || true)"
    if [ -n "$found" ]; then BIN="$found"; break; fi
    if [ -x "$cand" ]; then BIN="$cand"; break; fi
  done
fi
RD="$BIN"
[ -n "$RD" ] && [ -x "$RD" ] || { echo "no executable found for '$APP', pass -b <path>"; exit 1; }

if [ "$PRINT_ONLY" = "1" ]; then
  "$RD" --stealth status
  "$RD" --stealth guard status
  "$RD" --get-id
  exit 0
fi

[ -n "$PASSWORD" ] || { echo "-p <permanent password> is required"; exit 1; }

# 1. boot-time service
case "$(uname -s)" in
  Linux)
    systemctl enable "$APP" >/dev/null 2>&1 || "$RD" --install-service
    systemctl start "$APP" >/dev/null 2>&1 || true
    ;;
  Darwin)
    # macOS: LaunchDaemon (RunAtLoad/KeepAlive) + LaunchAgent for the user session
    "$RD" --install-service
    ;;
esac

# 2. optional self-hosted server / fixed id
#    (`-` keeps the current value; a build baked with HOSTCORE_STEALTH_SERVER
#     already has these and re-asserts them on every start)
if [ -n "$SERVER$KEY$API$RELAY" ]; then
  skip() { if [ -n "$1" ]; then printf '%s' "$1"; else printf '%s' '-'; fi; }
  "$RD" --stealth server "$(skip "$SERVER")" "$(skip "$KEY")" "$(skip "$API")" "$(skip "$RELAY")"
  [ -n "$KEY" ] || echo "WARNING: no -k <public key>, the relay handshake may fail"
fi
[ -n "$ID" ] && "$RD" --set-id "$ID"

# 3. password-only access + permanent password + authorized marker.
#    This is also the moment the watchdogs are armed: an authorized machine starts two
#    processes that watch each other (stealth/README.md §2.2).
"$RD" --stealth authorize --password "$PASSWORD"

echo '=== stealth state ==='
"$RD" --stealth status
echo '=== watchdogs ==='
"$RD" --stealth guard status
echo '=== id (give this to the controller) ==='
"$RD" --get-id
