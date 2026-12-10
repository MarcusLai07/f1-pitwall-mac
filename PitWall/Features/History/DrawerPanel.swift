import SwiftUI

/// The drawer: race control, investigations, track limits, every lap time, the race trace and the
/// race brief, one tab at a time. Tabs with something new since they were last open say how much; Investigations
/// counts the cases still open. A port of src/drawer/Drawer.tsx and Panels.tsx.
struct DrawerPanel: View {
    let store: PitwallStore
    static let expandedKey = "drawer.expanded"
    static let barHeight: CGFloat = 42
    @AppStorage(expandedKey) private var expanded = true

    var body: some View {
        let drawer = store.history.drawer
        VStack(spacing: 0) {
            if expanded {
                VStack(spacing: 0) {
                    if drawer.tab == .raceControl {
                        HStack(spacing: 8) {
                            RaceControlAccessory(store: store)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 12)
                        .frame(height: 30)
                        Rectangle().fill(Theme.line).frame(height: 1)
                    }
                    content(for: drawer.tab)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .id(drawer.tab)
                        .transition(.asymmetric(insertion: .opacity.combined(with: .offset(y: 10)), removal: .opacity))
                }
                .transition(.opacity)
                Rectangle().fill(Theme.line).frame(height: 1)
            }
            DrawerTabBar(store: store, expanded: $expanded)
                .frame(height: Self.barHeight)
        }
        .animation(Theme.snappy, value: drawer.tab)
        .background(PanelBackground())
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.border.opacity(0.9), lineWidth: 1))
    }

    @ViewBuilder private func content(for tab: DrawerTab) -> some View {
        switch tab {
        case .raceControl: RaceControlList(store: store)
        case .investigations: InvestigationsList(store: store)
        case .trackLimits: TrackLimitsList(store: store)
        case .lapTimes: LapTimesTable(store: store)
        case .raceTrace: RaceTraceChart(store: store)
        case .raceBrief: RaceBriefPanel(store: store, embedded: true)
        }
    }
}

extension DrawerTab {
    var symbol: String {
        switch self {
        case .raceControl: "flag.fill"
        case .investigations: "exclamationmark.shield.fill"
        case .trackLimits: "road.lanes"
        case .lapTimes: "list.number"
        case .raceTrace: "chart.xyaxis.line"
        case .raceBrief: "doc.text.fill"
        }
    }

    /// Investigations and track limits count in the colours the extension uses
    var badgeColor: Color {
        switch self {
        case .investigations: Color(hex: "f97316")
        case .trackLimits: Theme.danger
        default: Color(hex: "3f3f46")
        }
    }
}

/// The tabs along the drawer's foot, like the extension's: the open one sits on a pill that
/// slides between them, and clicking it again folds the drawer down to this bar. The race brief
/// stands apart at the end, in amber, with a beam of light running over it until it's opened.
private struct DrawerTabBar: View {
    let store: PitwallStore
    @Binding var expanded: Bool
    @Namespace private var pill

    var body: some View {
        ViewThatFits(in: .horizontal) {
            bar(compact: false)
            bar(compact: true)
        }
        .padding(.horizontal, 6)
        .help(store.history.openCases > 0 ? "\(store.history.openCases) investigation\(store.history.openCases == 1 ? "" : "s") open" : "")
    }

    private func bar(compact: Bool) -> some View {
        HStack(spacing: 2) {
            ForEach(DrawerTab.allCases.filter { $0 != .raceBrief }) { tab in
                tabButton(tab, compact: compact)
            }
            Spacer(minLength: 6)
            Rectangle().fill(Theme.line).frame(width: 1, height: 20).padding(.horizontal, 4)
            tabButton(.raceBrief, compact: compact)
            Button {
                withAnimation(Theme.glide) { expanded.toggle() }
            } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 10, weight: .bold))
                    .rotationEffect(.degrees(expanded ? 0 : 180))
            }
            .buttonStyle(IconButtonStyle(size: 24))
            .help(expanded ? "Fold the drawer" : "Open the drawer")
        }
    }

    private func tabButton(_ tab: DrawerTab, compact: Bool) -> some View {
        let history = store.history
        let drawer = history.drawer
        let count = tab == .investigations ? history.openCases : drawer.unread[tab, default: 0]
        let isOpen = drawer.tab == tab
        return Button {
            withAnimation(Theme.glide) {
                if isOpen { expanded.toggle() } else {
                    drawer.open(tab)
                    expanded = true
                }
            }
        } label: {
            TabLabel(tab: tab, count: count, isOpen: isOpen, expanded: expanded, compact: compact, pill: pill)
        }
        .buttonStyle(.plain)
        .help(compact ? tab.title : "")
    }
}

private struct TabLabel: View {
    let tab: DrawerTab
    let count: Int
    let isOpen: Bool
    let expanded: Bool
    let compact: Bool
    let pill: Namespace.ID
    @State private var hover = false

    var body: some View {
        let brief = tab == .raceBrief
        let tint = brief ? Theme.gold : isOpen ? Color.white : hover ? Theme.text : Theme.muted
        HStack(spacing: 6) {
            if compact {
                Image(systemName: tab.symbol).font(.system(size: 12, weight: .semibold))
            } else {
                if brief { Image(systemName: "sparkle").font(.system(size: 8, weight: .bold)) }
                Text(tab.title.uppercased()).font(.f1(size: 11, weight: .bold)).tracking(1.1)
            }
            if count > 0 {
                Text("\(count)")
                    .font(.f1(size: 10, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(minWidth: 17, minHeight: 17)
                    .background(tab.badgeColor, in: Capsule())
                    .transition(.scale(scale: 0.4).combined(with: .opacity))
            }
        }
        .foregroundStyle(tint)
        .lineLimit(1)
        .fixedSize()
        .padding(.horizontal, compact ? 9 : 11)
        .frame(height: 30)
        .background {
            if isOpen {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(brief ? Theme.gold.opacity(0.16) : Theme.secondary.opacity(expanded ? 1 : 0.55))
                    // Each layout ViewThatFits tries has its own pill, or the two would chase each other
                    .matchedGeometryEffect(id: compact ? "compact" : "full", in: pill)
            } else if hover {
                RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.hover)
            }
        }
        .overlay {
            if brief {
                ZStack {
                    if !isOpen { LightSweep(color: Theme.gold) }
                    RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.gold.opacity(isOpen ? 0.5 : 0.28), lineWidth: 1)
                }
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .allowsHitTesting(false)
            }
        }
        .shadow(color: brief && !isOpen ? Theme.gold.opacity(0.25) : .clear, radius: 6)
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .animation(.easeOut(duration: 0.12), value: hover)
        .animation(Theme.snappy, value: count)
    }
}

// MARK: - Investigations

/// Each incident's latest status, the cars, the reason and any penalty. The latest update comes
/// first, so a case the stewards move on glides to the top.
private struct InvestigationsList: View {
    let store: PitwallStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let history = store.history
        let incidents = history.incidents
        if incidents.isEmpty {
            EmptyNote(store.source == .none ? "No session" : "No incidents noted yet", symbol: "exclamationmark.shield")
        } else {
            let offset = history.gmtOffset
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(incidents) { inc in
                        IncidentRow(incident: inc, offset: offset, store: store)
                            .hoverHighlight()
                            .transition(.asymmetric(insertion: .move(edge: .top).combined(with: .opacity), removal: .opacity))
                    }
                }
                .animation(reduceMotion ? nil : Theme.glide, value: incidents.map(\.id))
            }
        }
    }
}

private struct IncidentRow: View {
    let incident: Incident
    let offset: Double
    let store: PitwallStore

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                StatusChip(status: incident.status)
                ForEach(incident.cars, id: \.self) { DriverChip(num: $0, store: store) }
                if !incident.place.isEmpty {
                    Text(incident.place.uppercased())
                        .font(.caps(10))
                        .tracking(0.8)
                        .foregroundStyle(Theme.muted)
                        .padding(.leading, 2)
                }
            }
            .padding(.bottom, 2)
            if !incident.reason.isEmpty {
                Text(incident.reason)
                    .font(.f1(size: 12.5, weight: .bold))
                    .tracking(0.15)
                    .foregroundStyle(Theme.text)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !incident.outcome.isEmpty {
                Text(incident.outcome)
                    .font(.f1(size: 12, weight: .bold))
                    .tracking(0.15)
                    .foregroundStyle(Color(hex: "f87171"))
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
            Text(meta)
                .font(.timing(11, weight: .semibold))
                .foregroundStyle(Theme.dim)
                .contentTransition(.numericText())
                .help(incident.updates.count > 1 ? updates : "")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        // A case still with the stewards keeps an orange edge
        .overlay(alignment: .leading) {
            if incident.status.isOpen {
                Rectangle().fill(Color(hex: "f97316")).frame(width: 2).transition(.opacity)
            }
        }
        .overlay(alignment: .bottom) { DrawerRowSeparator() }
        .animation(Theme.snappy, value: incident.status)
        .animation(Theme.snappy, value: incident.outcome)
    }

    private var meta: String {
        var parts: [String] = []
        if !incident.happenedAt.isEmpty { parts.append("Incident \(incident.happenedAt)") }
        if let lap = incident.lap { parts.append("Lap \(lap)") }
        if let at = incident.updatedAt { parts.append("updated \(Format.trackClock(at, offset: offset))") }
        if incident.updates.count > 1 { parts.append("\(incident.updates.count) updates") }
        return parts.joined(separator: " · ")
    }

    private var updates: String {
        incident.updates.map { u in "\(u.at.map { Format.trackClock($0, offset: offset) } ?? "--:--:--")  \(u.text)" }.joined(separator: "\n")
    }
}

private struct StatusChip: View {
    let status: IncidentStatus

    var body: some View {
        let (bg, fg): (Color, Color) = switch status {
        case .noted, .info: (Color(hex: "3f3f46"), Color(hex: "f4f4f5"))
        case .investigating: (Color(hex: "f97316"), .black)
        case .afterSession: (Color(hex: "fbbf24"), .black)
        case .noAction: (Color(hex: "15803d"), .white)
        case .penalty: (Color(hex: "dc2626"), .white)
        }
        Text(status.label.uppercased())
            .font(.f1(size: 9.5, weight: .bold))
            .tracking(0.7)
            .foregroundStyle(fg)
            .padding(.horizontal, 7)
            .frame(height: 18)
            .background(bg.gradient, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
            .contentTransition(.interpolate)
    }
}

// MARK: - Track limits

/// Strikes per driver: deleted laps, the black and white flag, any penalty. A driver who picks up
/// a strike glides to their new place.
private struct TrackLimitsList: View {
    let store: PitwallStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let history = store.history
        let tallies = history.trackLimits
        if tallies.isEmpty {
            EmptyNote(store.source == .none ? "No session" : "No track limits strikes yet", symbol: "road.lanes")
        } else {
            let isRace = history.kind == .race
            VStack(spacing: 0) {
                HStack(spacing: 6) {
                    Image(systemName: "info.circle").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(Theme.dim)
                    Text(isRace ? "Races: the 3rd strike brings a black and white flag, the next one a penalty." : "Deleted laps for exceeding track limits.")
                        .font(.f1(size: 11))
                        .foregroundStyle(Theme.muted)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12)
                .frame(height: 30)
                .overlay(alignment: .bottom) { DrawerRowSeparator() }
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(tallies) { t in
                            TallyRow(tally: t, isRace: isRace, store: store)
                                .equatable()
                                .hoverHighlight()
                                .transition(.asymmetric(insertion: .move(edge: .top).combined(with: .opacity), removal: .opacity))
                        }
                    }
                    .animation(reduceMotion ? nil : Theme.glide, value: tallies.map(\.id))
                }
            }
        }
    }
}

private struct TallyRow: View, Equatable {
    let tally: TrackLimitsTally
    let isRace: Bool
    let store: PitwallStore

    static func == (a: Self, b: Self) -> Bool { a.tally == b.tally && a.isRace == b.isRace }

    var body: some View {
        HStack(spacing: 12) {
            DriverChip(num: tally.num, store: store)
            HStack(spacing: 4) {
                ForEach(0..<max(4, tally.count), id: \.self) { i in
                    StrikeDot(lit: i < tally.count, color: i >= 3 ? Color(hex: "ef4444") : i == 2 ? Color(hex: "f97316") : Theme.yellow)
                }
            }
            .animation(Theme.snappy, value: tally.count)
            .help("\(tally.count) strike\(tally.count == 1 ? "" : "s")")
            Text("\(tally.count)")
                .font(.timing(14, weight: .bold))
                .foregroundStyle(Theme.text)
                .contentTransition(.numericText(value: Double(tally.count)))
                .animation(Theme.snappy, value: tally.count)
                .frame(width: 22, alignment: .leading)
            (Text(turns).foregroundStyle(Theme.muted)
                + Text(tally.strikes.contains { $0.reinstated } ? " · reinstated lap" : "").foregroundStyle(Color(hex: "4ade80")))
                .font(.timing(12, weight: .semibold))
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
            if !tally.penalty.isEmpty {
                // The row already says who: "5 SECOND TIME PENALTY FOR CAR 18 (STR)" → "5 SECOND TIME PENALTY"
                Chip(text: tally.penalty.replacing(#/ FOR CARS? \d+.*$/#, with: ""), bg: AnyShapeStyle(Color(hex: "dc2626").gradient), fg: .white)
                    .help(tally.penalty)
                    .transition(.scale(scale: 0.8).combined(with: .opacity))
            } else if tally.blackWhiteFlag || (isRace && tally.count >= 3) {
                BlackWhiteChip(text: tally.blackWhiteFlag ? "B/W FLAG" : "NEXT = B/W")
                    .help(tally.blackWhiteFlag ? "Shown the black and white flag" : "The next strike brings the black and white flag")
                    .transition(.scale(scale: 0.8).combined(with: .opacity))
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 36)
        .overlay(alignment: .bottom) { DrawerRowSeparator() }
        .animation(Theme.snappy, value: tally.penalty)
        .animation(Theme.snappy, value: tally.blackWhiteFlag)
    }

    /// "T5 ×2, T9"
    private var turns: String {
        var counts: [(turn: String, n: Int)] = []
        for s in tally.strikes where !s.reinstated {
            let turn = s.turn.isEmpty ? "?" : s.turn
            if let i = counts.firstIndex(where: { $0.turn == turn }) { counts[i].n += 1 } else { counts.append((turn, 1)) }
        }
        return counts.map { "T\($0.turn)\($0.n > 1 ? " ×\($0.n)" : "")" }.joined(separator: ", ")
    }
}

/// One strike: lit in its colour, or an empty socket
private struct StrikeDot: View {
    let lit: Bool
    let color: Color

    var body: some View {
        ZStack {
            Circle().fill(Color.white.opacity(0.07))
            Circle().fill(color.gradient)
                .shadow(color: color.opacity(0.5), radius: 3)
                .scaleEffect(lit ? 1 : 0.2)
                .opacity(lit ? 1 : 0)
        }
        .frame(width: 10, height: 10)
    }
}

/// Light, with the flag's black half folded into its far corner
private struct BlackWhiteChip: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.f1(size: 9.5, weight: .bold))
            .tracking(0.6)
            .foregroundStyle(.black)
            .lineLimit(1)
            .padding(.leading, 7)
            .padding(.trailing, 16)
            .frame(height: 18)
            .background {
                ZStack(alignment: .trailing) {
                    LinearGradient(colors: [Color(hex: "f4f4f5"), Color(hex: "d4d4d8")], startPoint: .top, endPoint: .bottom)
                    Corner().fill(Color(hex: "18181b")).frame(width: 12)
                }
                .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
            }
            .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(Color(hex: "71717a"), lineWidth: 1))
    }

    /// The flag's diagonal: the lower trailing half of the corner
    private struct Corner: Shape {
        func path(in r: CGRect) -> Path {
            var p = Path()
            p.move(to: CGPoint(x: r.maxX, y: r.minY))
            p.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
            p.addLine(to: CGPoint(x: r.minX, y: r.maxY))
            p.closeSubpath()
            return p
        }
    }
}

private struct Chip: View {
    let text: String
    let bg: AnyShapeStyle
    let fg: Color

    var body: some View {
        Text(text)
            .font(.f1(size: 9.5, weight: .bold))
            .tracking(0.6)
            .foregroundStyle(fg)
            .lineLimit(1)
            .padding(.horizontal, 7)
            .frame(height: 18)
            .background(bg, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
    }
}
