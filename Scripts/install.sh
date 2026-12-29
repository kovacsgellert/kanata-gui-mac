#!/bin/sh
# One-time privileged installer for kanata-gui-mac.
#
# Safe to re-run: an installed Karabiner driver is left alone unless it is too
# old for the requested kanata, existing profiles are kept, the sudoers drop-in
# is only replaced after a backup, and an existing daemon config (active
# profile, port, on/off) is preserved.
#
# kanata runs as root, so the daemon must never run a binary the user can
# write to (e.g. Homebrew's /opt/homebrew/bin/kanata): any process running as
# the user could swap it and get root on the next start. The installer
# therefore keeps its own root-owned copy in /usr/local/libexec/kanata-gui/.
# Input Monitoring / Accessibility are granted per binary path, so they have
# to be granted to that copy once.
#
# Run as root (the app invokes it via osascript "with administrator
# privileges", so the admin password is asked exactly once):
#   sudo ./Scripts/install.sh [--kanata-version v1.13.0] [--driver-version v8.0.0]
set -eu

# Keep in sync with KanataVersions in Sources/KanataGUI/Models.swift.
KANATA_VERSION="v1.13.0"
DRIVER_VERSION="v8.0.0"
while [ $# -gt 0 ]; do
  case "$1" in
    --kanata-version) KANATA_VERSION="${2:?missing value for --kanata-version}"; shift 2;;
    --driver-version) DRIVER_VERSION="${2:?missing value for --driver-version}"; shift 2;;
    --no-brew) shift;; # accepted for compatibility; Homebrew is no longer used
    *) echo "unknown arg: $1" >&2; exit 1;;
  esac
done

valid_version() {
  printf '%s\n' "$1" | grep -Eq '^v[0-9]+\.[0-9]+\.[0-9]+(-[A-Za-z0-9.]+)?$'
}
for v in "$KANATA_VERSION" "$DRIVER_VERSION"; do
  if ! valid_version "$v"; then echo "ERROR: invalid version '$v' (expected e.g. v1.13.0)" >&2; exit 1; fi
done

split_ver() { # "v1.12.0" -> "1 12 0"
  v="${1#v}"; v="${v#V}"
  major="${v%%.*}"; rest="${v#*.}"
  minor="${rest%%.*}"; patch="${rest#*.}"; patch="${patch%%[^0-9]*}"
  echo "${major:-0} ${minor:-0} ${patch:-0}"
}

# Check the kanata/driver version pairing. kanata >= 1.13 speaks driver
# protocol 7 (driver v8 and v9); older kanata speaks protocol 5 (driver v6).
# A mismatch installs cleanly but kanata can never connect -> fail fast.
# shellcheck disable=SC2046
set -- $(split_ver "$KANATA_VERSION"); KMAJ="$1"; KMIN="$2"
# shellcheck disable=SC2046
set -- $(split_ver "$DRIVER_VERSION"); DMAJ="$1"
if [ "$KMAJ" -gt 1 ] || { [ "$KMAJ" -eq 1 ] && [ "$KMIN" -ge 13 ]; }; then
  NEED_MIN=8; NEED_MAX=9; NEED="v8.x or v9.x"
else
  NEED_MIN=6; NEED_MAX=6; NEED="v6.x"
fi
if [ "$DMAJ" -lt "$NEED_MIN" ] || [ "$DMAJ" -gt "$NEED_MAX" ]; then
  echo "ERROR: kanata $KANATA_VERSION requires Karabiner driver $NEED," >&2
  echo "but driver $DRIVER_VERSION was requested. Pass a matching pair, e.g." >&2
  echo "  --kanata-version v1.13.0 --driver-version v8.0.0" >&2
  exit 1
fi

if [ "$(id -u)" -ne 0 ]; then echo "must run as root" >&2; exit 1; fi

# The user who will own app files. osascript "with administrator privileges"
# runs as root WITHOUT SUDO_USER, so prefer the console owner.
CONSOLE_USER="$(stat -f %Su /dev/console 2>/dev/null || true)"
if [ -z "$CONSOLE_USER" ] || [ "$CONSOLE_USER" = "root" ]; then
  CONSOLE_USER="${SUDO_USER:-${USER:-root}}"
fi
CONSOLE_HOME="$(/usr/bin/dscl . -read "/Users/$CONSOLE_USER" NFSHomeDirectory 2>/dev/null | sed -n 's/^NFSHomeDirectory: //p')"
[ -n "$CONSOLE_HOME" ] || CONSOLE_HOME="/Users/$CONSOLE_USER"

case "$(uname -m)" in
  arm64|aarch64) KARCH="arm64";;
  *) KARCH="x64";;
esac

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
APP_SUPPORT="$CONSOLE_HOME/Library/Application Support/kanata-gui"
PROFILES="$APP_SUPPORT/profiles"
CONFIG_DIR="$CONSOLE_HOME/.config/kanata"
LIBEXEC="/usr/local/libexec/kanata-gui"
KANATA_BIN="$LIBEXEC/kanata"
LABEL="dev.kanata.gui.kanata"
PLIST_DST="/Library/LaunchDaemons/$LABEL.plist"
LOG_DIR="/Library/Logs/Kanata"
SUDOERS_SRC="$REPO_ROOT/Resources/kanata-gui.sudoers"
SUDOERS_DST="/etc/sudoers.d/kanata-gui"
VHID_MANAGER="/Applications/.Karabiner-VirtualHIDDevice-Manager.app"
VHID_EXT="org.pqrs.Karabiner-DriverKit-VirtualHIDDevice"
VHID_DIR="/Library/Application Support/org.pqrs/Karabiner-DriverKit-VirtualHIDDevice"
VHID_DAEMON_APP="$VHID_DIR/Applications/Karabiner-VirtualHIDDevice-Daemon.app"
VHID_PLIST="/Library/LaunchDaemons/org.pqrs.Karabiner-VirtualHIDDevice-Daemon.plist"
KE_APP="/Applications/Karabiner-Elements.app"
KE_VHID_SERVICE="system/org.pqrs.service.daemon.Karabiner-VirtualHIDDevice-Daemon"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

echo "==> kanata-gui-mac installer (kanata $KANATA_VERSION, driver $DRIVER_VERSION, arch $KARCH, user $CONSOLE_USER)"

karabiner_elements_present() {
  [ -d "$KE_APP" ] || /bin/launchctl print "$KE_VHID_SERVICE" >/dev/null 2>&1
}

# Version of an already-installed driver, from its daemon bundle (present for
# both the standalone pkg and Karabiner-Elements), else the pkg receipt.
# Empty when no driver is installed.
installed_driver_version() {
  v=""
  # PlistBuddy prints "File Doesn't Exist" on stdout, so only ask when it exists.
  if [ -f "$VHID_DAEMON_APP/Contents/Info.plist" ]; then
    v="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' \
      "$VHID_DAEMON_APP/Contents/Info.plist" 2>/dev/null || true)"
  fi
  if [ -z "$v" ]; then
    v="$(/usr/sbin/pkgutil --pkg-info "$VHID_EXT" 2>/dev/null | sed -n 's/^version: //p')"
  fi
  echo "$v"
}

# 0. The same check against an already-installed driver, before changing
# anything. A standalone driver that is too old is upgraded in place (step 2).
# Karabiner-Elements manages its own copy, and macOS packages are not meant to
# downgrade, so those cases need the user.
HAVE_DRIVER="$(installed_driver_version)"
UPGRADE_DRIVER="no"
if [ -n "$HAVE_DRIVER" ]; then
  # shellcheck disable=SC2046
  set -- $(split_ver "$HAVE_DRIVER"); HMAJ="$1"
  if [ "$HMAJ" -lt "$NEED_MIN" ] || [ "$HMAJ" -gt "$NEED_MAX" ]; then
    if [ "$HMAJ" -lt "$NEED_MIN" ] && ! karabiner_elements_present; then
      UPGRADE_DRIVER="yes"
    else
      echo "ERROR: Karabiner driver v$HAVE_DRIVER is installed, but kanata $KANATA_VERSION" >&2
      echo "requires driver $NEED; kanata would never connect to it." >&2
      if [ "$HMAJ" -lt "$NEED_MIN" ]; then
        echo "That driver ships with Karabiner-Elements: update Karabiner-Elements, then re-run." >&2
      elif karabiner_elements_present; then
        echo "That driver ships with Karabiner-Elements. Install a newer kanata, or uninstall" >&2
        echo "Karabiner-Elements, reboot, then re-run." >&2
      else
        echo "Install a newer kanata, or remove the driver, reboot, then re-run:" >&2
        echo "  bash '$VHID_DIR/scripts/uninstall/deactivate_driver.sh'" >&2
        echo "  sudo bash '$VHID_DIR/scripts/uninstall/remove_files.sh'" >&2
      fi
      exit 1
    fi
  fi
fi

# Does "kanata --version" report the requested version? "v1.12.0" matches
# "kanata 1.12.0".
kanata_version_matches() {
  want="${KANATA_VERSION#v}"
  have="$("$1" --version 2>/dev/null | head -1 || true)"
  case "$have" in *" $want"|*" $want "*) return 0;; *) return 1;; esac
}

# Make a directory root-owned and writable by root only, so nothing running as
# the user can swap what root later executes from it.
secure_dir() {
  mkdir -p "$1"
  chown root:wheel "$1"
  chmod 755 "$1"
}

# Install $1 as the root-owned kanata binary (atomic: copy, then rename).
install_kanata_binary() {
  cp -X "$1" "$KANATA_BIN.new"
  chown root:wheel "$KANATA_BIN.new"
  chmod 755 "$KANATA_BIN.new"
  mv -f "$KANATA_BIN.new" "$KANATA_BIN"
}

# A kanata of the requested version that is already on disk (e.g. Homebrew's),
# so the installer can copy it instead of downloading.
find_matching_kanata() {
  for c in /opt/homebrew/bin/kanata /usr/local/bin/kanata "$CONSOLE_HOME/bin/kanata"; do
    if [ -x "$c" ] && kanata_version_matches "$c"; then echo "$c"; return 0; fi
  done
  return 1
}

# Sets DL_BIN to the downloaded binary.
download_kanata_release() {
  echo "==> downloading kanata $KANATA_VERSION"
  # Asset names changed across releases; try the current scheme, then the old one.
  NEW_URL="https://github.com/jtroo/kanata/releases/download/$KANATA_VERSION/macos-binaries-${KARCH}.zip"
  OLD_URL="https://github.com/jtroo/kanata/releases/download/$KANATA_VERSION/kanata-macos-binaries-${KARCH}-${KANATA_VERSION}.zip"
  if ! /usr/bin/curl -fL --max-time 120 -o "$WORK/kanata.zip" "$NEW_URL"; then
    echo "    (new asset name not found, trying legacy name…)"
    /usr/bin/curl -fL --max-time 120 -o "$WORK/kanata.zip" "$OLD_URL"
  fi
  /usr/bin/unzip -o -q "$WORK/kanata.zip" -d "$WORK/kb"
  # Prefer the exact non-cmd variant (matches kanata's own docs); the zips
  # also contain a cmd_allowed sibling which we must NOT pick by accident.
  if [ -f "$WORK/kb/kanata_macos_${KARCH}" ]; then
    DL_BIN="$WORK/kb/kanata_macos_${KARCH}"
  else
    DL_BIN="$(find "$WORK/kb" -maxdepth 2 -type f -name 'kanata_macos*' ! -name '*cmd_allowed*' | head -1)"
  fi
  if [ -z "${DL_BIN:-}" ] || [ ! -f "$DL_BIN" ]; then
    echo "ERROR: no kanata binary found in $KANATA_VERSION asset" >&2; exit 1
  fi
  chmod +x "$DL_BIN"
}

# Downloads the driver pkg to $WORK/driver.pkg.
download_driver() {
  echo "==> downloading Karabiner-DriverKit-VirtualHIDDevice $DRIVER_VERSION"
  # Release tags carry a "v" prefix, the pkg file names do not.
  /usr/bin/curl -fL --max-time 180 -o "$WORK/driver.pkg" \
    "https://github.com/pqrs-org/Karabiner-DriverKit-VirtualHIDDevice/releases/download/$DRIVER_VERSION/Karabiner-DriverKit-VirtualHIDDevice-${DRIVER_VERSION#v}.pkg"
}

# kanata and the driver have to change together, so fetch the driver before
# touching kanata: a failed download then leaves the working pair in place.
if [ "$UPGRADE_DRIVER" = "yes" ]; then download_driver; fi

# Whether to turn kanata back on at the end (step 6).
WAS_ON="off"
if /bin/launchctl print "system/$LABEL" 2>/dev/null | grep -q '^	state = running'; then
  WAS_ON="on"
fi

# 1. kanata binary: a root-owned copy in $LIBEXEC. Replacing it invalidates
# its Input Monitoring / Accessibility grants, so an existing copy of the
# right version is never touched.
secure_dir /usr/local/libexec
secure_dir "$LIBEXEC"
if [ -x "$KANATA_BIN" ] && kanata_version_matches "$KANATA_BIN"; then
  echo "==> keeping existing kanata at $KANATA_BIN ($("$KANATA_BIN" --version 2>/dev/null | head -1))"
  # Repair ownership in case an older install left it writable.
  chown root:wheel "$KANATA_BIN"; chmod 755 "$KANATA_BIN"
else
  if [ -e "$KANATA_BIN" ]; then
    echo "==> replacing $KANATA_BIN ($("$KANATA_BIN" --version 2>/dev/null | head -1 || echo unknown)) with $KANATA_VERSION"
  fi
  if SRC="$(find_matching_kanata)"; then
    echo "==> copying kanata $KANATA_VERSION from $SRC"
  else
    download_kanata_release
    SRC="$DL_BIN"
  fi
  install_kanata_binary "$SRC"
  echo "==> installed $KANATA_BIN ($("$KANATA_BIN" --version 2>/dev/null | head -1))"
  echo "NOTE: grant Input Monitoring and Accessibility to $KANATA_BIN (System Settings > Privacy & Security)."
  # Adds the binary to the Privacy & Security lists, so it only needs toggling on.
  "$KANATA_BIN" --macos-request-permissions >/dev/null 2>&1 || true
fi

# 2. Karabiner driver -- left alone when a matching one is present, upgraded
# when a standalone one is too old for this kanata (both decided in step 0).
# There is no Homebrew formula for the standalone
# Karabiner-DriverKit-VirtualHIDDevice pkg, so it is fetched from GitHub
# releases below; an existing Karabiner-Elements install (which bundles and
# manages the same driver) also satisfies this.
if [ "$UPGRADE_DRIVER" = "yes" ]; then
  echo "==> upgrading Karabiner driver v$HAVE_DRIVER to $DRIVER_VERSION (needed by kanata $KANATA_VERSION)"
  # Release the keyboard first: kanata must not hold it while its driver goes
  # away. Step 6 turns it back on.
  if [ "$WAS_ON" = "on" ]; then /bin/launchctl bootout "system/$LABEL" 2>/dev/null || true; fi
  /usr/sbin/installer -pkg "$WORK/driver.pkg" -target /
  # The driver extension has been the same 1.8.0 since driver v6, so this
  # normally changes nothing and the approval in System Settings stays valid.
  "$VHID_MANAGER/Contents/MacOS/Karabiner-VirtualHIDDevice-Manager" activate || true
  # Make sure the new daemon is the one running (no-op unless it is loaded).
  /bin/launchctl kickstart -k "system/org.pqrs.Karabiner-VirtualHIDDevice-Daemon" 2>/dev/null || true
elif [ -n "$HAVE_DRIVER" ]; then
  echo "==> keeping existing Karabiner driver v$HAVE_DRIVER (matches kanata $KANATA_VERSION)"
elif [ -d "$VHID_MANAGER" ] || [ -d "$KE_APP" ]; then
  echo "==> keeping existing Karabiner driver (standalone manager or Karabiner-Elements present; not touching it)"
  echo "    (version unknown; ensure it is $NEED to match kanata $KANATA_VERSION)"
else
  download_driver
  /usr/sbin/installer -pkg "$WORK/driver.pkg" -target /
  echo "NOTE: approve the driver in System Settings > General > Login Items & Extensions > Driver Extensions."
fi
if [ -d "$KE_APP" ]; then
  echo "WARNING: Karabiner-Elements is installed. Its Karabiner-Core-Service grabs the" >&2
  echo "keyboard too and conflicts with kanata; quit or uninstall it before turning kanata On." >&2
fi
if command -v systemextensionsctl >/dev/null 2>&1 \
  && systemextensionsctl list 2>/dev/null | grep -q "$VHID_EXT.*activated.*enabled"; then
  echo "==> driver system extension already activated, skipping forceActivate"
elif [ -x "$VHID_MANAGER/Contents/MacOS/Karabiner-VirtualHIDDevice-Manager" ]; then
  "$VHID_MANAGER/Contents/MacOS/Karabiner-VirtualHIDDevice-Manager" forceActivate || true
else
  echo "==> standalone VHID manager absent (Karabiner-Elements manages the driver); skipping forceActivate"
fi
# Persist the VHID daemon at boot (standalone-driver case only). When
# Karabiner-Elements already runs the daemon, a second copy would fight it
# over the same socket, so skip ours and remove one a previous run left
# behind (only if it is unmodified). Never overwrite an existing plist.
if karabiner_elements_present; then
  if [ -f "$VHID_PLIST" ] && cmp -s "$REPO_ROOT/Resources/karabiner-vhid-daemon.plist" "$VHID_PLIST"; then
    /bin/launchctl bootout "system/org.pqrs.Karabiner-VirtualHIDDevice-Daemon" 2>/dev/null || true
    rm -f "$VHID_PLIST"
    echo "==> removed duplicate VHID daemon plist (Karabiner-Elements runs the daemon)"
    # Both daemons share one socket and ours bound it last: stopping ours
    # leaves a dead socket, and kanata gets "connect_failed asio.system:61"
    # until Karabiner-Elements' daemon re-creates it on restart.
    if /bin/launchctl kickstart -k "$KE_VHID_SERVICE" 2>/dev/null; then
      echo "==> restarted Karabiner-Elements' VHID daemon"
    else
      echo "WARNING: could not restart $KE_VHID_SERVICE; reboot if kanata cannot reach the driver" >&2
    fi
  else
    echo "==> Karabiner-Elements runs the VHID daemon, not installing our own"
  fi
elif [ ! -f "$VHID_PLIST" ]; then
  cp -X "$REPO_ROOT/Resources/karabiner-vhid-daemon.plist" "$VHID_PLIST"
  chown root:wheel "$VHID_PLIST"
  chmod 644 "$VHID_PLIST"
  /bin/launchctl bootstrap system "$VHID_PLIST" || true
else
  echo "==> VHID daemon plist already installed, leaving it alone"
  # Older installers cp'd it with the app bundle's quarantine xattr, which
  # makes launchd refuse it ("error = 155"); clearing it is always safe.
  xattr -d com.apple.quarantine "$VHID_PLIST" 2>/dev/null || true
fi

# 3. App dirs + starter profile, only when the user has no .kbd anywhere yet
# (neither imported nor in ~/.config/kanata).
sudo -u "$CONSOLE_USER" mkdir -p "$PROFILES"
first_kbd() { # first *.kbd directly in, or one level below, each given dir
  for d in "$@"; do
    for f in "$d"/*.kbd "$d"/*/*.kbd; do
      [ -f "$f" ] && { echo "$f"; return 0; }
    done
  done
  return 1
}
if [ -f "$CONFIG_DIR/kanata.kbd" ]; then
  FIRST_CFG="$CONFIG_DIR/kanata.kbd" # kanata's own default config location
elif FIRST_CFG="$(first_kbd "$CONFIG_DIR" "$PROFILES")"; then
  :
else
  cp -X "$REPO_ROOT/Resources/sample.kbd" "$PROFILES/starter.kbd"
  chown "$CONSOLE_USER" "$PROFILES/starter.kbd"
  FIRST_CFG="$PROFILES/starter.kbd"
  echo "==> no .kbd profiles found, installed a starter profile"
fi

# 4. Helper script + sudoers. Back up a differing sudoers drop-in first
# (sudoers ignores file names containing a dot, so backups stay inert).
install -m 755 -o root -g wheel "$SCRIPT_DIR/switch-profile.sh" "$LIBEXEC/switch-profile.sh"
/usr/sbin/visudo -c -f "$SUDOERS_SRC"
if [ -f "$SUDOERS_DST" ] && ! cmp -s "$SUDOERS_SRC" "$SUDOERS_DST"; then
  BACKUP="$SUDOERS_DST.bak-$(date +%Y%m%d%H%M%S)"
  cp -p "$SUDOERS_DST" "$BACKUP"
  echo "==> backed up existing sudoers drop-in to $BACKUP"
fi
install -m 0440 -o root -g wheel "$SUDOERS_SRC" "$SUDOERS_DST"
/usr/sbin/visudo -c -f "$SUDOERS_DST"

# 5. Logs: readable by the menu-bar app (it shows the tail when kanata fails).
install -d -m 755 -o root -g wheel "$LOG_DIR"
for f in kanata.out.log kanata.err.log; do
  touch "$LOG_DIR/$f"
  chown root:wheel "$LOG_DIR/$f"
  chmod 644 "$LOG_DIR/$f"
done

# 6. LaunchDaemon for kanata (root). It never starts at boot: the plist keeps
# RunAtLoad=false/KeepAlive=false, and the menu-bar app turns kanata on per
# session (see switch-profile.sh). Reinstalls preserve the configured profile
# and port, and keep kanata running if it was on (WAS_ON above).
/usr/bin/python3 - "$PLIST_DST" "$REPO_ROOT/Resources/dev.kanata.gui.kanata.plist.template" \
  "$KANATA_BIN" "$FIRST_CFG" "$WORK/daemon.plist" <<'EOF'
import os, plistlib, sys
dst, template, kanata_bin, first_cfg, out = sys.argv[1:6]
cfg, port = first_cfg, '10000'
try:
    with open(dst, 'rb') as f:
        old = plistlib.load(f)
    args = old.get('ProgramArguments', [])
    for i, a in enumerate(args[:-1]):
        if a == '-c' and os.path.isfile(args[i + 1]):
            cfg = args[i + 1]
        if a == '--port' and args[i + 1].isdigit():
            port = args[i + 1]
    print(f'==> keeping existing daemon config: {cfg} (port {port})')
except FileNotFoundError:
    pass
except Exception as e:
    print(f'WARNING: could not read existing daemon plist ({e}); starting fresh')
with open(template, 'rb') as f:
    pl = plistlib.load(f)
pl['ProgramArguments'] = [kanata_bin, '-c', cfg, '--port', port]
pl['RunAtLoad'] = False
pl['KeepAlive'] = False
with open(out, 'wb') as f:
    plistlib.dump(pl, f)
EOF
/usr/bin/plutil -lint "$WORK/daemon.plist"
install -m 644 -o root -g wheel "$WORK/daemon.plist" "$PLIST_DST"
if [ "$WAS_ON" = "on" ]; then
  /bin/sh "$LIBEXEC/switch-profile.sh" --enable \
    || echo "WARNING: daemon plist updated but start failed; turn kanata on in the menu-bar app" >&2
  echo "==> kanata daemon updated (running)"
else
  /bin/sh "$LIBEXEC/switch-profile.sh" --disable >/dev/null
  echo "==> kanata daemon installed but off (turn it on in the menu-bar app)"
fi

echo "DONE. Next: approve the driver extension, grant Input Monitoring + Accessibility to $KANATA_BIN, then turn kanata on in the menu-bar app."
