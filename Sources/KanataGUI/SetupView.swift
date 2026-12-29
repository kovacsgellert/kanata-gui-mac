import AppKit
import SwiftUI

struct SetupView: View {
    let model: AppModel
    @State private var showCustomVersions = false
    @State private var confirmUninstall = false

    private var setup: SetupModel { model.setup }

    var body: some View {
        Form {
            Section {
                Text("Installs kanata, the Karabiner driver and a background service that runs kanata as root, so the menu-bar switch works without a password. Asks for an administrator password once.")
                    .font(.callout).foregroundStyle(.secondary)
            }

            Section {
                ForEach(setup.checks) { check in
                    CheckRow(check: check)
                }
                if setup.checks.isEmpty {
                    ProgressView().controlSize(.small)
                }
            } header: {
                HStack {
                    Text("Status")
                    Spacer()
                    Button("Re-check") { Task { await setup.recheck() } }
                        .buttonStyle(.borderless)
                        .disabled(setup.isRunning)
                }
            }

            Section("Install") {
                LabeledContent("Versions") {
                    Text("kanata \(setup.kanataVersion) + driver \(setup.driverVersion)")
                        .foregroundStyle(.secondary)
                }
                DisclosureGroup("Custom versions", isExpanded: $showCustomVersions) {
                    VersionFields(setup: setup)
                }
                HStack {
                    Button(setup.isRunning ? "Running…" : (setup.isComplete ? "Install Again" : "Install")) {
                        Task {
                            if await setup.install() { await afterSetupChange() }
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(setup.isRunning || setup.versionProblem != nil)
                    if setup.isRunning { ProgressView().controlSize(.small) }
                    Spacer()
                }
                if !setup.log.isEmpty {
                    ScrollViewReader { proxy in
                        ScrollView {
                            Text(setup.log)
                                .font(.system(.caption, design: .monospaced))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Color.clear.frame(height: 1).id("end")
                        }
                        .frame(height: 140)
                        .onChange(of: setup.log) { proxy.scrollTo("end") }
                    }
                }
            }

            Section {
                if let path = setup.kanataPath {
                    LabeledContent("kanata binary") {
                        HStack {
                            Text(path.abbreviatingHome)
                                .lineLimit(1).truncationMode(.middle)
                                .textSelection(.enabled)
                            Button("Copy") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(path, forType: .string)
                            }
                            Button("Show in Finder") {
                                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
                            }
                        }
                    }
                }
                HStack {
                    Button(SystemSettingsPane.inputMonitoring.title) { SystemSettingsPane.inputMonitoring.open() }
                    Button(SystemSettingsPane.accessibility.title) { SystemSettingsPane.accessibility.open() }
                }
            } header: {
                Text("Permissions")
            } footer: {
                Text("macOS does not let apps grant these. Add the kanata binary above under both Input Monitoring and Accessibility (press ⇧⌘G in the file picker to paste its path). Replacing the binary — reinstalling, or an upgrade — needs the grants again: toggle them off and on if keys stop responding.")
            }

            Section {
                HStack {
                    Text("Remove the background service, the sudoers rule and kanata's root-owned copy. Profiles and the Karabiner driver stay.")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Uninstall…", role: .destructive) { confirmUninstall = true }
                        .disabled(setup.isRunning || model.status == .notInstalled)
                }
            }
        }
        .formStyle(.grouped)
        .task { await setup.recheck() }
        .confirmationDialog("Remove kanata's background service?", isPresented: $confirmUninstall) {
            Button("Uninstall", role: .destructive) {
                Task {
                    if await setup.uninstall() { await afterSetupChange() }
                }
            }
        } message: {
            Text("kanata stops and no longer starts with your Mac. You can run Install again any time.")
        }
    }

    private func afterSetupChange() async {
        model.profiles.rescan()
        await model.refresh()
    }
}

private struct CheckRow: View {
    let check: SetupCheck

    var body: some View {
        HStack(alignment: .top) {
            Image(systemName: icon)
                .foregroundStyle(color)
                .accessibilityLabel(accessibilityState)
            VStack(alignment: .leading, spacing: 2) {
                Text(check.title)
                Text(check.detail)
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            Spacer()
            if let pane = check.action {
                Button(pane.title) { pane.open() }
            }
        }
        .padding(.vertical, 2)
    }

    private var icon: String {
        switch check.state {
        case .ok: return "checkmark.circle.fill"
        case .missing: return "circle"
        case .warning: return "exclamationmark.triangle.fill"
        }
    }

    private var color: Color {
        switch check.state {
        case .ok: return .green
        case .missing: return .secondary
        case .warning: return .orange
        }
    }

    private var accessibilityState: String {
        switch check.state {
        case .ok: return "Done"
        case .missing: return "Not done"
        case .warning: return "Warning"
        }
    }
}

private struct VersionFields: View {
    @Bindable var setup: SetupModel

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            LabeledContent("kanata") {
                TextField("kanata", text: $setup.kanataVersion, prompt: Text(KanataVersions.defaultKanata))
                    .labelsHidden().frame(width: 160)
            }
            LabeledContent("Karabiner driver") {
                TextField("driver", text: $setup.driverVersion, prompt: Text(KanataVersions.defaultDriver))
                    .labelsHidden().frame(width: 160)
            }
            if let problem = setup.versionProblem {
                Text(problem).font(.caption).foregroundStyle(.red)
            } else {
                Text("kanata up to 1.12 needs driver v6.x; kanata 1.13 and later needs v8.x or v9.x.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Button("Use Recommended") {
                setup.kanataVersion = KanataVersions.defaultKanata
                setup.driverVersion = KanataVersions.defaultDriver
            }
        }
        .padding(.top, 4)
    }
}
