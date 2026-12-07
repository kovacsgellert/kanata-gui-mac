import AppKit
import SwiftUI

struct SettingsView: View {
    @Bindable var model: AppModel

    var body: some View {
        TabView(selection: $model.settingsTab) {
            GeneralTab(model: model)
                .tabItem { Label("General", systemImage: "gearshape") }
                .tag(SettingsTab.general)
            ProfilesTab(model: model)
                .tabItem { Label("Profiles", systemImage: "keyboard") }
                .tag(SettingsTab.profiles)
            SetupView(model: model)
                .tabItem { Label("Setup", systemImage: "wrench.and.screwdriver") }
                .tag(SettingsTab.setup)
        }
        .frame(width: 620, height: 520)
        // Belt and braces for the menu-bar panel's "Settings…": the window is
        // created asynchronously after `openSettings()`, so the activation done
        // there can land before it exists. Doing it again now that the window is
        // on screen is what actually lifts it above other apps.
        .onAppear { SettingsWindowPresenter.present() }
    }
}

private struct GeneralTab: View {
    let model: AppModel

    var body: some View {
        Form {
            if model.lastError != nil {
                Section { ErrorBanner(model: model) }
            }

            Section("Kanata") {
                Toggle(isOn: Binding(
                    get: { model.isEnabled },
                    set: { on in Task { await model.setEnabled(on) } }
                )) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Enable kanata")
                        StatusLine(model: model)
                    }
                }
                .toggleStyle(.switch)
                .disabled(!model.isInstalled || model.isBusy)

                if model.status == .notInstalled {
                    Button("Open Setup") { model.settingsTab = .setup }
                } else if model.status.isProblem {
                    HStack {
                        Button("Show Log") { model.openLogs() }
                        Button("Check Setup") { model.settingsTab = .setup }
                    }
                }
                Text("kanata stays on until you turn it off or restart your Mac, even if you quit KanataGUI.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            if model.binaryIsUnsafe, let path = model.config?.binaryPath {
                Section {
                    Label {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("kanata runs as root from \(path.abbreviatingHome), which apps running under your account can replace.")
                            Text("Run Install in Setup to switch to a root-owned copy. You will need to grant Input Monitoring and Accessibility to the new copy once.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    } icon: {
                        Image(systemName: "lock.trianglebadge.exclamationmark").foregroundStyle(.orange)
                    }
                    Button("Open Setup") { model.settingsTab = .setup }
                }
            }

            Section {
                Toggle("Start KanataGUI at login", isOn: Binding(
                    get: { model.loginItem.isOn },
                    set: { model.loginItem.set($0) }
                ))
                .toggleStyle(.switch)
                Toggle("Turn on kanata when KanataGUI starts", isOn: Binding(
                    get: { model.preferences.startKanataOnLaunch },
                    set: { model.preferences.startKanataOnLaunch = $0 }
                ))
                .toggleStyle(.switch)
                if model.loginItem.needsApproval {
                    HStack {
                        Text("Waiting for your approval in System Settings → Login Items.")
                            .font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button("Open Login Items") { model.loginItem.openSystemSettings() }
                    }
                }
                if let error = model.loginItem.error {
                    Text("Could not change the login item: \(error)")
                        .font(.caption).foregroundStyle(.red)
                }
            } header: {
                Text("Startup")
            } footer: {
                Text("With both on, kanata starts when you log in.")
            }
        }
        .formStyle(.grouped)
        .onAppear { model.loginItem.refresh() }
    }
}

private struct ProfilesTab: View {
    let model: AppModel

    private var store: ProfileStore { model.profiles }

    var body: some View {
        Form {
            if model.lastError != nil {
                Section { ErrorBanner(model: model) }
            }

            Section {
                if store.profiles.isEmpty {
                    Text("No profiles yet. Add .kbd files or a folder below, or put them in ~/.config/kanata.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                ForEach(store.profiles) { profile in
                    ProfileRow(model: model, profile: profile)
                }
            } header: {
                Text("Profiles")
            } footer: {
                Text("Click a profile to switch to it. Files are used where they are, so edits and `include` paths keep working; use Reload Config in the menu after editing.")
            }

            if !store.hiddenProfiles.isEmpty {
                Section("Hidden") {
                    ForEach(store.hiddenProfiles) { profile in
                        HStack {
                            VStack(alignment: .leading) {
                                Text(profile.displayName)
                                Text(profile.path.abbreviatingHome)
                                    .font(.caption).foregroundStyle(.secondary)
                                    .lineLimit(1).truncationMode(.middle)
                            }
                            Spacer()
                            Button("Show") { store.unhide(profile) }
                        }
                    }
                }
            }

            Section {
                ForEach(store.defaultFolders, id: \.path) { folder in
                    LabeledContent(folder.path.abbreviatingHome) {
                        Text("default").font(.caption).foregroundStyle(.secondary)
                    }
                }
                ForEach(store.extraFolders, id: \.self) { path in
                    LabeledContent(path.abbreviatingHome) {
                        Button {
                            store.removeFolder(path)
                        } label: {
                            Image(systemName: "minus.circle")
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Remove folder \(path)")
                    }
                }
            } header: {
                Text("Folders")
            } footer: {
                Text(".kbd files directly in these folders, or one level below, show up automatically.")
            }

            Section {
                HStack {
                    Button("Add Files…") { pickFiles() }
                    Button("Add Folder…") { pickFolder() }
                    Spacer()
                    Button("Rescan") { store.rescan() }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear { store.rescan() }
    }

    private func pickFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.init(filenameExtension: "kbd") ?? .plainText]
        panel.prompt = "Add"
        if panel.runModal() == .OK { store.addFiles(panel.urls) }
    }

    private func pickFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.prompt = "Add Folder"
        if panel.runModal() == .OK, let url = panel.url { store.addFolder(url) }
    }
}

private struct ProfileRow: View {
    let model: AppModel
    let profile: KanataProfile

    private var isActive: Bool {
        profile.id == (model.activeProfile ?? model.profiles.selectedProfile)?.id
    }

    var body: some View {
        HStack {
            Button {
                Task { await model.select(profile) }
            } label: {
                HStack {
                    Image(systemName: "checkmark")
                        .opacity(isActive ? 1 : 0)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(profile.displayName)
                        Text(profile.path.abbreviatingHome)
                            .font(.caption).foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.middle)
                    }
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(model.isBusy)
            .accessibilityAddTraits(isActive ? .isSelected : [])

            Menu {
                actions
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("Actions for \(profile.displayName)")
        }
        .contextMenu { actions }
    }

    @ViewBuilder
    private var actions: some View {
        Button("Edit") { model.edit(profile) }
        Button("Show in Finder") { model.reveal(profile) }
        Divider()
        Button(profile.source == .added ? "Remove from List" : "Hide") {
            model.profiles.remove(profile)
        }
    }
}
