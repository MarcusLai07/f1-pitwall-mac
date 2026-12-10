import SwiftUI

/// The header: session, time remaining and laps, track status, track and local time, weather,
/// where the data comes from, and the Calendar, Championship and Sessions buttons. Between
/// sessions it looks ahead to the next one (Features/Season).
struct TopBar: View {
    let store: PitwallStore
    @Binding var showSessions: Bool
    static let height: CGFloat = 44

    var body: some View {
        let next = store.isBetweenSessions ? SeasonSchedule.shared.next : nil
        HStack(spacing: 16) {
            HStack(spacing: 7) {
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(LinearGradient(colors: [Color(hex: "ff2a1f"), Theme.red], startPoint: .top, endPoint: .bottom))
                    .frame(width: 4, height: 18)
                    .skewed()
                Text("PIT WALL").font(.f1(size: 13.5, weight: .black)).tracking(1.6)
            }
            .fixedSize()

            Group {
                if let next { NextSessionTitle(next: next) } else { sessionTitle }
            }
            .transition(.opacity)
            .layoutPriority(1)

            Spacer(minLength: 8)

            if let next {
                NextSessionClock(next: next)
            } else if store.source != .none {
                SessionClock(store: store)
                    .transition(.opacity)
            }

            Spacer(minLength: 8)

            if store.source != .none, let weather = store.header.weather {
                WeatherCard(weather: weather)
                    .transition(.opacity)
            }

            SourceChip(store: store)
                .fixedSize()

            HStack(spacing: 6) {
                UpdateButton()
                SeasonButtons(store: store)
                Button {
                    showSessions = true
                } label: {
                    Label("Sessions", systemImage: "list.bullet.rectangle.portrait")
                        .labelStyle(.titleAndIcon)
                }
                .buttonStyle(PillButtonStyle())
                .keyboardShortcut("o", modifiers: .command)
                .help("Pick a session to replay, or follow live (⌘O)")
            }
            // Buttons keep their labels: the title and the clocks have narrower forms to give way with
            .fixedSize()
        }
        .padding(.leading, 88) // the window's traffic lights sit over the bar
        .padding(.trailing, 10)
        .frame(height: Self.height)
        .background(
            LinearGradient(colors: [Color(hex: "151518"), Color(hex: "0f0f11")], startPoint: .top, endPoint: .bottom)
        )
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 1) }
        .animation(Theme.fade, value: store.source)
        .animation(Theme.fade, value: next?.session.name)
        .animation(Theme.snappy, value: Updater.shared.release?.version)
        .task { SeasonSchedule.shared.start(account: store.account) }
    }

    @ViewBuilder private var sessionTitle: some View {
        let meeting = store.header.meeting ?? store.session?.meetingName
        let name = store.header.name ?? store.session?.name
        if let meeting {
            HStack(spacing: 10) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(meeting).font(.f1(size: 15, weight: .bold)).lineLimit(1)
                    if let name {
                        Text("·").foregroundStyle(Theme.faint)
                        Text(name).font(.f1(size: 15, weight: .semibold)).foregroundStyle(Theme.muted).lineLimit(1)
                    }
                }
                .truncationMode(.tail)
                TrackStatusPill(code: store.header.trackStatus)
            }
        }
    }
}

private extension View {
    /// The logo's red bar leans forward, like F1's
    func skewed() -> some View {
        transformEffect(CGAffineTransform(a: 1, b: 0, c: -0.22, d: 1, tx: 2, ty: 0))
    }
}

/// Track clear, yellow, safety car, red: solid like the extension's, and it pops when it changes
private struct TrackStatusPill: View {
    let code: String?

    var body: some View {
        ZStack {
            if let status = Theme.trackStatus(code) {
                Text(status.label.uppercased())
                    .font(.f1(size: 11, weight: .black))
                    .tracking(0.9)
                    .foregroundStyle(Color.black.opacity(0.88))
                    .padding(.horizontal, 8)
                    .frame(height: 22)
                    .background(
                        LinearGradient(colors: [status.color, status.color.opacity(0.82)], startPoint: .top, endPoint: .bottom),
                        in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                    )
                    .shadow(color: status.color.opacity(code == "1" ? 0 : 0.45), radius: 8)
                    .fixedSize()
                    .id(code)
                    .transition(.asymmetric(insertion: .scale(scale: 1.25).combined(with: .opacity), removal: .opacity))
            }
        }
        .animation(.spring(response: 0.38, dampingFraction: 0.6), value: code)
    }
}

/// Time remaining (and laps in races), and the track's and your clocks. Ticks once a second,
/// and each digit rolls as it changes.
private struct SessionClock: View {
    let store: PitwallStore

    private static let zone: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "zzz"
        return f
    }()

    var body: some View {
        let h = store.header
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            let now = store.trackNow()
            let offset = Format.gmtOffset(h.gmtOffset ?? store.session?.gmtOffset)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 20) {
                    remaining(h, now)
                    HeaderField(label: "Track time", zone: NextSessionClock.utcLabel(offset), value: Format.trackClock(now, offset: offset))
                    HeaderField(label: "Your time", zone: Self.zone.string(from: Date()), value: Format.localClock(now), accent: Color(hex: "bae6fd"))
                }
                HStack(spacing: 20) {
                    remaining(h, now)
                    HeaderField(label: "Track time", value: Format.trackClock(now, offset: offset))
                }
                remaining(h, now)
            }
        }
    }

    @ViewBuilder private func remaining(_ h: HeaderSnapshot, _ now: Double) -> some View {
        HStack(spacing: 20) {
            if let clock = h.clock {
                HeaderField(label: "Remaining", value: Format.duration(clock.remaining(at: now)))
            }
            if let lap = h.lap, let total = h.totalLaps {
                HeaderField(label: "Lap", value: "\(lap)", suffix: " / \(total)", rolls: true)
            }
        }
    }
}

/// A caps label over a bold value whose digits roll when it changes
struct HeaderField: View {
    let label: String
    var zone: String?
    let value: String
    var suffix: String?
    var accent: Color = Theme.text
    /// Roll the digits when the value changes. Only for values that change now and then: a
    /// clock rolling every second would keep the window redrawing.
    var rolls = false

    var body: some View {
        VStack(alignment: .leading, spacing: -1) {
            HStack(spacing: 4) {
                Text(label.uppercased()).tracking(0.9).foregroundStyle(Theme.dim)
                if let zone { Text(zone).foregroundStyle(Theme.faint) }
            }
            .font(.caps(9))
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                if rolls {
                    // Core Animation rolls it: a SwiftUI roll redraws the whole header every frame
                    RollingText(text: value, size: 15.5, weight: .bold, color: accent, alignment: .left)
                        .alignmentGuide(.firstTextBaseline) { $0.height + F1Font.ns(15.5, .bold).descender }
                } else {
                    Text(value)
                        .font(.timing(15.5, weight: .bold))
                        .foregroundStyle(accent)
                }
                if let suffix {
                    Text(suffix).font(.timing(12, weight: .semibold)).foregroundStyle(Theme.dim)
                }
            }
        }
        .fixedSize() // in a narrow window the title gives way, not the clocks
    }
}

/// Track and air temperature, humidity, wind and rain, in one card like the extension's
private struct WeatherCard: View {
    let weather: WeatherSnapshot

    var body: some View {
        ViewThatFits(in: .horizontal) {
            card(full: true)
            card(full: false)
            EmptyView()
        }
        .help("Track and air temperature, humidity, wind and rain")
    }

    private func card(full: Bool) -> some View {
        let w = weather
        return HStack(spacing: 14) {
            if let track = w.track { item("Track", String(format: "%.1f°", track), Color(hex: "fdba74")) }
            if let air = w.air { item("Air", String(format: "%.1f°", air), Color(hex: "7dd3fc")) }
            if full, let humidity = w.humidity { item("Humidity", String(format: "%.0f%%", humidity), Theme.text) }
            if let wind = w.wind { item("Wind", String(format: "%.1f", wind), Theme.text, unit: "m/s") }
            if full || w.rain { item("Rain", w.rain ? "Yes" : "No", w.rain ? Color(hex: "60a5fa") : Theme.text) }
        }
        .padding(.horizontal, 11)
        .frame(height: 34)
        .background(Theme.secondary.opacity(0.45), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
        .fixedSize()
    }

    private func item(_ label: String, _ value: String, _ color: Color, unit: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: -2) {
            Text(label.uppercased()).font(.caps(8.5)).tracking(0.8).foregroundStyle(Theme.dim)
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                // Rolls through Core Animation when the weather updates (once a minute)
                RollingText(text: value, size: 13.5, weight: .bold, color: color, alignment: .left)
                    .alignmentGuide(.firstTextBaseline) { $0.height + F1Font.ns(13.5, .bold).descender }
                if let unit { Text(unit).font(.f1(size: 9.5, weight: .semibold)).foregroundStyle(Theme.dim) }
            }
        }
    }
}

/// What the board shows and where it comes from. Click it for the live delay and the topics F1 sends.
private struct SourceChip: View {
    let store: PitwallStore
    @State private var open = false
    @State private var hover = false

    var body: some View {
        Button { open.toggle() } label: {
            HStack(spacing: 5) {
                PulseDot(color: dotColor, size: 7, pulsing: pulsing).frame(width: 14, height: 14)
                Text(label)
                    .font(.f1(size: 11.5, weight: .bold))
                    .lineLimit(1)
                    .contentTransition(.interpolate)
            }
            .padding(.leading, 6).padding(.trailing, 11)
            .frame(height: 28)
            .background(Theme.secondary.opacity(hover ? 0.95 : 0.6), in: Capsule())
            .overlay(Capsule().strokeBorder(Theme.line, lineWidth: 1))
            .animation(Theme.fade, value: label)
            .animation(.easeOut(duration: 0.12), value: hover)
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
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

    /// Live, connecting and loading breathe; a replay that's ready holds still
    private var pulsing: Bool {
        switch store.status {
        case .connected: store.source == .live
        case .connecting, .loading, .waiting: true
        default: store.replay?.loadProgress != nil || store.replay?.note != nil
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
            Text(label).font(.f1(size: 13, weight: .semibold))
            if let error = store.error {
                Text(error).font(.f1(size: 12)).foregroundStyle(Color(hex: "f87171")).fixedSize(horizontal: false, vertical: true)
            }
            if store.source == .live || store.source == .none {
                VStack(alignment: .leading, spacing: 4) {
                    Stepper(value: Binding(get: { store.liveDelay }, set: { store.liveDelay = $0 }), in: 0...300, step: 1) {
                        Text("Live delay: \(Int(store.liveDelay)) s").font(.f1(size: 12))
                    }
                    Text("Hold live data back to match the stream you're watching.")
                        .font(.f1(size: 11)).foregroundStyle(Theme.muted)
                }
            }
            if let feed = store.feed {
                Divider()
                Text(feed.withToken ? "Sent with your F1 TV sign-in" : "F1's free feed (sign in for car data and radio)")
                    .font(.f1(size: 11)).foregroundStyle(Theme.muted)
                Text(feed.topics.sorted().joined(separator: " · "))
                    .font(.f1(size: 10.5)).foregroundStyle(Theme.dim)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
