#!/bin/sh
# Point the root LaunchDaemon at a new config and start/stop it.
# Installed to /usr/local/libexec/kanata-gui/switch-profile.sh, invoked via
# passwordless sudo (see Resources/kanata-gui.sudoers), so it treats its
# arguments as untrusted.
#
# Kanata is INACTIVE by default (RunAtLoad=false, KeepAlive=false). The
# menu-bar On/Off toggle enables/disables it on demand:
#
#   switch-profile.sh <cfg> <port> [on|off]  # switch config (default: on)
#   switch-profile.sh --disable               # keep config, stop, stay off at boot
#   switch-profile.sh --enable                # keep config, start, start at boot
set -eu
PLIST="/Library/LaunchDaemons/dev.kanata.gui.kanata.plist"
LABEL="dev.kanata.gui.kanata"
LOG_DIR="/Library/Logs/Kanata"
MAX_LOG_BYTES=1048576

MODE="switch"
CFG=""
PORT="10000"
ENABLED="on"

usage() { echo "usage: $0 <cfg> <port> [on|off] | $0 --disable | $0 --enable" >&2; exit 1; }

if [ "${1:-}" = "--disable" ] && [ $# -eq 1 ]; then
  MODE="disable"
elif [ "${1:-}" = "--enable" ] && [ $# -eq 1 ]; then
  MODE="enable"
elif [ $# -eq 2 ] || [ $# -eq 3 ]; then
  MODE="switch"
  CFG="$1"
  PORT="$2"
  ENABLED="${3:-on}"
  case "$ENABLED" in on|off) ;; *) usage;; esac
  case "$CFG" in /*) ;; *) echo "config path must be absolute: $CFG" >&2; exit 1;; esac
  if [ ! -f "$CFG" ]; then echo "config not found: $CFG" >&2; exit 1; fi
  case "$PORT" in ''|*[!0-9]*) echo "invalid port: $PORT" >&2; exit 1;; esac
  if [ "$PORT" -lt 1 ] || [ "$PORT" -gt 65535 ]; then echo "invalid port: $PORT" >&2; exit 1; fi
else
  usage
fi

if [ ! -f "$PLIST" ]; then echo "daemon plist missing: $PLIST" >&2; exit 1; fi

# Keep the logs readable by the menu-bar app, and rotate them while kanata is
# stopped (launchd holds them open while it runs, so rotating then would
# only orphan the file).
prepare_logs() {
  mkdir -p "$LOG_DIR"
  chmod 755 "$LOG_DIR"
  for f in "$LOG_DIR/kanata.out.log" "$LOG_DIR/kanata.err.log"; do
    if [ -f "$f" ] && [ "$(stat -f %z "$f")" -gt "$MAX_LOG_BYTES" ]; then
      mv -f "$f" "$f.1"
    fi
    touch "$f"
    chmod 644 "$f"
  done
}

TMP="$(mktemp /tmp/dev.kanata.gui.kanata.XXXXXX)"
trap 'rm -f "$TMP"' EXIT
if [ "$MODE" = "switch" ]; then
  /usr/bin/python3 - "$PLIST" "$CFG" "$PORT" "$ENABLED" "$TMP" <<'PY'
import plistlib, sys
plist_path, cfg, port, enabled, tmp = sys.argv[1:6]
with open(plist_path, 'rb') as f:
    pl = plistlib.load(f)
args = pl.get('ProgramArguments', [])
bin_ = args[0] if args else '/usr/local/libexec/kanata-gui/kanata'
pl['ProgramArguments'] = [bin_, '-c', cfg, '--port', str(port)]
on = (enabled == 'on')
pl['RunAtLoad'] = on
pl['KeepAlive'] = on
with open(tmp, 'wb') as f:
    plistlib.dump(pl, f)
PY
else
  WANT="$([ "$MODE" = "enable" ] && echo on || echo off)"
  /usr/bin/python3 - "$PLIST" "$WANT" "$TMP" <<'PY'
import plistlib, sys
plist_path, enabled, tmp = sys.argv[1:4]
with open(plist_path, 'rb') as f:
    pl = plistlib.load(f)
on = (enabled == 'on')
pl['RunAtLoad'] = on
pl['KeepAlive'] = on
with open(tmp, 'wb') as f:
    plistlib.dump(pl, f)
PY
fi
# Validate before installing: a broken plist + bootout would leave kanata down.
/usr/bin/plutil -lint "$TMP" >/dev/null
chmod 644 "$TMP"
chown root:wheel "$TMP"
mv "$TMP" "$PLIST"
trap - EXIT
# kickstart -k restarts with the already-loaded config, so it does NOT apply
# ProgramArguments changes. bootout + bootstrap re-reads the plist from disk.
/bin/launchctl bootout "system/$LABEL" 2>/dev/null || true
prepare_logs
case "$MODE" in
  disable)
    echo "kanata disabled (stopped, will not start at boot)"
    ;;
  enable)
    /bin/launchctl bootstrap system "$PLIST"
    echo "kanata enabled (starts now and at boot)"
    ;;
  switch)
    if [ "$ENABLED" = "on" ]; then
      /bin/launchctl bootstrap system "$PLIST"
      echo "kanata daemon now using: $CFG (port $PORT)"
    else
      echo "kanata daemon now using: $CFG (port $PORT), disabled (stopped)"
    fi
    ;;
esac
