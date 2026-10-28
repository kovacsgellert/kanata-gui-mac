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
    func registerOnFirstLaunch() {
        let file = KanataConstants.settingsFile
        struct Stored: Codable {
            var didRegisterLoginItem: Bool?
            /// Written by versions up to 0.1.4, which registered on every launch.
            var startAtLogin: Bool?
        }
        let stored = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(Stored.self, from: $0) }
        // Existing users already went through this; leave their setting alone.
        guard stored?.didRegisterLoginItem != true, stored?.startAtLogin == nil else {
            if stored?.didRegisterLoginItem != true { markDone(file) }
            return
        }
        if status != .enabled { set(true) }
        markDone(file)
    }

    private func markDone(_ file: URL) {
        try? FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(["didRegisterLoginItem": true]).write(to: file, options: .atomic)
    }
}
