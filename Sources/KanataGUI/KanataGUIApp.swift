import SwiftUI

@main
struct KanataGUIApp: App {
    @State private var model: AppModel

    var body: some Scene {
        // Custom label instead of `MenuBarExtra("kanata", systemImage:)`: the
        // stock symbols could not tell "off" from "on" (see MenuBarIcon).
        MenuBarExtra {
            MenuBarView(model: model)
        } label: {
            MenuBarIconView(model: model)
        }
        .menuBarExtraStyle(.window)
        Settings {
            SettingsView(model: model)
        }
    }

    init() {
        let model = AppModel()
        _model = State(initialValue: model)
        // Query the daemon as part of launch, not only when the menu first
        // opens, so right after a reboot the icon already shows whether
        // kanata is running.
        Task { @MainActor in model.start() }
    }
}
