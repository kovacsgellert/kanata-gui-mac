#!/bin/sh
# Remove everything install.sh created (requires root). The Karabiner driver
# and any kanata outside /usr/local/libexec/kanata-gui are left in place;
# profiles in ~/.config/kanata and the app's own settings are not touched.
set -eu
if [ "$(id -u)" -ne 0 ]; then echo "must run as root" >&2; exit 1; fi
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
VHID_PLIST="/Library/LaunchDaemons/org.pqrs.Karabiner-VirtualHIDDevice-Daemon.plist"

/bin/launchctl bootout system/dev.kanata.gui.kanata 2>/dev/null || true
rm -f /Library/LaunchDaemons/dev.kanata.gui.kanata.plist
rm -f /etc/sudoers.d/kanata-gui
rm -rf /usr/local/libexec/kanata-gui
rm -rf /Library/Logs/Kanata
echo "==> removed kanata daemon, sudoers drop-in, helper, root-owned kanata copy and logs"

# The VHID daemon plist is only ours when it is byte-identical to the one we ship.
if [ -f "$VHID_PLIST" ] && cmp -s "$REPO_ROOT/Resources/karabiner-vhid-daemon.plist" "$VHID_PLIST"; then
  /bin/launchctl bootout system/org.pqrs.Karabiner-VirtualHIDDevice-Daemon 2>/dev/null || true
  rm -f "$VHID_PLIST"
  echo "==> removed the Karabiner VHID daemon plist installed by kanata-gui"
fi
echo "DONE. The Karabiner driver was left installed."
