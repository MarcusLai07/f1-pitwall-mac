import SwiftUI

/// The drawer: race control, investigations, track limits, every lap time, the race trace and the
/// race brief, one tab at a time. Tabs with something new since they were last open say how much; Investigations
/// counts the cases still open. A port of src/drawer/Drawer.tsx and Panels.tsx.
struct DrawerPanel: View {
    let store: PitwallStore

    var body: some View {
        let drawer = store.history.drawer
        Panel(drawer.tab.title, accessory: { accessory(for: drawer.tab) }) {
            VStack(spacing: 0) {
                DrawerTabs(store: store)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                Divider().overlay(Theme.border)
                content(for: drawer.tab)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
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

    @ViewBuilder private func accessory(for tab: DrawerTab) -> some View {
        if tab == .raceControl { RaceControlAccessory(store: store) }
    }
}

/// The segmented tab picker, with each tab's count
private struct DrawerTabs: View {
    let store: PitwallStore

    var body: some View {
        let history = store.history
        let drawer = history.drawer
        let open = history.openCases
        Picker("Drawer", selection: Binding(get: { drawer.tab }, set: { drawer.open($0) })) {
            ForEach(DrawerTab.allCases) { tab in
                let count = tab == .investigations ? open : drawer.unread[tab, default: 0]
                Text(count > 0 ? "\(tab.title) \(count)" : tab.title).tag(tab)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .controlSize(.small)
        .help(open > 0 ? "\(open) investigation\(open == 1 ? "" : "s") open" : "")
    }
}

// MARK: - Investigations

/// Each incident's latest status, the cars, the reason and any penalty
private struct InvestigationsList: View {
    let store: PitwallStore

    var body: some View {
        let history = store.history
        let incidents = history.incidents
        if incidents.isEmpty {
            EmptyNote(store.source == .none ? "No session" : "No incidents noted yet")
        } else {
            let offset = history.gmtOffset
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(incidents) { inc in
                        IncidentRow(incident: inc, offset: offset, store: store)
                        Divider().overlay(Theme.border.opacity(0.5))
                    }
                }
            }
        }
    }
}

private struct IncidentRow: View {
    let incident: Incident
    let offset: Double
    let store: PitwallStore

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                StatusChip(status: incident.status)
                ForEach(incident.cars, id: \.self) { DriverChip(num: $0, store: store) }
                if !incident.place.isEmpty {
                    Text(incident.place).font(.system(size: 12, weight: .semibold)).foregroundStyle(Color(hex: "d4d4d8"))
                }
            }
            if !incident.reason.isEmpty {
                Text(incident.reason)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(Color(hex: "f4f4f5"))
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !incident.outcome.isEmpty {
                Text(incident.outcome).font(.system(size: 12, weight: .bold)).foregroundStyle(Color(hex: "f87171"))
            }
            Text(meta)
                .font(.timing(11, weight: .regular))
                .foregroundStyle(Theme.muted)
                .help(incident.updates.count > 1 ? updates : "")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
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
            .font(.system(size: 10, weight: .bold))
            .tracking(0.4)
            .foregroundStyle(fg)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(bg, in: RoundedRectangle(cornerRadius: 3))
    }
}

// MARK: - Track limits

/// Strikes per driver: deleted laps, the black and white flag, any penalty
private struct TrackLimitsList: View {
    let store: PitwallStore

    var body: some View {
        let history = store.history
        let tallies = history.trackLimits
        if tallies.isEmpty {
            EmptyNote(store.source == .none ? "No session" : "No track limits strikes yet")
        } else {
            let isRace = history.kind == .race
            VStack(spacing: 0) {
                Text(isRace ? "Races: the 3rd strike brings a black and white flag, the next one a penalty." : "Deleted laps for exceeding track limits.")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.muted)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                Divider().overlay(Theme.border)
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(tallies) { t in
                            TallyRow(tally: t, isRace: isRace, store: store)
                            Divider().overlay(Theme.border.opacity(0.5))
                        }
                    }
                }
            }
        }
    }
}

private struct TallyRow: View {
    let tally: TrackLimitsTally
    let isRace: Bool
    let store: PitwallStore

    var body: some View {
        HStack(spacing: 12) {
            DriverChip(num: tally.num, store: store)
            HStack(spacing: 4) {
                ForEach(0..<max(4, tally.count), id: \.self) { i in
                    Circle().fill(i < tally.count ? (i >= 3 ? Color(hex: "ef4444") : i == 2 ? Color(hex: "f97316") : Theme.yellow) : Theme.border)
                        .frame(width: 10, height: 10)
                }
            }
            .help("\(tally.count) strike\(tally.count == 1 ? "" : "s")")
            Text("\(tally.count)")
                .font(.timing(14, weight: .bold))
                .foregroundStyle(Color(hex: "f4f4f5"))
                .frame(width: 22, alignment: .leading)
            (Text(turns).foregroundStyle(Theme.muted)
                + Text(tally.strikes.contains { $0.reinstated } ? " · reinstated lap" : "").foregroundStyle(Color(hex: "4ade80")))
                .font(.system(size: 12))
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
            if !tally.penalty.isEmpty {
                // The row already says who: "5 SECOND TIME PENALTY FOR CAR 18 (STR)" → "5 SECOND TIME PENALTY"
                Chip(text: tally.penalty.replacing(#/ FOR CARS? \d+.*$/#, with: ""), bg: Color(hex: "dc2626"), fg: .white)
                    .help(tally.penalty)
            } else if tally.blackWhiteFlag || (isRace && tally.count >= 3) {
                Chip(text: tally.blackWhiteFlag ? "B/W FLAG" : "NEXT = B/W", bg: Color(hex: "e4e4e7"), fg: .black)
                    .help(tally.blackWhiteFlag ? "Shown the black and white flag" : "The next strike brings the black and white flag")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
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

private struct Chip: View {
    let text: String
    let bg: Color
    let fg: Color

    var body: some View {
        Text(text)
            .font(.system(size: 10, weight: .bold))
            .foregroundStyle(fg)
            .lineLimit(1)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(bg, in: RoundedRectangle(cornerRadius: 3))
    }
}
