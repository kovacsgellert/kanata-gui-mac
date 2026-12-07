import AppKit
import Foundation
import Observation

enum SettingsTab: Hashable {
    case general, profiles, setup
}

/// App state and every user-facing operation, shared by the menu-bar panel
/// and the Settings window so they can never disagree.
@MainActor
@Observable
final class AppModel {
    let profiles = ProfileStore()
    let loginItem = LoginItem()
    let preferences = Preferences()
    let setup = SetupModel()

    private(set) var status: KanataStatus = .unknown
    private(set) var config: DaemonConfig?
    /// An operation (switch, on/off) is running.
    private(set) var isBusy = false
    /// The last operation's failure, until the next one succeeds or it is dismissed.
    var lastError: String?
    /// Recent kanata log lines, loaded while kanata is failing.
    private(set) var logTail: String?
    var settingsTab: SettingsTab = .general

    /// When we last (re)started kanata: a closed port is expected for a moment.
    private var startedAt: Date?

    /// kanata is meant to run (it may still be failing). Lasts until it is
    /// turned off or the Mac restarts.
    private(set) var isEnabled = false
    var isInstalled: Bool { status != .notInstalled && status != .unknown }

    /// The profile the daemon is configured with.
    var activeProfile: KanataProfile? {
        config?.configPath.flatMap { profiles.profile(at: $0) }
    }

    /// File name of the daemon's config, even if it is not in the list.
    var activeConfigName: String? {
        activeProfile?.displayName
            ?? config?.configPath.map { URL(fileURLWithPath: $0).deletingPathExtension().lastPathComponent }
    }

    /// kanata runs as root from a file the user can modify.
    private(set) var binaryIsUnsafe = false

    // MARK: - Lifecycle

    func start() {
        loginItem.registerOnFirstLaunch(preferences)
        // Up to 0.2.0, "on" survived restarts; keep that for those users.
        preferences.migrateStartKanata(wasOn: KanataDaemon.readConfig()?.startsAtBoot ?? false)
        Task {
            await refresh()
            if preferences.startKanataOnLaunch, isInstalled, !isEnabled {
                await setEnabled(true)
            }
            // Boot race with helpers before 0.2.1, which start kanata at boot:
            // launchd may not have started it yet when the app comes up at
            // login; re-check shortly after.
            try? await Task.sleep(for: .seconds(3))
            await refresh()
        }
        // Keep the menu-bar icon honest if kanata stops or crashes later.
        Task {
            while true {
                try? await Task.sleep(for: .seconds(30))
                await refresh(probePort: false)
            }
        }
    }

    /// Re-reads the daemon's state. `probePort` also checks that kanata
    /// answers on its TCP port (not just that launchd thinks it runs).
    func refresh(probePort: Bool = true) async {
        let installed = KanataDaemon.isInstalled
        let config = KanataDaemon.readConfig()
        let job = installed ? await KanataDaemon.job() : nil
        var portOpen: Bool?
        if probePort, job?.isRunning == true {
            portOpen = await Shell.isPortOpen(config?.port ?? KanataConstants.defaultTCPPort)
        }
        let recentlyStarted = startedAt.map { Date().timeIntervalSince($0) < 8 } ?? false
        let enabled = KanataDaemon.isOn(config: config, job: job)
        var status = KanataStatus.derive(
            installed: installed, enabled: enabled, job: job,
            portOpen: portOpen, recentlyStarted: recentlyStarted)
        // Without a probe, keep a known problem with the same process.
        if !probePort, status == .running, self.status == .notResponding {
            status = .notResponding
        }

        self.config = config
        self.isEnabled = enabled
        self.status = status
        binaryIsUnsafe = config?.binaryPath.map { !KanataDaemon.isRootControlled($0) } ?? false
        if let path = config?.configPath { profiles.selectedPath = path }
        logTail = status.isProblem ? KanataDaemon.logTail() : nil
    }

    /// Refreshes until kanata is past `.starting` (a few seconds at most).
    private func settle() async {
        await refresh()
        for _ in 0..<10 where status == .starting {
            try? await Task.sleep(for: .milliseconds(700))
            await refresh()
        }
    }

    // MARK: - Operations

    func setEnabled(_ on: Bool) async {
        guard !isBusy else { return }
        if on {
            guard let profile = profiles.selectedProfile ?? profiles.profiles.first else {
                lastError = "No profile to start — add a .kbd file in Settings → Profiles."
                return
            }
            await apply(profile, enable: true)
        } else {
            isBusy = true
            defer { isBusy = false }
            let result = await KanataDaemon.disable()
            lastError = result.ok ? nil : "Could not turn kanata off: \(result.message)"
            startedAt = nil
            await refresh()
        }
    }

    /// Switches to `profile`, keeping kanata on or off as it is.
    func select(_ profile: KanataProfile) async {
        guard !isBusy else { return }
        if !isInstalled {
            profiles.selectedPath = profile.path
            return
        }
        await apply(profile, enable: isEnabled)
    }

    /// Restarts kanata with its current config (picks up edits to the file).
    func reload() async {
        guard let profile = activeProfile ?? profiles.selectedProfile else { return }
        await apply(profile, enable: true)
    }

    /// Checks the config, points the daemon at it and starts or stops it. The
    /// selection only moves once the switch went through.
    private func apply(_ profile: KanataProfile, enable: Bool) async {
        guard KanataDaemon.isInstalled else {
            lastError = "Setup has not been run yet — open Settings → Setup."
            return
        }
        isBusy = true
        defer { isBusy = false }
        let check = await KanataDaemon.check(
            configPath: profile.path, binary: KanataDaemon.kanataBinary(config: config))
        guard check.ok else {
            lastError = "\(profile.displayName) has errors:\n\(check.message)"
            return
        }
        let result = await KanataDaemon.switchTo(
            configPath: profile.path,
            port: config?.port ?? KanataConstants.defaultTCPPort,
            enable: enable)
        guard result.ok else {
            lastError = "Could not switch to \(profile.displayName): \(result.message)"
            await refresh()
            return
        }
        lastError = nil
        profiles.selectedPath = profile.path
        startedAt = enable ? Date() : nil
        await settle()
    }

    // MARK: - Helpers for the UI

    func openLogs() {
        let console = URL(fileURLWithPath: "/System/Applications/Utilities/Console.app")
        let logs = [KanataConstants.errLog, KanataConstants.outLog]
            .filter { FileManager.default.fileExists(atPath: $0.path) }
        guard !logs.isEmpty else {
            lastError = "No kanata logs yet in \(KanataConstants.logDir.path)."
            return
        }
        NSWorkspace.shared.open(logs, withApplicationAt: console, configuration: NSWorkspace.OpenConfiguration())
    }

    /// Opens a profile in the default text editor.
    func edit(_ profile: KanataProfile) {
        Task {
            let r = await Shell.run("/usr/bin/open", ["-t", profile.path])
            if !r.ok { lastError = r.message }
        }
    }

    func reveal(_ profile: KanataProfile) {
        NSWorkspace.shared.activateFileViewerSelecting([profile.url])
    }
}

extension KanataStatus {
    var title: String {
        switch self {
        case .unknown: return "Checking…"
        case .notInstalled: return "Setup required"
        case .stopped: return "Off"
        case .starting: return "Starting…"
        case .running: return "Running"
        case .notResponding: return "Running, but not responding"
        case .failing(let code):
            return code.map { "Keeps stopping (exit code \($0))" } ?? "Enabled, but not running"
        }
    }

    /// A hint for problem states.
    var hint: String? {
        switch self {
        case .notInstalled:
            return "Run the one-time setup to install kanata's background service."
        case .notResponding, .failing:
            return "Usually a missing Input Monitoring or Accessibility permission, or a driver that is not enabled."
        default:
            return nil
        }
    }
}
