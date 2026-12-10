import SwiftUI

/// The tower's tyre cell: click it for the driver's tyre history. Reads the history from the
/// environment (`.environment(store.history)`), so the tower's rows stay plain values.
struct TyreHistoryButton<Label: View>: View {
    let row: DriverRow
    @ViewBuilder var label: () -> Label
    @Environment(SessionHistory.self) private var history: SessionHistory?
    @State private var open = false

    var body: some View {
        if let history {
            Button { open.toggle() } label: {
                label().contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Tyre history")
            .popover(isPresented: $open, arrowEdge: .trailing) {
                TyrePopover(row: row, history: history)
            }
        } else {
            label()
        }
    }
}

/// A driver's tyre history: every set, new or used, the laps run on it and its best lap, and each
/// pit stop in between with its pit-lane time and the time stood still. A port of
/// src/widgets/TyrePopover.tsx.
struct TyrePopover: View {
    let row: DriverRow
    let history: SessionHistory

    static let width: CGFloat = 316

    var body: some View {
        let sets = TyreSet.sets(history.stints[row.num] ?? [], laps: history.laps[row.num] ?? [])
        let stops = history.stops[row.num] ?? []
        let pits = PitMatch(sets: sets, stops: stops)
        let fromFlags = history.laneFromFlags
        let laneTotal = stops.reduce(0) { $0 + (Self.lane($1, fromFlags: fromFlags)?.seconds ?? 0) }

        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                DriverBadge(tla: row.tla, colorHex: row.colorHex, size: 13)
                Text("Tyre history").font(.system(size: 13, weight: .semibold)).foregroundStyle(Color(hex: "d4d4d8"))
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            Divider().overlay(Theme.border)

            HStack(alignment: .top, spacing: 14) {
                Stat(label: "Pit stops", value: "\(row.pitStops)")
                if laneTotal > 0 { Stat(label: "In pit lane", value: String(format: "%.1f s", laneTotal)) }
                Stat(label: "Laps", value: "\(row.laps)")
                if let t = row.tyre { Stat(label: "Current set", value: "\(TyreSet.name(t.compound)) · \(t.age) \(t.age == 1 ? "lap" : "laps")") }
            }
            .padding(.horizontal, 12)
            .padding(.top, 10)

            if sets.isEmpty {
                Text("No stints yet")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.muted)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
            } else {
                Strip(sets: sets)
                    .padding(.horizontal, 12)
                    .padding(.top, 12)
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(sets) { s in
                            SetRow(set: s)
                            if s.n < sets.count {
                                PitRow(stop: pits.after[s.n - 1], fromFlags: fromFlags)
                            } else if let now = pits.inPitNow {
                                PitRow(stop: now, fromFlags: fromFlags)
                            }
                        }
                    }
                    .padding(8)
                    .padding(.top, 2)
                }
                .frame(maxHeight: 380)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(width: Self.width)
        .background(Theme.background)
    }

    /// A stop's pit-lane time: the official one, or (no official times in this session) the
    /// time between entry and exit
    static func lane(_ stop: PitStop, fromFlags: Bool) -> (seconds: Double, official: Bool)? {
        if let s = stop.laneSec { return (s, true) }
        if fromFlags, let out = stop.outAt, !stop.isGarage { return ((out - stop.inAt) / 1000, false) }
        return nil
    }
}

/// One set of tyres and the laps run on it
private struct TyreSet: Identifiable {
    var n: Int
    var compound: String
    var laps: Int
    var from: Int
    var to: Int
    var usedLaps: Int
    var isNew: Bool
    var best: String?
    var current: Bool
    var id: Int { n }

    static func name(_ compound: String) -> String {
        switch compound {
        case "SOFT": "Soft"
        case "MEDIUM": "Medium"
        case "HARD": "Hard"
        case "INTERMEDIATE": "Inter"
        case "WET": "Wet"
        default: compound.capitalized
        }
    }

    /// Laps run on each set; StartLaps is the age the set already had when fitted. The best lap
    /// is the feed's when it gives one, else the best of the laps seen on that set.
    static func sets(_ stints: [Stint], laps: [LapPoint]) -> [TyreSet] {
        var lap = 1
        return stints.enumerated().map { i, s in
            let run = max(0, s.totalLaps - s.startLaps)
            let from = lap
            lap += run
            let seen = run > 0 ? laps.filter { $0.lap >= from && $0.lap <= from + run - 1 }.compactMap(\.time).min() : nil
            return TyreSet(n: i + 1, compound: s.compound, laps: run, from: from, to: from + run - 1, usedLaps: s.startLaps,
                           isNew: s.isNew, best: s.lapTime ?? seen.map(Format.lap), current: i == stints.count - 1)
        }
    }
}

/// Pit stops seen while watching, matched to the set they ended (by in-lap): closest pairs first,
/// so each stop lands on the set change nearest its in-lap
private struct PitMatch {
    var after: [PitStop?]
    var inPitNow: PitStop?

    init(sets: [TyreSet], stops: [PitStop]) {
        after = Array(repeating: nil, count: sets.count)
        var used = Set<Int>()
        let pairs = stops.indices.flatMap { si in
            sets.dropLast().indices.map { i in (si: si, i: i, d: abs(stops[si].lap - sets[i].to), before: stops[si].lap > sets[i].to) }
        }
        // Equally close (short runs in practice and qualifying): the set that ended before the stop
        for p in pairs.filter({ $0.d <= 2 }).sorted(by: { a, b in
            a.d != b.d ? a.d < b.d : a.before != b.before ? a.before : a.i > b.i
        }) {
            guard !used.contains(p.si), after[p.i] == nil else { continue }
            after[p.i] = stops[p.si]
            used.insert(p.si)
        }
        inPitNow = stops.indices.first { stops[$0].outAt == nil && !used.contains($0) }.map { stops[$0] }
    }
}

/// Proportional strip: one segment per set
private struct Strip: View {
    let sets: [TyreSet]

    var body: some View {
        GeometryReader { geo in
            let total = Double(max(1, sets.reduce(0) { $0 + $1.laps }))
            let room = geo.size.width - CGFloat(sets.count - 1) * 2
            HStack(spacing: 2) {
                ForEach(sets) { s in
                    Rectangle()
                        .fill(Theme.tyre(s.compound).opacity(s.isNew ? 1 : 0.6))
                        .frame(width: max(6, room * CGFloat(Double(s.laps) / total)))
                }
            }
        }
        .frame(height: 10)
        .clipShape(Capsule())
    }
}

private struct SetRow: View {
    let set: TyreSet

    var body: some View {
        HStack(spacing: 10) {
            TyreDot(compound: set.compound)
                .opacity(set.isNew ? 1 : 0.75)
            VStack(alignment: .leading, spacing: 1) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(TyreSet.name(set.compound)).font(.system(size: 13, weight: .bold)).foregroundStyle(Color(hex: "f4f4f5"))
                    Text(set.isNew ? "new" : set.usedLaps > 0 ? "used +\(set.usedLaps)" : "used")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(set.isNew ? Color(hex: "4ade80") : Theme.muted)
                    if set.current {
                        Text("now").font(.system(size: 11, weight: .semibold)).foregroundStyle(Color(hex: "38bdf8"))
                    }
                }
                Text((set.laps == 0 ? "No laps yet" : set.from == set.to ? "Lap \(set.from)" : "Laps \(set.from)–\(set.to)") + (set.best.map { " · best \($0)" } ?? ""))
                    .font(.timing(11, weight: .regular))
                    .foregroundStyle(Theme.muted)
            }
            Spacer(minLength: 0)
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text("\(set.laps)").font(.timing(14, weight: .bold)).foregroundStyle(Color(hex: "f4f4f5"))
                Text(set.laps == 1 ? "lap" : "laps").font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.dim)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(set.current ? Color(hex: "27272a") : Color(hex: "18181b"), in: RoundedRectangle(cornerRadius: 8))
        .overlay {
            if set.current { RoundedRectangle(cornerRadius: 8).strokeBorder(Color(hex: "52525b"), lineWidth: 1) }
        }
    }
}

/// The stop between two sets: pit-lane time (official) and time stood still (estimated)
private struct PitRow: View {
    let stop: PitStop?
    let fromFlags: Bool

    var body: some View {
        HStack(spacing: 6) {
            Rectangle().fill(Theme.faint).frame(width: 10, height: 1)
            Text("PIT")
                .font(.system(size: 10, weight: .bold))
                .tracking(0.6)
                .foregroundStyle(Color(hex: "d4d4d8"))
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .background(Color(hex: "27272a"), in: RoundedRectangle(cornerRadius: 3))
            if let stop {
                Text("Lap \(stop.lap)")
                if stop.outAt == nil {
                    Text("in the pit lane now").fontWeight(.semibold).foregroundStyle(Theme.amber)
                } else if stop.isGarage, let out = stop.outAt {
                    Text("garage \(Format.duration(out - stop.inAt))")
                } else {
                    if let lane = TyrePopover.lane(stop, fromFlags: fromFlags) {
                        (Text(lane.official ? String(format: "%.1f s", lane.seconds) : String(format: "≈%.1f s", lane.seconds))
                            .fontWeight(.bold).foregroundColor(Color(hex: "f4f4f5")) + Text(" pit lane"))
                            .help(lane.official ? "Pit lane time from the timing feed" : "Time between pit entry and exit, to the half second (no official time in this replay)")
                    }
                    if let still = stop.stationarySec {
                        (Text(String(format: "≈%.1f s", still)).fontWeight(.bold).foregroundColor(Color(hex: "f4f4f5")) + Text(" stopped"))
                            .help("Estimated from the car's speed data (±0.3 s)")
                    }
                }
            } else {
                Text("not timed").foregroundStyle(Theme.dim)
                    .help("This stop happened before Pit Wall started watching")
            }
            Rectangle().fill(Theme.border).frame(minWidth: 0, maxWidth: .infinity).frame(height: 1).layoutPriority(-1)
        }
        .font(.timing(10.5, weight: .regular))
        .foregroundStyle(Theme.muted)
        .lineLimit(1)
        .padding(.horizontal, 8)
    }
}

private struct Stat: View {
    let label: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label.uppercased()).font(.system(size: 10)).tracking(0.5).foregroundStyle(Theme.dim)
            Text(value).font(.timing(12, weight: .bold)).foregroundStyle(Color(hex: "f4f4f5"))
        }
        .lineLimit(1)
        .fixedSize()
    }
}
