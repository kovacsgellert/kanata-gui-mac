# Roadmap

Checked against 0.2.0. Ordered roughly by value, not promised.

## Layer status in the menu icon

kanata publishes layer changes over its TCP feed (`--port 10000`; subscribe to
`{"LayerChange":…}`). The app already connects to the port to check that
kanata is alive, but does not read from it. Goal: per-layer menu-bar icon.
Needs a small streaming TCP client with reconnect handling.

## kanata ≥ 1.13 / driver v8

The installer defaults to kanata v1.12.0 + driver v6.2.0, the newest stable
pair. Once kanata 1.13 is stable, verify it with driver v8.x and make that
the default (Settings → Setup → Custom versions already accepts the pair).

## Signed + notarized distribution

Releases are signed with a self-signed certificate (stable identity across
updates) but not notarized, so first launch needs Open Anyway / right-click →
Open. Remaining: paid Apple Developer ID signing + notarization.

## SMJobBless privileged helper

Replace the NOPASSWD sudoers grant with Apple's blessed helper pattern
(helper in `Library/PrivilegedHelperTools`, code-signed, XPC). Most correct
long-term, but needs Developer ID + signing setup — pairs with the item above.

## Sparkle updates

In-app updates for the `.app` installs (DMG and PKG).

## App icon

No custom icon yet: SF Symbols throughout, nothing wired into the bundle.
Add an app icon plus a custom menu-bar glyph.
