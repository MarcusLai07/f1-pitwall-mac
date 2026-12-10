import SwiftUI

/// Race control messages, newest first, with blue flags hidden unless asked for. The drawer's first
/// tab, and the stand-alone RaceControlPanel's content. A port of Panels.tsx RaceControlPanel.
/// New messages slide in at the top; the rest make room.
struct RaceControlList: View {
    let store: PitwallStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let history = store.history
        let showBlue = history.drawer.showBlueFlags
        let shown = showBlue ? history.messages : history.messages.filter { $0.flag != "BLUE" }
        if store.source == .none {
            EmptyNote("No session", symbol: "flag")
        } else if shown.isEmpty {
            EmptyNote("No race control messages", symbol: "flag")
        } else {
            let offset = history.gmtOffset
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(shown) { m in
                        MessageRow(message: m, offset: offset)
                            .equatable()
                            .hoverHighlight()
                            .transition(.asymmetric(insertion: .move(edge: .top).combined(with: .opacity), removal: .opacity))
                    }
                }
                .animation(reduceMotion ? nil : Theme.glide, value: shown.map(\.id))
            }
            .scrollIndicators(.automatic)
        }
    }
}

/// "47 messages · Show blue flags (12)", for the panel's header. `spread` puts the toggle at the
/// far end of the row it's given.
struct RaceControlAccessory: View {
    let store: PitwallStore
    var spread = true

    var body: some View {
        let history = store.history
        let drawer = history.drawer
        let all = history.messages.count
        let blue = history.messages.filter { $0.flag == "BLUE" }.count
        HStack(spacing: 8) {
            if all > 0 {
                Text("\(all) \(all == 1 ? "message" : "messages")")
                    .font(.f1(size: 10.5, weight: .semibold))
                    .foregroundStyle(Theme.dim)
                    .contentTransition(.numericText(value: Double(all)))
                    .animation(Theme.snappy, value: all)
            }
            if spread { Spacer(minLength: 8) }
            if blue > 0 || drawer.showBlueFlags {
                Button {
                    drawer.showBlueFlags.toggle()
                } label: {
                    HStack(spacing: 5) {
                        Circle().fill(Color(hex: "3b82f6")).frame(width: 6, height: 6)
                        Text(drawer.showBlueFlags ? "Hide blue flags" : "Show blue flags (\(blue))")
                            .contentTransition(.numericText(value: Double(blue)))
                    }
                }
                .buttonStyle(ChipToggleStyle(on: drawer.showBlueFlags, tint: Color(hex: "93c5fd")))
                .animation(Theme.snappy, value: blue)
            }
        }
        .frame(maxWidth: spread ? .infinity : nil)
    }
}

/// A small outlined toggle for a panel's header ("Show blue flags")
struct ChipToggleStyle: ButtonStyle {
    var on = false
    var tint: Color = Theme.text

    func makeBody(configuration: Configuration) -> some View {
        ChipBody(configuration: configuration, on: on, tint: tint)
    }

    private struct ChipBody: View {
        let configuration: Configuration
        let on: Bool
        let tint: Color
        @State private var hover = false

        var body: some View {
            configuration.label
                .font(.f1(size: 10.5, weight: .semibold))
                .foregroundStyle(on ? tint : hover ? Theme.text : Theme.muted)
                .padding(.horizontal, 8)
                .frame(height: 20)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(configuration.isPressed ? Theme.pressed : on ? tint.opacity(0.1) : hover ? Theme.hover : .clear)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(on ? tint.opacity(0.45) : hover ? Color.white.opacity(0.16) : Theme.border, lineWidth: 1)
                )
                .scaleEffect(configuration.isPressed ? 0.96 : 1)
                .contentShape(Rectangle())
                .onHover { hover = $0 }
                .animation(Theme.fade, value: hover)
                .animation(Theme.fade, value: on)
                .animation(Theme.snappy, value: configuration.isPressed)
        }
    }
}

private struct MessageRow: View, Equatable {
    let message: RaceMessage
    let offset: Double

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            DrawerFlagDot(color: message.color)
                .padding(.top, 3)
            VStack(alignment: .leading, spacing: 2) {
                Text(message.message)
                    .font(.f1(size: 12.5, weight: .bold))
                    .tracking(0.15)
                    .foregroundStyle(Theme.text)
                    .fixedSize(horizontal: false, vertical: true)
                DrawerRowMeta(clock: message.at.map { Format.trackClock($0, offset: offset) }, lap: message.lap)
            }
            Spacer(minLength: 0)
        }
        .padding(.leading, 12)
        .padding(.trailing, 14)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .overlay(alignment: .bottom) { DrawerRowSeparator() }
    }
}

/// The dim line under a list row's message: the track's clock, then the lap
struct DrawerRowMeta: View {
    var clock: String?
    var lap: Int?
    var extra: String?

    var body: some View {
        HStack(spacing: 6) {
            if let clock {
                Text(clock).font(.timing(11, weight: .semibold)).foregroundStyle(Theme.muted)
            }
            if let lap {
                if clock != nil { Dot() }
                Text("LAP \(lap)").font(.caps(9.5)).tracking(0.8).foregroundStyle(Theme.dim)
            }
            if let extra {
                if clock != nil || lap != nil { Dot() }
                Text(extra).font(.f1(size: 11)).foregroundStyle(Theme.dim)
            }
        }
        .lineLimit(1)
    }

    private struct Dot: View {
        var body: some View { Circle().fill(Theme.faint).frame(width: 3, height: 3) }
    }
}

/// A message's colour as a dot in a soft halo
struct DrawerFlagDot: View {
    let color: Color
    var size: CGFloat = 8

    var body: some View {
        Circle()
            .fill(color.gradient)
            .frame(width: size, height: size)
            .background(Circle().fill(color.opacity(0.18)).frame(width: size + 6, height: size + 6))
            .frame(width: size + 6, height: size + 6)
    }
}

/// A list row's hairline foot
struct DrawerRowSeparator: View {
    var inset: CGFloat = 0

    var body: some View {
        Rectangle().fill(Theme.line).frame(height: 1).padding(.leading, inset)
    }
}

/// A centred note for an empty tab, under a faint symbol
struct EmptyNote: View {
    let text: String
    var symbol: String?

    init(_ text: String, symbol: String? = nil) {
        self.text = text
        self.symbol = symbol
    }

    var body: some View {
        VStack(spacing: 10) {
            if let symbol {
                Image(systemName: symbol)
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(Theme.faint)
            }
            Text(text)
                .font(.f1(size: 12.5))
                .foregroundStyle(Theme.dim)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)
        }
        .padding(.horizontal, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .transition(.opacity)
    }
}

/// A driver's TLA on their team colour, fixed width so lists line up
struct DriverChip: View {
    let num: String
    let store: PitwallStore

    var body: some View {
        let d = store.driver(num)
        let hex = d?.colorHex ?? "808080"
        Text(d?.tla ?? num)
            .font(.f1(size: 11, weight: .bold))
            .tracking(0.3)
            .foregroundStyle(Theme.isLight(hex) ? .black : .white)
            .frame(width: 40, height: 18)
            .background(Color(hex: hex).gradient, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
    }
}

/// A tyre: its compound's colour as a ring, with the letter
struct TyreDot: View {
    let compound: String
    var size: CGFloat = 18

    var body: some View {
        ZStack {
            Circle().fill(Theme.tyre(compound).opacity(0.12))
            Circle().strokeBorder(Theme.tyre(compound), lineWidth: max(1.5, size * 0.14))
            Text(Theme.tyreShort(compound))
                .font(.f1(size: size * 0.5, weight: .heavy))
                .foregroundStyle(Theme.text)
        }
        .frame(width: size, height: size)
    }
}
