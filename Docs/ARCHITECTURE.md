# Architecture

## Why not just port kanata-tray?

kanata-tray (Go) spawns kanata as a child process of the tray app and talks to it over TCP
(`--port`, layer notifications, start/stop/pause, per-preset icons, hooks). That works on
Windows/Linux where user-space key grabbing is possible. On macOS it breaks: kanata must run as
**root** (Karabiner VHID `rootonly` IPC), but a menu-bar app runs as the logged-in user. A
user-space tray app therefore cannot own the kanata process.

## Chosen design: LaunchDaemon + narrow sudoers

```
┌─ Menu-bar app (user, SwiftUI MenuBarExtra) ──────────────────┐
│ *.kbd profiles │ kanata --check │ sudo -n switch-profile.sh  │
└───────────────┬──────────────────────────────────────────────┘
                │ sudoers: /etc/sudoers.d/kanata-gui (NOPASSWD, 1 rule)
┌───────────────▼──────────────────────────────────────────────┐
│ LaunchDaemon system/dev.kanata.gui.kanata (root)             │
│ /usr/local/libexec/kanata-gui/kanata -c <cfg> --port 10000   │
│ loaded with KeepAlive while On; never starts at boot         │
└───────────────┬──────────────────────────────────────────────┘
                │ grabs keyboard via
┌───────────────▼──────────────────────────────────────────────┐
│ Karabiner-DriverKit-VirtualHIDDevice v8.0.0 (DriverKit)      │
│ daemon: org.pqrs.Karabiner-VirtualHIDDevice-Daemon           │
└──────────────────────────────────────────────────────────────┘
```

Profile switch = `kanata --check` (user) → privileged `switch-profile.sh` rewrites the daemon
plist's `ProgramArguments` atomically (plistlib, `mktemp` + `mv`, `root:wheel`) → `launchctl
bootout` + `bootstrap`, which re-reads the plist (`kickstart -k` would restart with the old
arguments). On/Off use the same script (`--enable` / `--disable`).

On/Off lasts for the current boot only. Turning kanata on writes the plist with `RunAtLoad` and
`KeepAlive` true, bootstraps it, then writes both back to false: launchd keeps what it loaded, so
it keeps kanata alive, while the file on disk leaves kanata stopped at the next boot. Turning it
off unloads the job. The plist cannot be loaded from anywhere else: macOS approves background
items per path, and launchd refuses (error 5) the same job from an unapproved path.

Whether kanata comes up after a restart is the app's setting **Turn on kanata when KanataGUI
starts** (stored in `~/Library/Application Support/kanata-gui/settings.json`); together with
**Start KanataGUI at login** it starts kanata at login. Quitting the app leaves kanata running.

## Status

Reading state needs no privileges, so the only sudoers rule is the switch script:

- The daemon plist (world-readable) says which binary and config kanata runs with. It is the
  source of truth for the active profile.
- `launchctl print system/dev.kanata.gui.kanata` (works as any user) says whether launchd has it
  running, how often it ran and its last exit code. Its `properties` are the On/Off switch:
  kanata is on while the job is loaded with `keepalive`. (Helpers up to 0.2.0 set `RunAtLoad` in
  the plist instead; the app still reads that as on.)
- A TCP connect to kanata's `--port` confirms kanata itself is up. launchd reporting "running"
  is not enough: with `KeepAlive`, kanata failing on missing permissions or an inactive driver
  shows up as a restart loop.

The app combines these into running / starting / not responding / keeps stopping / off / setup
required, and shows the tail of `/Library/Logs/Kanata/kanata.err.log` for the problem states.
`switch-profile.sh` keeps the logs world-readable and rotates them (1 MB) while kanata is stopped.

## Security notes

- kanata runs as root, so the daemon only ever runs a root-owned binary in a root-owned folder
  (`/usr/local/libexec/kanata-gui/kanata`). Homebrew's `/opt/homebrew/bin/kanata` is owned by the
  user: running it as root would let any process running as the user replace it and get root.
  The app flags daemons set up by older versions that still do this.
- The sudoers rule only allows `/bin/sh /usr/local/libexec/kanata-gui/switch-profile.sh *`. The
  script and its folder are root-owned, and it rejects relative config paths and non-numeric
  ports.
- The installer runs through `osascript … with administrator privileges`; every argument is
  passed via `quoted form of`, and its output goes to `/var/log/kanata-gui-setup.log` (a
  root-only folder, so nothing can plant a symlink there) for the app to follow.
- kanata reads configs from the user's folders. The installer uses kanata's release binary
  without the `cmd` feature, so a config cannot run commands as root.

## Alternatives considered

- **SMJobBless privileged helper**: Apple's blessed pattern (helper in
  `Library/PrivilegedHelperTools`, code-signed, XPC). Most correct long-term, but needs a
  Developer ID + signing setup. Migrate here once the app is signed for distribution.
- **sudoers + Login Item running `sudo -n kanata`**: simpler, but no `KeepAlive`, dies with the
  login session, and needs a user LaunchAgent instead of a system daemon.

## Permissions checklist (manual, Apple-mandated)

Per kanata's `docs/setup-macos.md`: nothing in Privacy & Security is granted
to Karabiner — the driver is approved via its Driver Extension entry, while
BOTH privacy grants go to the kanata binary itself (at its exact path,
`/usr/local/libexec/kanata-gui/kanata`). The Setup tab links to each pane:

1. Driver extension: System Settings → General → Login Items & Extensions → Driver Extensions →
   enable `org.pqrs.Karabiner-DriverKit-VirtualHIDDevice` (reboot if toggled after `deactivate`).
2. Input Monitoring: add the kanata binary (`+`, press ⇧⌘G to paste its path).
3. Accessibility: add the kanata binary (the installer runs `kanata --macos-request-permissions`
   after installing a new copy, which adds it to both lists).
4. Replacing the binary (a different version via Install) invalidates the grants — toggle them
   off/on again. `brew upgrade kanata` no longer affects the daemon.

## Version pairing

- kanata ≥ v1.13 ↔ driver v8.x or v9.x (protocol 7). The default is
  `--kanata-version v1.13.0 --driver-version v8.0.0`, the driver kanata's docs
  name for this release. (The text of kanata's v1.13.0 GitHub release still
  says v6.2.0; its source and docs at that tag say v8.0.0.) v9 only changed the
  driver's C++ client API: protocol version, requests and report layouts are
  those of v8.0.0. Karabiner-Elements bundles these newer drivers.
- kanata ≤ v1.12 ↔ driver v6.x (protocol 5).

The installer aborts on a mismatched pair instead of installing a setup that can
never connect. An installed standalone driver that is too old is upgraded in
place together with kanata: the pkg replaces the VirtualHID daemon, while the
driver extension itself is 1.8.0 in both v6 and v8/v9, so it should need neither
a reboot nor a new approval. A driver managed by Karabiner-Elements, or one
newer than kanata supports, is left alone and the installer says what to do.

Mismatch symptom: `connect_failed asio.system:2` loop or `Karabiner-VirtualHIDDevice driver is
not activated`. Note kanata's per-release asset names change shape (older: 
`kanata-macos-binaries-<arch>-<version>.zip`, newer: `macos-binaries-<arch>.zip`) —
the installer tries both.

## Future work

See [ROADMAP.md](ROADMAP.md).
