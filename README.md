# kanata-gui-mac

Native macOS menu-bar app for [kanata](https://github.com/jtroo/kanata): a Control-Center-style
dropdown with an On/Off switch, live status and `.kbd` profile switching, all without a password
prompt after a one-time setup. See [Docs/ARCHITECTURE.md](Docs/ARCHITECTURE.md) for the full
design (root `LaunchDaemon` + a one-line NOPASSWD sudoers rule) and security notes.

## Layout

- `Sources/KanataGUI/` — SwiftUI app: `AppModel` (state + operations), `KanataService`
  (daemon status and control), `ProfileStore`, `Setup` (checks + installer), views
- `Tests/KanataGUITests/` — Swift Testing suite (`./Scripts/test.sh`)
- `Resources/` — LaunchDaemon plist template, VHID daemon plist, sudoers file, sample `.kbd`
- `Scripts/` — `install.sh`, `switch-profile.sh`, `uninstall.sh` (shipped in the app) plus
  packaging and release helpers
- `Docs/ARCHITECTURE.md` — full design + security notes

## Install

```sh
brew tap kovacsgellert/tap
brew install --cask kanata-gui
```

Or download `kanata-gui-<version>-macos-arm64.dmg` (drag **KanataGUI** into **Applications**)
or the `.pkg` from the [Releases page](https://github.com/kovacsgellert/kanata-gui-mac/releases).

Neither is notarized, so Gatekeeper blocks the first launch. On macOS 15 (Sequoia) and later,
try to open the app once, then go to `System Settings → Privacy & Security`, scroll down and
click **Open Anyway**. On macOS 14, right-click the app and choose **Open** instead.

### Setup

Open the menu-bar icon → **Set Up kanata…** (or Settings → Setup) and click **Install**. It asks
for an administrator password once and installs:

- a root-owned copy of kanata in `/usr/local/libexec/kanata-gui/` (copied from Homebrew when the
  right version is installed there, else downloaded from kanata's releases),
- the Karabiner VirtualHIDDevice driver, unless one that works with this kanata is already
  installed (an older standalone driver is updated in place),
- the `dev.kanata.gui.kanata` LaunchDaemon (off until you flip the switch) and a one-line
  sudoers rule so switching needs no password.

Then grant **Input Monitoring** and **Accessibility** to the kanata binary shown in the Setup tab
and enable the driver under Login Items & Extensions → Driver Extensions; the Setup tab has
buttons for each pane. **Uninstall…** in the same tab removes all of it again.

### Updating

Update with `brew upgrade --cask kanata-gui`, or by dragging the new version over the old one in
Applications. The Input Monitoring and Accessibility permissions belong to the kanata binary, not
to KanataGUI, so app updates never touch them.

Coming from 0.2.3 or older: your setup keeps running kanata 1.12. To move to kanata 1.13, run
**Install** in Settings → Setup once; it replaces kanata and updates the Karabiner driver from v6
to v8 together, since neither works with the other's old version. Then grant Input Monitoring and
Accessibility to kanata again (toggle them off and on). kanata 1.13 changes some behavior; see its
[release notes](https://github.com/jtroo/kanata/releases/tag/v1.13.0).

If your daemon still runs Homebrew's kanata (0.1.x setups), `brew upgrade` moves it to 1.13 without
the driver, and kanata stops working until you run **Install**.

Coming from 0.1.x: your setup keeps working, but run **Install** in Settings → Setup once. Older
versions let the daemon run Homebrew's kanata, which your user account can replace, as root; Install
moves the daemon to a root-owned copy and updates the sudoers rule. Grant Input Monitoring and
Accessibility to the new copy afterwards. Releases from 0.1.2 on are signed with the same
certificate, so macOS also recognizes each update as the same app. Coming from 0.1.1 or older,
macOS treats the update as a new app once: if **Start KanataGUI at login** stops working, toggle
it off and on again in Settings → General.

Coming from 0.2.0 or older: run **Install** in Settings → Setup once more. kanata then no longer
starts at boot on its own; it starts when KanataGUI does if **Turn on kanata when KanataGUI
starts** is on in Settings → General (on by default if kanata was on before).

### Releasing

Pushing a version tag like `0.1.0` triggers the `Release` workflow, which runs the tests, packages
the `.app`, builds the DMG and PKG, and attaches them to a GitHub Release whose notes come from
that version's `CHANGELOG.md` section. Pushes and pull requests run the `CI` workflow (build,
tests, shellcheck).

Releases are signed with a self-signed certificate (no paid Apple Developer ID), stored in the
`SIGNING_P12_BASE64` and `SIGNING_P12_PASSWORD` repository secrets; the workflow refuses to
publish a release without it. A stable signature lets macOS recognize updates as the same app;
ad-hoc signatures change with every build. The certificate is shared by all of the author's Mac
apps (macOS keys permissions on bundle id + certificate, so apps stay separate); it was created
once with `Scripts/make-signing-cert.sh` into `~/.codesign/`. Keep its `.p12` and password backed
up: a new certificate makes every update look like a different app again. To sign a local build
the same way, run `SIGNING_P12=<path> SIGNING_P12_PASSWORD=<password> ./Scripts/package-app.sh`.

After a release, bump `version` and `sha256` in the `kanata-gui` cask in
[kovacsgellert/homebrew-tap](https://github.com/kovacsgellert/homebrew-tap).

## Quick start (dev)

```sh
swift build
./Scripts/test.sh
swift run KanataGUI
# one-time privileged setup (or use Settings → Setup in the app):
sudo ./Scripts/install.sh
```

Profiles are found in `~/.config/kanata` (and one folder level below); add other files or folders
in Settings → Profiles. Clicking a profile validates it with `kanata --check`, rewrites the daemon
plist and restarts the daemon as root.

## Requirements

- macOS 14+ on Apple Silicon (release builds are arm64; on Intel, build from source)
- kanata v1.13.0 + Karabiner-DriverKit-VirtualHIDDevice v8.0.0 (Install sets up both; driver v9
  works too, and kanata ≤ v1.12 needs driver v6 — see `Docs/ARCHITECTURE.md`)
