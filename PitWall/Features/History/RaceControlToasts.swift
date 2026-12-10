import SwiftUI

/// New race control messages popping up, newest at the bottom: flags, safety cars, incidents,
/// deleted laps (not blue flags or sector clears, and only for tabs the drawer isn't showing).
/// Each goes after a few seconds; click one to open its tab. Nothing pops up on a seek or a jump.
/// Place it as an overlay above the drawer. A port of the Toasts in src/drawer/Drawer.tsx.
struct RaceControlToasts: View {
    let store: PitwallStore

    var body: some View {
        let history = store.history
        let drawer = history.drawer
        let offset = history.gmtOffset
        VStack(alignment: .leading, spacing: 6) {
            ForEach(drawer.toasts.reversed()) { t in
                ToastCard(toast: t, offset: offset, open: { drawer.open(t.tab) }, dismiss: { drawer.dismiss(t.id) })
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .frame(maxWidth: 420)
        .animation(.easeOut(duration: 0.22), value: drawer.toasts.map(\.id))
    }
}

private struct ToastCard: View {
    let toast: RaceToast
    let offset: Double
    let open: () -> Void
    let dismiss: () -> Void

    var body: some View {
        let m = toast.message
        HStack(spacing: 0) {
            Rectangle().fill(m.color).frame(width: 6)
            VStack(alignment: .leading, spacing: 2) {
                Text(m.message)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(Color(hex: "f4f4f5"))
                    .fixedSize(horizontal: false, vertical: true)
                (Text(meta).foregroundColor(Theme.muted) + Text((meta.isEmpty ? "" : " · ") + toast.tab.title).foregroundColor(Theme.dim))
                    .font(.timing(11, weight: .regular))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            Spacer(minLength: 0)
            Button(action: dismiss) {
                Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).foregroundStyle(Theme.dim)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Dismiss")
        }
        .fixedSize(horizontal: false, vertical: true)
        .background(Color(hex: "18181b").opacity(0.97), in: RoundedRectangle(cornerRadius: 8))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color(hex: "3f3f46"), lineWidth: 1))
        .shadow(color: .black.opacity(0.5), radius: 12, y: 4)
        .contentShape(Rectangle())
        .onTapGesture(perform: open)
        .help("Open in the drawer")
    }

    private var meta: String {
        var parts: [String] = []
        if let at = toast.message.at { parts.append(Format.trackClock(at, offset: offset)) }
        if let lap = toast.message.lap { parts.append("Lap \(lap)") }
        return parts.joined(separator: " · ")
    }
}
