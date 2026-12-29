import Foundation

/// A kanata configuration profile: a .kbd file on disk, identified by its path
/// (two files may share a name).
struct KanataProfile: Identifiable, Hashable {
    var id: String { path }
    /// Absolute path to the .kbd file, as discovered (symlinks not resolved, so
    /// paths shown to the user stay short and stable).
    var path: String
    /// File name without the .kbd extension.
    var name: String
    var source: ProfileSource
    /// Parent folder, set only when another profile has the same name.
    var detail: String?

    var displayName: String {
        detail.map { "\(name) — \($0)" } ?? name
    }

    var url: URL { URL(fileURLWithPath: path) }
}

/// Where a profile was found.
enum ProfileSource: String, Codable {
    /// Copied into ~/Library/Application Support/kanata-gui/profiles/ by an
    /// older version's import (imports now reference files in place).
    case managed
    /// Found by scanning a profile folder (~/.config/kanata or one the user added).
    case folder
    /// A single file the user added; referenced in place.
    case added
}

/// The daemon's state as the user sees it.
enum KanataStatus: Equatable {
    /// Not checked yet.
    case unknown
    /// The one-time privileged setup has not been run.
    case notInstalled
    case stopped
    /// Just (re)started; kanata has not opened its TCP port yet.
    case starting
    case running
    /// launchd reports it running, but kanata does not answer on its port.
    case notResponding
    /// Enabled, but launchd keeps restarting it (or could not start it):
    /// usually missing permissions, an inactive driver or a version mismatch.
    case failing(lastExitCode: String?)

    var isProblem: Bool {
        switch self {
        case .notResponding, .failing: return true
        default: return false
        }
    }
}

/// What the daemon plist says: which binary and config kanata runs with. The
/// plist is world-readable, so this needs no privileges, and it is the source
/// of truth for the active profile.
struct DaemonConfig: Equatable {
    var binaryPath: String?
    var configPath: String?
    var port: Int?
    /// RunAtLoad: set by helpers up to 0.2.0, which kept kanata on across
    /// restarts. Newer ones only set it while loading the job, then clear it.
    var startsAtBoot: Bool

    init(binaryPath: String?, configPath: String?, port: Int?, startsAtBoot: Bool) {
        self.binaryPath = binaryPath
        self.configPath = configPath
        self.port = port
        self.startsAtBoot = startsAtBoot
    }

    init?(plistData: Data) {
        guard let plist = try? PropertyListSerialization.propertyList(from: plistData, format: nil)
            as? [String: Any]
        else { return nil }
        let args = plist["ProgramArguments"] as? [String] ?? []
        binaryPath = args.first
        configPath = nil
        port = nil
        for (i, arg) in args.enumerated() where i + 1 < args.count {
            if arg == "-c" { configPath = args[i + 1] }
            if arg == "--port" { port = Int(args[i + 1]) }
        }
        startsAtBoot = plist["RunAtLoad"] as? Bool ?? false
    }
}

/// The parts of `launchctl print system/<label>` we use.
struct LaunchdJob: Equatable {
    var state: String
    /// launchd keeps it alive: it was loaded with KeepAlive, i.e. turned on.
    var keepAlive = false
    var pid: Int?
    var runs: Int
    /// "(never exited)" or a number, as launchctl prints it.
    var lastExitCode: String?

    var isRunning: Bool { state == "running" }

    /// Parses the job's own top-level keys (one tab deep); nested blocks such
    /// as the resource coalitions have their own `state` lines.
    static func parse(_ output: String) -> LaunchdJob? {
        var fields: [String: String] = [:]
        for line in output.split(separator: "\n") {
            guard line.hasPrefix("\t"), !line.hasPrefix("\t\t"),
                  let eq = line.range(of: " = ")
            else { continue }
            let key = line[line.index(after: line.startIndex)..<eq.lowerBound]
            let value = line[eq.upperBound...]
            if fields[String(key)] == nil { fields[String(key)] = String(value) }
        }
        guard let state = fields["state"] else { return nil }
        return LaunchdJob(
            state: state,
            keepAlive: fields["properties"]?
                .split(separator: "|")
                .contains { $0.trimmingCharacters(in: .whitespaces) == "keepalive" } ?? false,
            pid: fields["pid"].flatMap { Int($0) },
            runs: fields["runs"].flatMap { Int($0) } ?? 0,
            lastExitCode: fields["last exit code"]
        )
    }
}

extension KanataDaemon {
    /// Whether kanata is meant to run: loaded with KeepAlive (the plist on
    /// disk no longer says so), or set to start at boot by a helper up to 0.2.0.
    static func isOn(config: DaemonConfig?, job: LaunchdJob?) -> Bool {
        job?.keepAlive == true || config?.startsAtBoot == true
    }
}

extension KanataStatus {
    /// Combines whether kanata is meant to run (`enabled`), what launchd says
    /// and whether kanata answers on its TCP port (`nil` when not probed).
    static func derive(
        installed: Bool,
        enabled: Bool,
        job: LaunchdJob?,
        portOpen: Bool?,
        recentlyStarted: Bool
    ) -> KanataStatus {
        guard installed else { return .notInstalled }
        guard let job else {
            // Not loaded: off, unless it should be running.
            return enabled ? .failing(lastExitCode: nil) : .stopped
        }
        if job.isRunning {
            switch portOpen {
            case true?, nil: return .running
            case false?: return recentlyStarted ? .starting : .notResponding
            }
        }
        if !enabled { return .stopped }
        if recentlyStarted, job.runs <= 1 { return .starting }
        let code = job.lastExitCode.flatMap { $0.hasPrefix("(") ? nil : $0 }
        return .failing(lastExitCode: code)
    }
}

/// kanata/driver version pairing. kanata >= 1.13 speaks driver protocol 7
/// (driver v8 and v9); older kanata speaks protocol 5 (driver v6).
/// Keep in sync with Scripts/install.sh.
enum KanataVersions {
    static let defaultKanata = "v1.13.0"
    static let defaultDriver = "v8.0.0"

    /// (major, minor) from "v1.12.0", "1.12.0" or "kanata 1.12.0".
    static func majorMinor(_ version: String) -> (Int, Int)? {
        let token = version.split(separator: " ").last.map(String.init) ?? version
        let parts = token.trimmingCharacters(in: CharacterSet(charactersIn: "vV"))
            .split(separator: ".")
        guard parts.count >= 2, let major = Int(parts[0]),
              let minor = Int(parts[1].prefix { $0.isNumber })
        else { return nil }
        return (major, minor)
    }

    static func driverMajors(forKanata version: String) -> ClosedRange<Int>? {
        guard let (major, minor) = majorMinor(version) else { return nil }
        return (major > 1 || (major == 1 && minor >= 13)) ? 8...9 : 6...6
    }

    /// "v6.x" or "v8.x or v9.x".
    static func describe(_ majors: ClosedRange<Int>) -> String {
        majors.map { "v\($0).x" }.joined(separator: " or ")
    }

    /// Whether `installed` is an older release than `requested` (major.minor).
    static func isOlder(_ installed: String, than requested: String) -> Bool {
        guard let a = majorMinor(installed), let b = majorMinor(requested) else { return false }
        return a < b
    }

    /// What to do about an installed driver that does not work with the current
    /// kanata, given that Install puts `requestedKanata` in place. Mirrors what
    /// install.sh does.
    static func driverFix(driver: String, requestedKanata: String, karabinerElements: Bool) -> String {
        guard let major = majorMinor(driver)?.0, let need = driverMajors(forKanata: requestedKanata)
        else { return "Run Install." }
        if need.contains(major) { return "Install replaces kanata with \(requestedKanata), which works with it." }
        if major < need.lowerBound {
            return karabinerElements
                ? "Update Karabiner-Elements (it bundles this driver), then Install."
                : "Install updates it."
        }
        return karabinerElements
            ? "Choose a newer kanata, or uninstall Karabiner-Elements (it bundles this driver) and reboot, then Install."
            : "Choose a newer kanata, or remove the driver and reboot, then Install."
    }

    static func isValid(_ version: String) -> Bool {
        version.range(of: #"^v\d+\.\d+\.\d+(-[A-Za-z0-9.]+)?$"#, options: .regularExpression) != nil
    }

    /// Why the pair cannot be installed, or nil when it can.
    static func problem(kanata: String, driver: String) -> String? {
        for v in [kanata, driver] where !isValid(v) {
            return "“\(v)” is not a version like v1.13.0."
        }
        guard let need = driverMajors(forKanata: kanata),
              let (driverMajor, _) = majorMinor(driver)
        else { return nil }
        return need.contains(driverMajor) ? nil : "kanata \(kanata) needs Karabiner driver \(describe(need))."
    }
}

/// Centralised constants. Keep in sync with Resources/* and Scripts/*.
enum KanataConstants {
    static let daemonLabel = "dev.kanata.gui.kanata"
    static let daemonPlistPath = "/Library/LaunchDaemons/dev.kanata.gui.kanata.plist"
    static let libexecDir = "/usr/local/libexec/kanata-gui"
    static let installedSwitchScript = "/usr/local/libexec/kanata-gui/switch-profile.sh"
    /// Root-owned kanata copy the installer puts in place.
    static let installedKanata = "/usr/local/libexec/kanata-gui/kanata"
    static let sudoersPath = "/etc/sudoers.d/kanata-gui"
    static let defaultTCPPort = 10000
    static let logDir = URL(fileURLWithPath: "/Library/Logs/Kanata", isDirectory: true)
    static let errLog = logDir.appendingPathComponent("kanata.err.log")
    static let outLog = logDir.appendingPathComponent("kanata.out.log")
    /// Written by the installer/uninstaller while they run; /var/log is
    /// root-only, so nothing unprivileged can plant a symlink there.
    static let setupLog = URL(fileURLWithPath: "/var/log/kanata-gui-setup.log")
    static let driverExtensionID = "org.pqrs.Karabiner-DriverKit-VirtualHIDDevice"
    static let driverDaemonInfoPlist = "/Library/Application Support/org.pqrs/Karabiner-DriverKit-VirtualHIDDevice/Applications/Karabiner-VirtualHIDDevice-Daemon.app/Contents/Info.plist"
    static let karabinerElementsApp = "/Applications/Karabiner-Elements.app"

    static var appSupportDir: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/kanata-gui", isDirectory: true)
    }
    static var profilesDir: URL {
        appSupportDir.appendingPathComponent("profiles", isDirectory: true)
    }
    static var settingsFile: URL {
        appSupportDir.appendingPathComponent("settings.json", isDirectory: false)
    }
    /// Folders always scanned for *.kbd files: ~/.config/kanata, plus
    /// $XDG_CONFIG_HOME/kanata when set (only when started from a shell, since
    /// apps launched from Finder or at login do not inherit it).
    static var defaultConfigDirs: [URL] {
        var dirs = [
            FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent(".config/kanata", isDirectory: true),
        ]
        if let xdg = ProcessInfo.processInfo.environment["XDG_CONFIG_HOME"],
           !xdg.trimmingCharacters(in: .whitespaces).isEmpty
        {
            dirs.append(URL(fileURLWithPath: xdg, isDirectory: true)
                .appendingPathComponent("kanata", isDirectory: true))
        }
        var seen = Set<String>()
        return dirs.filter { seen.insert($0.standardizedFileURL.path).inserted }
    }

    /// Scripts shipped with the app: Contents/Resources/Scripts in the .app,
    /// or the repo's Scripts/ under `swift run`.
    static var bundledScriptsDir: URL? {
        let fm = FileManager.default
        let bundled = Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/Scripts")
        if fm.fileExists(atPath: bundled.appendingPathComponent("install.sh").path) {
            return bundled
        }
        let repo = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Scripts")
        if fm.fileExists(atPath: repo.appendingPathComponent("install.sh").path) {
            return repo
        }
        return nil
    }
}

extension String {
    var abbreviatingHome: String { (self as NSString).abbreviatingWithTildeInPath }
}
