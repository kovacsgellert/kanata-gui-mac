import AppKit
import Foundation
import Observation

/// One row of the Setup tab's checklist.
struct SetupCheck: Identifiable {
    enum State { case ok, missing, warning }

    var id: String { title }
    var title: String
    var detail: String
    var state: State
    var action: SystemSettingsPane?
}

/// System Settings panes the Setup tab links to.
enum SystemSettingsPane: String {
    case inputMonitoring = "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent"
    case accessibility = "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
    case extensions = "x-apple.systempreferences:com.apple.LoginItems-Settings.extension"

    var title: String {
        switch self {
        case .inputMonitoring: return "Open Input Monitoring"
        case .accessibility: return "Open Accessibility"
        case .extensions: return "Open Driver Extensions"
        }
    }

    func open() {
        if let url = URL(string: rawValue) { NSWorkspace.shared.open(url) }
    }
}

/// The one-time privileged setup: preflight checks, and running
/// Scripts/install.sh / uninstall.sh as root behind a single password prompt.
@MainActor
@Observable
final class SetupModel {
    private(set) var checks: [SetupCheck] = []
    private(set) var kanataPath: String?
    private(set) var isRunning = false
    private(set) var log = ""
    var kanataVersion = KanataVersions.defaultKanata
    var driverVersion = KanataVersions.defaultDriver

    var versionProblem: String? {
        KanataVersions.problem(kanata: kanataVersion, driver: driverVersion)
    }

    var isComplete: Bool { !checks.isEmpty && checks.allSatisfy { $0.state != .missing } }

    func recheck() async {
        let (checks, path) = await Task.detached { [kanataVersion] in
            Self.runChecks(requestedKanata: kanataVersion)
        }.value
        self.checks = checks
        kanataPath = path
    }

    /// Runs install.sh; returns whether it succeeded.
    func install() async -> Bool {
        await runScript("install.sh", ["--kanata-version", kanataVersion, "--driver-version", driverVersion])
    }

    func uninstall() async -> Bool {
        await runScript("uninstall.sh", [])
    }

    private func runScript(_ name: String, _ args: [String]) async -> Bool {
        guard let dir = KanataConstants.bundledScriptsDir else {
            log = "\(name) is missing from the app bundle.\n"
            return false
        }
        isRunning = true
        log = "Waiting for the administrator password…\n"
        let started = Date()
        // Follow the script's log while it runs (osascript only returns at the end).
        let follower = Task { @MainActor in
            while !Task.isCancelled {
                if let text = Self.readSetupLog(since: started) { log = text }
                try? await Task.sleep(for: .milliseconds(400))
            }
        }
        let result = await Shell.runScriptAsAdmin(dir.appendingPathComponent(name).path, args)
        follower.cancel()
        log = Self.readSetupLog(since: started) ?? ""
        if result.message.contains("-128") {
            log += "Cancelled.\n"
        } else if !result.ok {
            log += "\nFailed: \(result.message)\n"
        }
        isRunning = false
        await recheck()
        return result.ok
    }

    private static func readSetupLog(since start: Date) -> String? {
        let url = KanataConstants.setupLog
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let modified = attrs[.modificationDate] as? Date,
              modified >= start.addingTimeInterval(-1),
              let data = try? Data(contentsOf: url)
        else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    // MARK: - Checks (run off the main thread: they start processes)

    nonisolated private static func runChecks(requestedKanata: String) -> ([SetupCheck], String?) {
        let fm = FileManager.default
        var checks: [SetupCheck] = []
        let config = KanataDaemon.readConfig()
        let kanata = KanataDaemon.kanataBinary(config: config)
        let kanataVersion = kanata.flatMap {
            Shell.runSync($0, ["--version"]).out.split(separator: "\n").first.map(String.init)
        }

        // kanata binary
        if let kanata {
            let version = kanataVersion ?? "version unknown"
            if !KanataDaemon.isRootControlled(kanata) {
                checks.append(SetupCheck(
                    title: "kanata binary",
                    detail: "\(kanata.abbreviatingHome) (\(version)) can be replaced without an admin password, and kanata runs as root. Install puts a root-owned copy in \(KanataConstants.libexecDir).",
                    state: config == nil ? .missing : .warning))
            } else {
                let update = KanataVersions.isOlder(version, than: requestedKanata)
                    ? " Install updates it to \(requestedKanata); grant the permissions below again afterwards." : ""
                checks.append(SetupCheck(title: "kanata binary", detail: "\(kanata) (\(version)).\(update)", state: .ok))
            }
        } else {
            checks.append(SetupCheck(
                title: "kanata binary",
                detail: "Install downloads kanata \(requestedKanata).",
                state: .missing))
        }

        // Karabiner driver, checked against the kanata that will actually run.
        let driverVersion = (NSDictionary(contentsOfFile: KanataConstants.driverDaemonInfoPlist)?[
            "CFBundleShortVersionString"] as? String)
        let need = KanataVersions.driverMajors(forKanata: kanataVersion ?? requestedKanata)
            ?? KanataVersions.driverMajors(forKanata: requestedKanata) ?? 8...9
        if let driverVersion {
            if let major = KanataVersions.majorMinor(driverVersion)?.0, need.contains(major) {
                checks.append(SetupCheck(title: "Karabiner VirtualHIDDevice driver", detail: "v\(driverVersion)", state: .ok))
            } else {
                let fix = KanataVersions.driverFix(
                    driver: driverVersion, requestedKanata: requestedKanata,
                    karabinerElements: fm.fileExists(atPath: KanataConstants.karabinerElementsApp))
                checks.append(SetupCheck(
                    title: "Karabiner VirtualHIDDevice driver",
                    detail: "v\(driverVersion) is installed, but this kanata needs \(KanataVersions.describe(need)). \(fix)",
                    state: .missing))
            }
        } else {
            checks.append(SetupCheck(
                title: "Karabiner VirtualHIDDevice driver",
                detail: "Install downloads the driver; you then approve it in System Settings.",
                state: .missing))
        }

        // Driver extension approved (only meaningful once installed).
        if driverVersion != nil {
            let list = Shell.runSync("/usr/bin/systemextensionsctl", ["list"]).out
            let active = list.split(separator: "\n").contains {
                $0.contains(KanataConstants.driverExtensionID) && $0.contains("[activated enabled]")
            }
            checks.append(SetupCheck(
                title: "Driver extension enabled",
                detail: active
                    ? "Approved in System Settings."
                    : "Turn on \(KanataConstants.driverExtensionID) under Login Items & Extensions → Driver Extensions.",
                state: active ? .ok : .missing,
                action: active ? nil : .extensions))
        }

        // Daemon + passwordless control.
        let daemon = config != nil
        checks.append(SetupCheck(
            title: "kanata LaunchDaemon",
            detail: daemon ? "Installed (\(KanataConstants.daemonLabel))." : "Install creates it, switched off until you turn kanata on.",
            state: daemon ? .ok : .missing))

        let sudoers = fm.fileExists(atPath: KanataConstants.sudoersPath)
        let installedScript = fm.contents(atPath: KanataConstants.installedSwitchScript)
        let bundledScript = KanataConstants.bundledScriptsDir.flatMap {
            fm.contents(atPath: $0.appendingPathComponent("switch-profile.sh").path)
        }
        if !sudoers || installedScript == nil {
            checks.append(SetupCheck(
                title: "Passwordless control",
                detail: "Install lets the app switch profiles without a password (one narrow sudoers rule).",
                state: .missing))
        } else if let bundledScript, bundledScript != installedScript {
            checks.append(SetupCheck(
                title: "Passwordless control",
                detail: "Installed by an older version. Run Install again to update it.",
                state: .warning))
        } else {
            checks.append(SetupCheck(title: "Passwordless control", detail: "Installed.", state: .ok))
        }

        if fm.fileExists(atPath: KanataConstants.karabinerElementsApp) {
            checks.append(SetupCheck(
                title: "Karabiner-Elements",
                detail: "Installed. It grabs the keyboard too and conflicts with kanata; quit or uninstall it.",
                state: .warning))
        }
        return (checks, kanata)
    }
}
