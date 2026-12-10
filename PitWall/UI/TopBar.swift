import SwiftUI

/// The header: session, time remaining and laps, track status, track and local time, weather,
/// where the data comes from, and the Calendar, Championship and Sessions buttons. Between
/// sessions it looks ahead to the next one (Features/Season).
struct TopBar: View {
    let store: PitwallStore
    @Binding var showSessions: Bool

    var body: some View {
        let next = store.isBetweenSessions ? SeasonSchedule.shared.next : nil
        HStack(spacing: 18) {
            HStack(spacing: 7) {
                RoundedRectangle(cornerRadius: 1.5).fill(Theme.red).frame(width: 4, height: 16)
                Text("PIT WALL").font(.system(size: 13, weight: .heavy)).tracking(1)
            }

            if let next { NextSessionTitle(next: next) } else { sessionTitle }

            Spacer(minLength: 8)

            if let next {
                NextSessionClock(next: next)
                Spacer(minLength: 8)
            } else if store.source != .none {
                SessionClock(store: store)
                Spacer(minLength: 8)
            }
            if store.source != .none {
                WeatherStrip(weather: store.header.weather)
            }

            SourceChip(store: store)

            SeasonButtons(store: store)

            Button {
                showSessions = true
            } label: {
                Label("Sessions", systemImage: "list.bullet.rectangle")
                    .font(.system(size: 12, weight: .semibold))
            }
            .buttonStyle(.bordered)
            .keyboardShortcut("o", modifiers: .command)
        }
        .padding(.leading, 80) // the window's traffic lights sit over the bar
        .padding(.trailing, 12)
        .frame(height: 38)
        .background(Theme.panel)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.border).frame(height: 1) }
        .task { SeasonSchedule.shared.start(account: store.account) }
    }

    @ViewBuilder private var sessionTitle: some View {
        let meeting = store.header.meeting ?? store.session?.meetingName
        let name = store.header.name ?? store.session?.name
        if let meeting {
            VStack(alignment: .leading, spacing: 0) {
                Text(meeting).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                if let name { Text(name).font(.system(size: 11)).foregroundStyle(Theme.muted).lineLimit(1) }
            }
        }
    }
}

/// Time remaining (and laps in races), the track status, and the track's and your clocks.
/// Ticks once a second.
private struct SessionClock: View {
    let store: PitwallStore

    var body: some View {
        let h = store.header
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            let now = store.trackNow()
            let offset = Format.gmtOffset(h.gmtOffset ?? store.session?.gmtOffset)
            HStack(spacing: 18) {
                if let clock = h.clock {
                    Field(label: "Remaining", value: Format.duration(clock.remaining(at: now)))
                }
                if let lap = h.lap, let total = h.totalLaps {
                    Field(label: "Lap", value: "\(lap) / \(total)")
                }
                if let status = Theme.trackStatus(h.trackStatus) {
                    Text(status.label.uppercased())
                        .font(.system(size: 10.5, weight: .bold))
                        .tracking(0.6)
                        .foregroundStyle(status.color)
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .background(status.color.opacity(0.14), in: RoundedRectangle(cornerRadius: 4))
                }
                Field(label: "Track time", value: Format.trackClock(now, offset: offset))
                Field(label: "Your time", value: Format.localClock(now))
            }
        }
    }
}

private struct Field: View {
    let label: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(label.uppercased()).font(.system(size: 9, weight: .semibold)).tracking(0.5).foregroundStyle(Theme.dim)
            Text(value).font(.timing(14, weight: .semibold))
        }
    }
}

private struct WeatherStrip: View {
    let weather: WeatherSnapshot?

    var body: some View {
        if let w = weather {
            HStack(spacing: 10) {
                if let air = w.air { item("thermometer.medium", "\(Int(air.rounded()))°") }
                if let track = w.track { item("road.lanes", "\(Int(track.rounded()))°") }
                if let wind = w.wind { item("wind", String(format: "%.1f m/s", wind)) }
                if w.rain { item("cloud.rain.fill", "Rain") }
            }
            .font(.timing(12))
            .foregroundStyle(Theme.muted)
            .help("Air · track temperature, wind")
        }
    }

    private func item(_ symbol: String, _ text: String) -> some View {
        HStack(spacing: 3) {
            Image(systemName: symbol).font(.system(size: 11))
            Text(text)
        }
    }
}

/// What the board shows and where it comes from. Click it for the live delay and the topics F1 sends.
private struct SourceChip: View {
    let store: PitwallStore
    @State private var open = false

    var body: some View {
        Button { open.toggle() } label: {
            HStack(spacing: 6) {
                Circle().fill(dotColor).frame(width: 7, height: 7)
                Text(label).font(.system(size: 11.5, weight: .medium)).lineLimit(1)
            }
            .padding(.horizontal, 9).padding(.vertical, 4)
            .background(Theme.secondary, in: Capsule())
        }
        .buttonStyle(.plain)
        .popover(isPresented: $open, arrowEdge: .bottom) { details.padding(14).frame(width: 300) }
    }

    private var label: String {
        switch store.source {
        case .none: return store.account.isSignedIn ? "No session · F1 TV" : "No session"
        case .live:
            switch store.status {
            case .connecting: return "Connecting to F1…"
            case .waiting: return "Live · waiting for a session"
            case .offline: return "Offline"
            case .error: return "Live · error"
            default:
                let via = store.feed?.withToken == true ? "F1 TV" : "free feed"
                return store.liveDelay > 0 ? "Live · \(via) · \(Int(store.liveDelay)) s behind" : "Live · \(via)"
            }
        case .replay:
            if let p = store.replay?.loadProgress { return "Loading · \(Int(p * 100))%" }
            guard store.status != .error, let r = store.replay else { return "Replay · error" }
            return (["Replay", r.origin] + [r.note].compactMap { $0 }).joined(separator: " · ")
        }
    }

    private var dotColor: Color {
        switch store.status {
        case .connected, .ready: store.source == .live ? Theme.red : Theme.green
        case .connecting, .loading, .waiting: Theme.amber
        case .error, .offline: Color(hex: "ef4444")
        case .idle: Theme.faint
        }
    }

    @ViewBuilder private var details: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(label).font(.system(size: 13, weight: .semibold))
            if let error = store.error {
                Text(error).font(.system(size: 12)).foregroundStyle(Color(hex: "f87171")).fixedSize(horizontal: false, vertical: true)
            }
            if store.source == .live || store.source == .none {
                VStack(alignment: .leading, spacing: 4) {
                    Stepper(value: Binding(get: { store.liveDelay }, set: { store.liveDelay = $0 }), in: 0...300, step: 1) {
                        Text("Live delay: \(Int(store.liveDelay)) s").font(.system(size: 12))
                    }
                    Text("Hold live data back to match the stream you're watching.")
                        .font(.system(size: 11)).foregroundStyle(Theme.muted)
                }
            }
            if let feed = store.feed {
                Divider()
                Text(feed.withToken ? "Sent with your F1 TV sign-in" : "F1's free feed (sign in for car data and radio)")
                    .font(.system(size: 11)).foregroundStyle(Theme.muted)
                Text(feed.topics.sorted().joined(separator: " · "))
                    .font(.system(size: 10.5)).foregroundStyle(Theme.dim)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
