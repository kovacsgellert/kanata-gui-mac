import Foundation
import Observation
import ServiceManagement

/// "Start KanataGUI at login", backed by SMAppService.
///
/// The system's login-item state is the source of truth, so turning it off in
/// System Settings → Login Items sticks. The app registers itself once, on the
/// very first launch; it never re-registers behind the user's back.
@MainActor
@Observable
final class LoginItem {
    private(set) var status: SMAppService.Status = SMAppService.mainApp.status
    private(set) var error: String?

    /// On, or registered and waiting for the user's approval.
    var isOn: Bool { status == .enabled || status == .requiresApproval }
    var needsApproval: Bool { status == .requiresApproval }

    func refresh() {
        status = SMAppService.mainApp.status
    }

    func set(_ on: Bool) {
        do {
            if on {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            error = nil
        } catch {
            // Registering needs a bundled .app; it fails under `swift run`.
            self.error = error.localizedDescription
        }
        refresh()
    }

    func openSystemSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }

    /// Registers the login item on first launch only.
    func registerOnFirstLaunch(_ preferences: Preferences) {
        guard !preferences.didRegisterLoginItem else { return }
        if status != .enabled { set(true) }
        preferences.didRegisterLoginItem = true
    }
}

/// The app's own settings, in ~/Library/Application Support/kanata-gui/settings.json.
@MainActor
@Observable
final class Preferences {
    private struct Stored: Codable {
        var didRegisterLoginItem: Bool?
        /// Written by versions up to 0.1.4, which registered on every launch.
        var startAtLogin: Bool?
        var startKanataOnLaunch: Bool?
    }

    private let file: URL
    private var stored: Stored

    init(file: URL = KanataConstants.settingsFile) {
        self.file = file
        stored = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(Stored.self, from: $0) }
            ?? Stored()
    }

    /// Turn kanata on whenever the app starts (so at login, with the login item).
    var startKanataOnLaunch: Bool {
        get { stored.startKanataOnLaunch ?? false }
        set { stored.startKanataOnLaunch = newValue; save() }
    }

    /// Users of versions up to 0.1.4 (`startAtLogin`) already went through
    /// this; their setting is left alone.
    var didRegisterLoginItem: Bool {
        get { stored.didRegisterLoginItem == true || stored.startAtLogin != nil }
        set { stored.didRegisterLoginItem = newValue; save() }
    }

    /// Sets the default once: on for users whose kanata was set to start at
    /// boot (the behaviour before 0.2.1), off otherwise.
    func migrateStartKanata(wasOn: Bool) {
        guard stored.startKanataOnLaunch == nil else { return }
        startKanataOnLaunch = wasOn
    }

    private func save() {
        try? FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? encoder.encode(stored).write(to: file, options: .atomic)
    }
}
