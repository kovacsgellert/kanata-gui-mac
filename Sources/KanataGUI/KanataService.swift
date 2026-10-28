import Foundation

/// The root LaunchDaemon that runs kanata.
///
/// Why a LaunchDaemon and not a child process (like kanata-tray does)?
/// On macOS kanata MUST run as root: the Karabiner VirtualHIDDevice daemon
/// exposes IPC under /Library/Application Support/org.pqrs/tmp/rootonly/,
/// readable only by root. A user-space tray app therefore cannot spawn kanata
/// directly. Instead the GUI (unprivileged) edits which config the system
/// daemon points at, then restarts it via passwordless sudo.
///
/// Reading state needs no privileges: the plist is world-readable and
/// `launchctl print system/…` works as any user.
enum KanataDaemon {
    static var isInstalled: Bool {
        let fm = FileManager.default
        return fm.fileExists(atPath: KanataConstants.daemonPlistPath)
            && fm.fileExists(atPath: KanataConstants.installedSwitchScript)
            && fm.fileExists(atPath: KanataConstants.sudoersPath)
    }

    static func readConfig() -> DaemonConfig? {
        guard let data = FileManager.default.contents(atPath: KanataConstants.daemonPlistPath) else {
            return nil
        }
        return DaemonConfig(plistData: data)
    }

    /// nil when the job is not loaded (off, or never started).
    static func job() async -> LaunchdJob? {
        let r = await Shell.run("/bin/launchctl", ["print", "system/\(KanataConstants.daemonLabel)"])
        return r.ok ? LaunchdJob.parse(r.out) : nil
    }

    /// The kanata binary the daemon runs, falling back to the usual install
    /// locations before setup has written a plist.
    static func kanataBinary(config: DaemonConfig?) -> String? {
        if let path = config?.binaryPath, FileManager.default.isExecutableFile(atPath: path) {
            return path
        }
        return locateKanata()
    }

    static func locateKanata() -> String? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return [
            KanataConstants.installedKanata,
            "/opt/homebrew/bin/kanata",
            "/usr/local/bin/kanata",
            "\(home)/bin/kanata",
        ].first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// `kanata --check` as the current user (no privileges needed).
    static func check(configPath: String, binary: String?) async -> ShellResult {
        guard let binary else {
            return ShellResult(code: 127, out: "", err: "kanata is not installed — run Setup first.")
        }
        return await Shell.run(binary, ["--check", "-c", configPath])
    }

    /// Points the daemon at `configPath` and starts (`enable`) or stops it.
    static func switchTo(configPath: String, port: Int, enable: Bool) async -> ShellResult {
        await Shell.runPrivileged([
            "/bin/sh", KanataConstants.installedSwitchScript,
            configPath, String(port), enable ? "on" : "off",
        ])
    }

    /// Stops the daemon and keeps it off across reboots.
    static func disable() async -> ShellResult {
        await Shell.runPrivileged(["/bin/sh", KanataConstants.installedSwitchScript, "--disable"])
    }

    /// The last lines kanata logged, preferring errors. nil when the logs are
    /// empty or unreadable (installs before 0.2.0 created them root-only).
    static func logTail(maxLines: Int = 4) -> String? {
        for log in [KanataConstants.errLog, KanataConstants.outLog] {
            guard let handle = try? FileHandle(forReadingFrom: log) else { continue }
            defer { try? handle.close() }
            let size = (try? handle.seekToEnd()) ?? 0
            try? handle.seek(toOffset: size > 4096 ? size - 4096 : 0)
            let text = String(decoding: handle.readDataToEndOfFile(), as: UTF8.self)
            let lines = text.split(separator: "\n").map(String.init).filter { !$0.isEmpty }
            if !lines.isEmpty { return lines.suffix(maxLines).joined(separator: "\n") }
        }
        return nil
    }

    /// Whether only root can change `path`: the file (after symlinks) and every
    /// folder above it are root-owned and not group- or world-writable. kanata
    /// runs as root, so a binary the user can replace is a privilege escalation.
    static func isRootControlled(_ path: String) -> Bool {
        let fm = FileManager.default
        var url = URL(fileURLWithPath: path).resolvingSymlinksInPath()
        while true {
            guard let attrs = try? fm.attributesOfItem(atPath: url.path),
                  let owner = attrs[.ownerAccountID] as? NSNumber,
                  let perms = attrs[.posixPermissions] as? NSNumber
            else { return false }
            if owner.intValue != 0 || perms.intValue & 0o022 != 0 { return false }
            if url.path == "/" { return true }
            url.deleteLastPathComponent()
        }
    }
}
