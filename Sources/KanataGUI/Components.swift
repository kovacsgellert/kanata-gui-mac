import SwiftUI

/// Colored dot + status text (+ hint), used in the menu and in Settings.
struct StatusLine: View {
    let model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Circle().fill(color).frame(width: 7, height: 7)
                Text(text).font(.callout)
            }
            if let hint = model.status.hint {
                Text(hint).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let tail = model.logTail {
                Text(tail)
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(4)
                    .truncationMode(.head)
                    .textSelection(.enabled)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var text: String {
        switch model.status {
        case .running, .starting:
            return [model.status.title, model.activeConfigName].compactMap { $0 }.joined(separator: " · ")
        default:
            return model.status.title
        }
    }

    private var color: Color {
        switch model.status {
        case .running: return .green
        case .starting, .unknown: return .yellow
        case .stopped: return .secondary
        case .notInstalled, .notResponding, .failing: return .orange
        }
    }
}

/// The last operation's error, dismissable.
struct ErrorBanner: View {
    let model: AppModel

    var body: some View {
        if let error = model.lastError, !error.isEmpty {
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .accessibilityHidden(true)
                Text(error)
                    .font(.caption)
                    .lineLimit(8)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button {
                    model.lastError = nil
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Dismiss error")
            }
            .padding(8)
            .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
        }
    }
}

/// Full-width menu row with a hover highlight, like native menus and the
/// Control Center panels.
struct MenuRowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        MenuRow(configuration: configuration)
    }

    private struct MenuRow: View {
        let configuration: ButtonStyleConfiguration
        @Environment(\.isEnabled) private var isEnabled
        @State private var hovering = false

        var body: some View {
            configuration.label
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .contentShape(Rectangle())
                .background(
                    RoundedRectangle(cornerRadius: 5)
                        .fill(Color.primary.opacity(hovering && isEnabled ? (configuration.isPressed ? 0.16 : 0.09) : 0))
                )
                .foregroundStyle(isEnabled ? .primary : .tertiary)
                .onHover { hovering = $0 }
        }
    }
}
