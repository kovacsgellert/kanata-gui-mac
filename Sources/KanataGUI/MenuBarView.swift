import SwiftUI

/// Control-Center-style panel (like the Wi-Fi dropdown): real switch and
/// status at the top, profile list, footer actions. Shown via
/// `.menuBarExtraStyle(.window)`, which is what allows an actual Toggle
/// switch — menu-style extras only render checkmarks.
struct MenuBarView: View {
    let model: AppModel
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            header
            ErrorBanner(model: model)

            Divider()

            if model.status == .notInstalled {
                Button {
                    showSettings(.setup)
                } label: {
                    Label("Set Up kanata…", systemImage: "wrench.and.screwdriver")
                }
                .buttonStyle(MenuRowButtonStyle())
            } else {
                profileList
            }

            Divider()

            VStack(spacing: 0) {
                if model.isInstalled {
                    Button("Reload Config") { Task { await model.reload() } }
                        .disabled(!model.isEnabled || model.isBusy)
                        .help("Restart kanata so it picks up changes to the profile file")
                    Button("Show Log") { model.openLogs() }
                }
                Button("Settings…") { showSettings(nil) }
                Button {
                    NSApplication.shared.terminate(nil)
                } label: {
                    HStack {
                        Text("Quit KanataGUI")
                        Spacer()
                        Text("⌘Q").foregroundStyle(.secondary)
                    }
                }
                .keyboardShortcut("q", modifiers: .command)
            }
            .buttonStyle(MenuRowButtonStyle())
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 12)
        .frame(width: 300)
        .task {
            // Pick up .kbd files added or removed while the app was running, and
            // re-check the daemon: it may have crashed or been switched since.
            model.profiles.rescan()
            await model.refresh()
        }
    }

    private var header: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Kanata").font(.headline)
                StatusLine(model: model)
            }
            Spacer()
            if model.isBusy {
                ProgressView().controlSize(.small)
            }
            Toggle("Kanata", isOn: Binding(
                get: { model.isEnabled },
                set: { on in Task { await model.setEnabled(on) } }
            ))
            .toggleStyle(.switch)
            .labelsHidden()
            .disabled(!model.isInstalled || model.isBusy)
            .accessibilityLabel("Kanata")
        }
        .padding(.horizontal, 8)
    }

    @ViewBuilder
    private var profileList: some View {
        Text("Profiles")
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 8)
        if model.profiles.profiles.isEmpty {
            Text("No .kbd profiles yet.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
            Button("Add Profiles…") { showSettings(.profiles) }
                .buttonStyle(MenuRowButtonStyle())
        }
        VStack(spacing: 0) {
            ForEach(model.profiles.profiles) { profile in
                let selected = profile.id == (model.activeProfile ?? model.profiles.selectedProfile)?.id
                Button {
                    Task { await model.select(profile) }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "checkmark")
                            .opacity(selected ? 1 : 0)
                            .accessibilityHidden(true)
                        Text(profile.displayName).lineLimit(1).truncationMode(.middle)
                    }
                }
                .disabled(model.isBusy)
                .help(profile.path.abbreviatingHome)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .buttonStyle(MenuRowButtonStyle())
    }

    /// Not `SettingsLink`: opening Settings from a menu-bar agent leaves the
    /// app inactive, which parks the window behind other apps with no way to
    /// bring it forward. `openSettings()` lets us activate the app in the same
    /// breath (see SettingsWindowPresenter).
    private func showSettings(_ tab: SettingsTab?) {
        if let tab { model.settingsTab = tab }
        openSettings()
        SettingsWindowPresenter.present()
    }
}
