import SwiftUI

/// New race control messages popping up, newest at the bottom: flags, safety cars, incidents,
/// deleted laps (not blue flags or sector clears, and only for tabs the drawer isn't showing).
/// Each goes after a few seconds; click one to open its tab. Nothing pops up on a seek or a jump.
/// Place it as an overlay above the drawer. A port of the Toasts in src/drawer/Drawer.tsx: each
/// pops in from a little lower and smaller (the extension's toast-in) and fades as it goes.
struct RaceControlToasts: View {
    let store: PitwallStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// src/styles.css toast-in: 220 ms, cubic-bezier(0.2, 0.8, 0.2, 1)
    static let popIn = Animation.timingCurve(0.2, 0.8, 0.2, 1, duration: 0.22)

    var body: some View {
        let history = store.history
        let drawer = history.drawer
        let offset = history.gmtOffset
        VStack(alignment: .leading, spacing: 6) {
            ForEach(drawer.toasts.reversed()) { t in
                ToastCard(toast: t, offset: offset, open: { drawer.open(t.tab) }, dismiss: { drawer.dismiss(t.id) })
                    .transition(reduceMotion ? .opacity : .asymmetric(
                        insertion: .modifier(active: ToastPop(y: 12, scale: 0.98, opacity: 0), identity: ToastPop()),
                        removal: .modifier(active: ToastPop(y: 0, scale: 0.97, opacity: 0), identity: ToastPop())
                    ))
            }
        }
        .frame(maxWidth: 420, alignment: .leading)
        .animation(Self.popIn, value: drawer.toasts.map(\.id))
    }
}

/// The toast's travel: a little lower and smaller, and see-through, until it's in
private struct ToastPop: ViewModifier {
    var y: CGFloat = 0
    var scale: CGFloat = 1
    var opacity: Double = 1

    func body(content: Content) -> some View {
        content
            .scaleEffect(scale, anchor: .bottom)
            .offset(y: y)
            .opacity(opacity)
    }
}

private struct ToastCard: View {
    let toast: RaceToast
    let offset: Double
    let open: () -> Void
    let dismiss: () -> Void
    @State private var hover = false

    var body: some View {
        let m = toast.message
        HStack(spacing: 0) {
            // The message's colour down the leading edge
            Rectangle()
                .fill(m.color.gradient)
                .frame(width: 4)
            VStack(alignment: .leading, spacing: 3) {
                Text(m.message)
                    .font(.f1(size: 12.5, weight: .bold))
                    .tracking(0.15)
                    .foregroundStyle(Theme.text)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 6) {
                    DrawerRowMeta(clock: m.at.map { Format.trackClock($0, offset: offset) }, lap: m.lap)
                    Spacer(minLength: 4)
                    HStack(spacing: 3) {
                        Text(toast.tab.title.uppercased())
                            .font(.caps(9))
                            .tracking(0.9)
                        Image(systemName: "arrow.up.right")
                            .font(.system(size: 7.5, weight: .bold))
                    }
                    .foregroundStyle(hover ? Theme.muted : Theme.dim)
                }
            }
            .padding(.leading, 12)
            .padding(.trailing, 4)
            .padding(.vertical, 9)
            DismissButton(action: dismiss)
                .padding(.trailing, 4)
        }
        .fixedSize(horizontal: false, vertical: true)
        .background {
            ZStack {
                Color(hex: "18181b").opacity(0.97)
                // The message's colour, faintly, from the edge it's marked on
                LinearGradient(colors: [m.color.opacity(0.12), .clear], startPoint: .leading, endPoint: .init(x: 0.45, y: 0.5))
                LinearGradient(colors: [Color.white.opacity(hover ? 0.05 : 0.03), .clear], startPoint: .top, endPoint: .center)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(hover ? Color(hex: "52525b") : Color(hex: "3f3f46"), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.5), radius: 14, y: 5)
        .contentShape(Rectangle())
        .onTapGesture(perform: open)
        .onHover { hover = $0 }
        .animation(Theme.fade, value: hover)
        .help("Open in the drawer")
    }
}

/// The toast's ×: quiet until the pointer's on it
private struct DismissButton: View {
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(hover ? Theme.text : Theme.dim)
                .frame(width: 22, height: 22)
                .background(Circle().fill(hover ? Color.white.opacity(0.1) : .clear))
                .frame(width: 30, height: 30)
                .contentShape(Rectangle())
        }
        .buttonStyle(SoftPressStyle(scale: 0.88))
        .onHover { hover = $0 }
        .animation(Theme.fade, value: hover)
        .help("Dismiss")
    }
}
