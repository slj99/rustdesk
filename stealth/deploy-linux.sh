#!/usr/bin/env bash
# First authorization + background activation for a stealth (隐密) Linux / macOS host.
# After this the machine never shows a window, tray icon or logo again.
#
#   sudo bash stealth/deploy-linux.sh -p S3cret-pw
#   sudo bash stealth/deploy-linux.sh -p S3cret-pw -i 123456789 -s rustdesk.example.com -k <pubkey>
#   sudo bash stealth/deploy-linux.sh -P                     # only print status + id
set -euo pipefail

APP=rustdesk
PASSWORD=""
ID=""
SERVER=""
KEY=""
API=""
RELAY=""
PRINT_ONLY=0

while getopts "p:i:s:k:A:R:a:P" opt; do
  case "$opt" in
    p) PASSWORD="$OPTARG" ;;
    i) ID="$OPTARG" ;;
    s) SERVER="$OPTARG" ;;
    k) KEY="$OPTARG" ;;          # public key of the self-hosted server
    A) API="$OPTARG" ;;
    R) RELAY="$OPTARG" ;;
    a) APP="$OPTARG" ;;          # custom client / renamed binary
    P) PRINT_ONLY=1 ;;
    *) echo "usage: $0 -p <password> [-i <id>] [-s <server> [-k <key>] [-A <api>] [-R <relay>]] [-a <app name>] [-P]"; exit 1 ;;
  esac
done

if [ "$(id -u)" != "0" ]; then echo "run as root (sudo)"; exit 1; fi

RD="$APP"
command -v "$RD" >/dev/null 2>&1 || RD="/opt/$APP/$APP"
[ -x "$RD" ] || { echo "$APP not found, pass -a <path>"; exit 1; }

if [ "$PRINT_ONLY" = "1" ]; then
  "$RD" --stealth status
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
#    (`-` keeps the current value; a build baked with RUSTDESK_STEALTH_SERVER
#     already has these and re-asserts them on every start)
if [ -n "$SERVER$KEY$API$RELAY" ]; then
  skip() { if [ -n "$1" ]; then printf '%s' "$1"; else printf '%s' '-'; fi; }
  "$RD" --stealth server "$(skip "$SERVER")" "$(skip "$KEY")" "$(skip "$API")" "$(skip "$RELAY")"
  [ -n "$KEY" ] || echo "WARNING: no -k <public key>, the relay handshake may fail"
fi
[ -n "$ID" ] && "$RD" --set-id "$ID"

# 3. password-only access + permanent password + authorized marker
"$RD" --stealth authorize --password "$PASSWORD"

echo '=== stealth state ==='
"$RD" --stealth status
echo '=== id (give this to the controller) ==='
"$RD" --get-id
