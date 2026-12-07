#!/bin/sh
# Point the root LaunchDaemon at a new config and start/stop it.
# Installed to /usr/local/libexec/kanata-gui/switch-profile.sh, invoked via
# passwordless sudo (see Resources/kanata-gui.sudoers), so it treats its
# arguments as untrusted.
#
# kanata never starts at boot: the plist in /Library/LaunchDaemons keeps
# RunAtLoad=false/KeepAlive=false and only records the binary, config and
# port. Turning kanata on loads a copy of it with RunAtLoad/KeepAlive=true
# from $LIBEXEC (launchd keeps it alive while it is loaded); turning it off
# unloads it. After a restart kanata is off until the menu-bar app turns it
# on again (which it does at launch when the user asked for that).
#
#   switch-profile.sh <cfg> <port> [on|off]  # switch config (default: on)
#   switch-profile.sh --disable               # keep config, stop
#   switch-profile.sh --enable                # keep config, start
set -eu
PLIST="/Library/LaunchDaemons/dev.kanata.gui.kanata.plist"
LABEL="dev.kanata.gui.kanata"
# Loaded while kanata is on. Root-owned folder, so nobody else can swap it.
RUNNING_PLIST="/usr/local/libexec/kanata-gui/dev.kanata.gui.kanata.running.plist"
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

# Rewrites $PLIST (config changes) and writes the copy that is loaded while
# kanata is on. Neither starts kanata at boot: nothing loads the copy then.
TMP="$(mktemp /tmp/dev.kanata.gui.kanata.XXXXXX)"
TMP_RUN="$(mktemp /tmp/dev.kanata.gui.kanata.XXXXXX)"
trap 'rm -f "$TMP" "$TMP_RUN"' EXIT
/usr/bin/python3 - "$PLIST" "$MODE" "$CFG" "$PORT" "$TMP" "$TMP_RUN" <<'PY'
import plistlib, sys
plist_path, mode, cfg, port, tmp, tmp_run = sys.argv[1:7]
with open(plist_path, 'rb') as f:
    pl = plistlib.load(f)
if mode == 'switch':
    args = pl.get('ProgramArguments', [])
    bin_ = args[0] if args else '/usr/local/libexec/kanata-gui/kanata'
    pl['ProgramArguments'] = [bin_, '-c', cfg, '--port', str(port)]
pl['RunAtLoad'] = False
pl['KeepAlive'] = False
with open(tmp, 'wb') as f:
    plistlib.dump(pl, f)
pl['RunAtLoad'] = True
pl['KeepAlive'] = True
with open(tmp_run, 'wb') as f:
    plistlib.dump(pl, f)
PY
# Validate before installing: a broken plist + bootout would leave kanata down.
/usr/bin/plutil -lint "$TMP" >/dev/null
/usr/bin/plutil -lint "$TMP_RUN" >/dev/null
chmod 644 "$TMP" "$TMP_RUN"
chown root:wheel "$TMP" "$TMP_RUN"
mv "$TMP" "$PLIST"
trap 'rm -f "$TMP_RUN"' EXIT

START="off"
case "$MODE" in
  enable) START="on" ;;
  switch) START="$ENABLED" ;;
esac

# kickstart -k restarts with the already-loaded config, so it does NOT apply
# ProgramArguments changes. bootout + bootstrap re-reads the plist from disk.
/bin/launchctl bootout "system/$LABEL" 2>/dev/null || true
prepare_logs
if [ "$START" = "on" ]; then
  mv "$TMP_RUN" "$RUNNING_PLIST"
  trap - EXIT
  /bin/launchctl bootstrap system "$RUNNING_PLIST"
else
  rm -f "$RUNNING_PLIST"
fi

case "$MODE" in
  disable) echo "kanata stopped" ;;
  enable) echo "kanata started" ;;
  switch)
    if [ "$START" = "on" ]; then
      echo "kanata daemon now using: $CFG (port $PORT)"
    else
      echo "kanata daemon now using: $CFG (port $PORT), stopped"
    fi
    ;;
esac
