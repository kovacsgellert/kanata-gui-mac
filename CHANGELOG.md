# Changelog

## 0.3.0

- kanata 1.13: Install now sets up kanata v1.13.0 with Karabiner driver v8.0.0
  (was v1.12.0 with v6.2.0). Existing setups keep running 1.12 until you run
  Install in Settings → Setup; it then updates kanata and a standalone v6
  driver together. Grant Input Monitoring and Accessibility to kanata again
  afterwards. Custom versions still accepts the 1.12 / v6 pair on a Mac
  without a newer driver
- Karabiner driver v9 (bundled with recent Karabiner-Elements) is accepted for
  kanata 1.13 and later
- Setup says when a newer kanata is available, and what to do about a driver
  that does not match, instead of always asking to deactivate it and reboot

## 0.2.3

- Fix: with Karabiner-Elements installed, Install removed kanata-gui's copy
  of the VirtualHID daemon but left Karabiner-Elements' daemon without its
  socket, so kanata could not reach the driver ("connect_failed
  asio.system:61") until a reboot. Install now restarts that daemon

## 0.2.2

- Fix: after running Install with 0.2.1, kanata could not be turned on
  ("Bootstrap failed: 5"). 0.2.1 loaded kanata from a second plist in
  /usr/local/libexec, which macOS refuses; kanata is loaded from its usual
  plist in /Library/LaunchDaemons again. Run Install in Settings → Setup once
  more after updating

## 0.2.1

- kanata no longer starts at boot by itself. A new setting, **Turn on kanata
  when KanataGUI starts** (Settings → General), decides whether it comes up
  with the app; together with **Start KanataGUI at login** it starts kanata
  at login. The On/Off switch now lasts until you turn kanata off or restart
  your Mac, and quitting KanataGUI leaves kanata running
- Upgrading: run Install in Settings → Setup once to update the helper. The
  new setting starts out on if kanata was on before

## 0.2.0

Security
- kanata runs as root, so the daemon now runs a root-owned copy in
  `/usr/local/libexec/kanata-gui/` instead of Homebrew's kanata, which any
  process running as you could replace. Existing setups keep working; run
  Install in Settings → Setup once to switch, then grant Input Monitoring and
  Accessibility to the new copy. Settings flags setups that still need it
- The sudoers rule is down to one line (the switch script): status checks need
  no privileges, and the launchctl rules were unused
- The switch script rejects relative config paths and invalid ports
- The installer's arguments are quoted, so paths with spaces work and the
  version fields cannot inject shell commands

Status
- Status line in the menu and Settings: running (with the profile), starting,
  not responding, keeps stopping (with the exit code and the last log lines),
  off, or setup required. kanata stuck in a restart loop, e.g. after losing
  its permissions, no longer shows as running
- The switch follows the daemon's real on/off state; a spinner shows while a
  switch or restart runs, and the app no longer freezes during it
- The menu-bar icon re-checks every 30 seconds and shows a warning when
  kanata needs attention
- New Reload Config and Show Log items in the menu; kanata's logs are kept
  readable and rotated

Profiles
- Added files are used where they are instead of being copied, so `include`
  paths and edits keep working. Add several at once, or whole folders
- Profiles are identified by path: files with the same name are all listed
- Hidden profiles are listed in Settings with a Show button
- Edit and Show in Finder actions for each profile
- Fix: a failed switch no longer moves the checkmark to the broken profile
- Fix: hiding an imported profile also hid a profile of the same name in
  ~/.config/kanata
- Fix: re-importing a file from the app's own profiles folder deleted it
- Errors show in Settings too, and can be dismissed

Setup
- First run: the menu offers Set Up kanata… instead of a switch that cannot work
- Live installer output; checks re-run when it finishes
- New checks: the driver extension is enabled, kanata's actual version
  matches the driver, the installed setup is current
- Buttons for the Input Monitoring, Accessibility and Driver Extensions panes,
  and to copy or reveal the kanata binary
- Version fields moved under Custom versions, with validation
- Uninstall… removes the daemon, sudoers rule, helper and logs
- The installer no longer installs Homebrew, or a second kanata via
  `brew install`; it copies a matching Homebrew kanata or downloads the release
- The starter profile is only added when you have no .kbd files at all

Other
- Start at login follows System Settings: the app registers itself once on
  first launch and no longer re-registers on every launch; approval-pending
  state is shown
- VoiceOver labels for the menu-bar icon, the switch and selected profiles
- Tests (Swift Testing) and a CI workflow; release notes come from this
  changelog
- README no longer claims Intel support for the release builds (arm64 only)

## 0.1.4

- Settings opens in front of other windows instead of getting lost behind
  them: the app is a menu-bar agent (`LSUIElement`), so macOS left it inactive
  while the Settings window opened and the window was ordered behind the
  frontmost app's windows — with no Dock icon there was no way to bring it
  forward again. Opening Settings now activates the app (which keeps it out of
  the Dock) and raises the window above every other app

## 0.1.3

- Menu-bar icon reflects kanata's real state right after launch/login: the
  daemon is queried as part of app launch instead of only when the menu is
  first opened, so after a reboot it no longer shows the "disabled" icon
  while kanata is actually running (plus a delayed re-check for the boot
  race, and the stored toggle is synced from the daemon at launch)
- New menu-bar icons, drawn in code: the disabled icon is an outline keyboard
  struck through with a slash (`keyboard` vs `keyboard.fill` were nearly
  identical at 16px), and the error icon is a keyboard with a warning badge —
  the old `keyboard.badge.exclamationmark` symbol does not exist on current
  macOS and rendered a blank icon

## 0.1.2

- Releases are signed with a stable self-signed certificate (shared with the
  author's other apps) instead of ad-hoc, so macOS recognizes updates as the
  same app; tag builds fail without the certificate
- README: first-launch steps for macOS 15+ (Open Anyway), updating, releasing

## 0.1.1

- Installer aborts up front when the installed Karabiner driver (e.g. the v8
  bundled with Karabiner-Elements) doesn't match kanata, instead of finishing
  a setup that only logs `connect_failed asio.system:2`
- Fix driver pkg download URL (asset names have no `v` prefix; was a 404)
- Don't install a second VHID daemon when Karabiner-Elements already runs one;
  warn that Karabiner-Elements conflicts with kanata
- Setup tab shows the installed driver version and flags a mismatch
- Copy files into system locations without xattrs (`cp -X`): the Homebrew
  quarantine flag on the bundled VHID daemon plist made launchd refuse it

## 0.1.0

- Menu-bar panel (Control-Center style) with a Kanata On/Off switch on top
- Kanata inactive by default: root LaunchDaemon ships with RunAtLoad/KeepAlive
  off, the toggle enables it on demand and the state survives reboots
- Start KanataGUI at login via SMAppService login item (Settings → General)
- Settings window: General, Profiles and Setup tabs in native grouped Form style
- Profiles auto-detected from `~/.config/kanata` (GNU-stow symlinks supported),
  import via file picker, remove hides without deleting (re-import restores)
- One-time privileged installer: kanata via Homebrew (pinned versions via
  GitHub releases), Karabiner driver pkg, daemon + narrow NOPASSWD sudoers
- Ship the app: `.app` bundle, DMG + PKG installers, tag-driven GitHub Release
