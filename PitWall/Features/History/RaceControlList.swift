import SwiftUI

/// Race control messages, newest first, with blue flags hidden unless asked for. The drawer's first
/// tab, and the stand-alone RaceControlPanel's content. A port of Panels.tsx RaceControlPanel.
struct RaceControlList: View {
    let store: PitwallStore

    var body: some View {
        let history = store.history
        let showBlue = history.drawer.showBlueFlags
        let shown = showBlue ? history.messages : history.messages.filter { $0.flag != "BLUE" }
        if store.source == .none {
            EmptyNote("No session")
        } else if shown.isEmpty {
            EmptyNote("No race control messages")
        } else {
            let offset = history.gmtOffset
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(shown) { m in
                        MessageRow(message: m, offset: offset).equatable()
                        Divider().overlay(Theme.border.opacity(0.5))
                    }
                }
            }
        }
    }
}

/// "47 messages · Show blue flags (12)", for the panel's header
struct RaceControlAccessory: View {
    let store: PitwallStore

    var body: some View {
        let history = store.history
        let drawer = history.drawer
        let all = history.messages.count
        let blue = history.messages.filter { $0.flag == "BLUE" }.count
        HStack(spacing: 8) {
            if all > 0 {
                Text("\(all) \(all == 1 ? "message" : "messages")").font(.system(size: 10.5)).foregroundStyle(Theme.dim)
            }
            if blue > 0 || drawer.showBlueFlags {
                Button(drawer.showBlueFlags ? "Hide blue flags" : "Show blue flags (\(blue))") {
                    drawer.showBlueFlags.toggle()
                }
                .buttonStyle(.borderless)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(drawer.showBlueFlags ? Color(hex: "93c5fd") : Theme.muted)
            }
        }
    }
}

private struct MessageRow: View, Equatable {
    let message: RaceMessage
    let offset: Double

    var body: some View {
        HStack(alignment: .top, spacing: 9) {
            Circle()
                .fill(message.color)
                .frame(width: 8, height: 8)
                .padding(.top, 4)
            VStack(alignment: .leading, spacing: 2) {
                Text(message.message)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(Color(hex: "f4f4f5"))
                    .fixedSize(horizontal: false, vertical: true)
                Text(meta)
                    .font(.timing(11, weight: .regular))
                    .foregroundStyle(Theme.muted)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
    }

    private var meta: String {
        var parts: [String] = []
        if let at = message.at { parts.append(Format.trackClock(at, offset: offset)) }
        if let lap = message.lap { parts.append("Lap \(lap)") }
        return parts.joined(separator: " · ")
    }
}

/// A centred grey note for an empty tab
struct EmptyNote: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.system(size: 13))
            .foregroundStyle(Theme.dim)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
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
            .font(.system(size: 11, weight: .bold))
            .foregroundStyle(Theme.isLight(hex) ? .black : .white)
            .frame(width: 40)
            .padding(.vertical, 1)
            .background(Color(hex: hex), in: RoundedRectangle(cornerRadius: 3))
    }
}

/// A tyre: its compound's colour as a ring, with the letter
struct TyreDot: View {
    let compound: String
    var size: CGFloat = 18

    var body: some View {
        ZStack {
            Circle().strokeBorder(Theme.tyre(compound), lineWidth: max(1.5, size * 0.14))
            Text(Theme.tyreShort(compound)).font(.system(size: size * 0.5, weight: .heavy))
        }
        .frame(width: size, height: size)
    }
}
