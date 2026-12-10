import AppKit
import SwiftUI

/// The header's Update button, there while a newer release is out. Its popover shows what's new
/// and installs it.
struct UpdateButton: View {
    private var updater: Updater { Updater.shared }

    var body: some View {
        if updater.release != nil {
            Button { updater.presenting = true } label: {
                HStack(spacing: 7) {
                    PulseDot(color: Theme.green, size: 6)
                    Text("Update")
                }
            }
            .buttonStyle(PillButtonStyle())
            .help("Pit Wall \(updater.release?.version ?? "") is out")
            .popover(isPresented: Binding(get: { updater.presenting }, set: { updater.presenting = $0 }), arrowEdge: .bottom) {
                UpdatePopover()
            }
            .transition(.scale(scale: 0.9).combined(with: .opacity))
        }
    }
}

struct UpdatePopover: View {
    private var updater: Updater { Updater.shared }

    var body: some View {
        let release = updater.release
        VStack(alignment: .leading, spacing: 0) {
            SeasonPopoverHeader(title: "Update", detail: release.map { "Pit Wall \($0.version) · you have \(updater.current)" }) {}
            ScrollView {
                Text(notes(release?.notes ?? ""))
                    .font(.f1(size: 12.5))
                    .foregroundStyle(Theme.muted)
                    .lineSpacing(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                    .padding(14)
            }
            .frame(maxHeight: 240)
            .fixedSize(horizontal: false, vertical: true)
            Rectangle().fill(Theme.line).frame(height: 1)
            footer(release)
                .padding(14)
        }
        .frame(width: 360)
        .background(PanelBackground())
        .animation(Theme.fade, value: updater.phase)
    }

    @ViewBuilder private func footer(_ release: Updater.Release?) -> some View {
        switch updater.phase {
        case .downloading(let done):
            VStack(alignment: .leading, spacing: 8) {
                Text("Downloading… \(Int(done * 100))%")
                    .font(.f1(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.muted)
                ProgressView(value: done).tint(Theme.red)
            }
        case .installing:
            HStack(spacing: 8) {
                PulseDot(color: Theme.amber, size: 6)
                Text("Installing, then Pit Wall reopens…")
                    .font(.f1(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.muted)
            }
        default:
            VStack(alignment: .leading, spacing: 10) {
                if case .failed(let message) = updater.phase {
                    Text(message)
                        .font(.f1(size: 12))
                        .foregroundStyle(Theme.danger)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 8) {
                    if let page = release?.page {
                        Button("On GitHub") { NSWorkspace.shared.open(page) }
                            .buttonStyle(PillButtonStyle())
                    }
                    Spacer(minLength: 0)
                    Button(isFailed ? "Try Again" : "Install and Relaunch") {
                        updater.dismissFailure()
                        updater.install()
                    }
                    .buttonStyle(PillButtonStyle(prominent: true))
                    .keyboardShortcut(.defaultAction)
                }
            }
        }
    }

    private var isFailed: Bool {
        if case .failed = updater.phase { true } else { false }
    }

    /// The release notes, with their Markdown (bold, code, links) shown as such
    private func notes(_ text: String) -> AttributedString {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return AttributedString("No notes for this release.") }
        return (try? AttributedString(markdown: trimmed, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(trimmed)
    }
}

/// Pit Wall → Check for Updates…
struct UpdateCommands: Commands {
    var body: some Commands {
        CommandGroup(after: .appInfo) {
            Button("Check for Updates…") {
                Task { @MainActor in
                    let updater = Updater.shared
                    await updater.check(quietly: false)
                    switch updater.phase {
                    case .available:
                        updater.presenting = true
                    case .upToDate:
                        alert("You're up to date", "Pit Wall \(updater.current) is the newest version.")
                    case .failed(let message):
                        alert("Couldn't check for updates", message)
                    default:
                        break
                    }
                    updater.settle()
                }
            }
        }
    }

    @MainActor private func alert(_ title: String, _ text: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.runModal()
    }
}
