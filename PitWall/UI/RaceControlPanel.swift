import SwiftUI

/// Race control messages, newest first
struct RaceControlPanel: View {
    let store: PitwallStore

    var body: some View {
        let messages = TimingModel.raceControl(store.state)
        let offset = Format.gmtOffset(store.state["SessionInfo"]?["GmtOffset"]?.string ?? store.session?.gmtOffset)
        Panel("Race control") {
            if messages.isEmpty {
                Text(store.source == .none ? "No session" : "No messages yet")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.muted)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(messages) { m in
                            HStack(alignment: .top, spacing: 8) {
                                Circle()
                                    .fill(flagColor(m))
                                    .frame(width: 7, height: 7)
                                    .padding(.top, 5)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(m.message)
                                        .font(.system(size: 12))
                                        .foregroundStyle(.white)
                                        .fixedSize(horizontal: false, vertical: true)
                                    HStack(spacing: 6) {
                                        if let utc = m.utc { Text(Format.trackClock(utc, offset: offset)) }
                                        if let lap = m.lap { Text("Lap \(lap)") }
                                    }
                                    .font(.timing(10))
                                    .foregroundStyle(Theme.dim)
                                }
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            Divider().overlay(Theme.border.opacity(0.5))
                        }
                    }
                }
            }
        }
    }

    private func flagColor(_ m: TimingModel.RaceControlMessage) -> Color {
        switch m.flag {
        case "GREEN", "CLEAR": Theme.green
        case "YELLOW", "DOUBLE YELLOW": Theme.yellow
        case "RED": Color(hex: "ef4444")
        case "BLUE": Color(hex: "3b82f6")
        case "CHEQUERED": .white
        default: m.category == "SafetyCar" ? Theme.amber : Theme.faint
        }
    }
}
