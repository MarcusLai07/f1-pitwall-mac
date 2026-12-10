import SwiftUI

/// Every lap time: one column per driver in running order, one row per lap, newest at the top.
/// Green is the driver's best lap, purple the fastest overall; pit in- and out-laps are tagged and
/// each lap shows the tyre it was done on. A port of src/drawer/LapTimes.tsx.
struct LapTimesTable: View {
    let store: PitwallStore

    static let lapWidth: CGFloat = 44
    static let columnWidth: CGFloat = 124
    static let rowHeight: CGFloat = 28

    var body: some View {
        let history = store.history
        let table = LapData(order: history.order, laps: history.laps)
        if table.lapNumbers.isEmpty {
            EmptyNote(store.source == .none
                ? "No session"
                : "Lap times fill in lap by lap from when Pit Wall starts watching. A replay fills them from the start of the recording.")
        } else {
            let selected = Set(store.selected)
            ScrollView([.horizontal, .vertical]) {
                LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                    Section {
                        ForEach(table.lapNumbers, id: \.self) { lap in
                            LapRow(lap: lap, cells: table.cells(lap: lap, selected: selected)).equatable()
                        }
                    } header: {
                        HeaderRow(drivers: table.drivers, selected: selected)
                    }
                }
            }
        }
    }

    /// The laps by driver and lap number, with each driver's best and the overall best
    struct LapData {
        var drivers: [DriverHead] = []
        var byDriver: [String: [Int: LapPoint]] = [:]
        var personalBest: [String: Double] = [:]
        var overallBest = Double.infinity
        var lapNumbers: [Int] = [] // newest first

        init(order: [DriverHead], laps: [String: [LapPoint]]) {
            var seen = Set<Int>()
            for d in order {
                guard let list = laps[d.num], !list.isEmpty else { continue }
                drivers.append(d)
                var m: [Int: LapPoint] = [:]
                for p in list {
                    m[p.lap] = p
                    seen.insert(p.lap)
                    if let t = p.time {
                        personalBest[d.num] = min(personalBest[d.num] ?? .infinity, t)
                        overallBest = min(overallBest, t)
                    }
                }
                byDriver[d.num] = m
            }
            lapNumbers = seen.sorted(by: >)
        }

        func cells(lap: Int, selected: Set<String>) -> [Cell] {
            drivers.map { d in
                let p = byDriver[d.num]?[lap]
                let overall = p?.time != nil && p?.time == overallBest
                let personal = !overall && p?.time != nil && p?.time == personalBest[d.num]
                return Cell(num: d.num, point: p, best: overall ? .overall : personal ? .personal : nil, selected: selected.contains(d.num))
            }
        }
    }

    struct Cell: Equatable {
        enum Best { case personal, overall }
        var num: String
        var point: LapPoint?
        var best: Best?
        var selected: Bool
    }
}

/// Keeps the lap number column in view while the drivers scroll sideways
private struct StickyLeading: ViewModifier {
    func body(content: Content) -> some View {
        content
            .zIndex(1)
            .visualEffect { view, geo in
                view.offset(x: max(0, -geo.frame(in: .scrollView).minX))
            }
    }
}

private struct HeaderRow: View {
    let drivers: [DriverHead]
    let selected: Set<String>

    var body: some View {
        HStack(spacing: 0) {
            Text("LAP")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(Theme.muted)
                .frame(width: LapTimesTable.lapWidth, height: LapTimesTable.rowHeight)
                .background(Theme.secondary)
                .overlay(alignment: .trailing) { Rectangle().fill(Theme.border).frame(width: 1) }
                .modifier(StickyLeading())
            ForEach(drivers) { d in
                HStack(spacing: 5) {
                    Text("\(d.position)").font(.timing(11, weight: .bold)).foregroundStyle(Theme.muted)
                    DriverBadge(tla: d.tla, colorHex: d.colorHex, size: 11)
                }
                .frame(width: LapTimesTable.columnWidth, height: LapTimesTable.rowHeight)
                .background(selected.contains(d.num) ? Color(hex: "27272a") : Theme.secondary)
            }
        }
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.border).frame(height: 1) }
    }
}

private struct LapRow: View, Equatable {
    let lap: Int
    let cells: [LapTimesTable.Cell]

    var body: some View {
        HStack(spacing: 0) {
            Text("\(lap)")
                .font(.timing(12, weight: .bold))
                .foregroundStyle(Color(hex: "d4d4d8"))
                .frame(width: LapTimesTable.lapWidth, height: LapTimesTable.rowHeight)
                .background(Theme.panel)
                .overlay(alignment: .trailing) { Rectangle().fill(Theme.border).frame(width: 1) }
                .modifier(StickyLeading())
            ForEach(cells, id: \.num) { cell in
                LapCell(cell: cell)
            }
        }
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.border.opacity(0.5)).frame(height: 0.5) }
    }
}

private struct LapCell: View {
    let cell: LapTimesTable.Cell

    var body: some View {
        HStack(spacing: 4) {
            Spacer(minLength: 0)
            if let p = cell.point {
                if let pit = p.pit {
                    Text(pit.rawValue.uppercased())
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(Theme.muted)
                        .padding(.horizontal, 3)
                        .background(Color(hex: "27272a"), in: RoundedRectangle(cornerRadius: 2))
                        .help(pit == .pitIn ? "Pit in-lap" : "Pit out-lap")
                }
                if let c = p.compound, c != "UNKNOWN" {
                    TyreDot(compound: c, size: 13)
                        .help(p.tyreAge.map { "\(c.capitalized), \($0) \($0 == 1 ? "lap" : "laps") old" } ?? c.capitalized)
                }
                Text(p.time.map(Format.lap) ?? "—")
                    .font(.timing(12.5, weight: .bold))
                    .foregroundStyle(color(p))
                    .fixedSize()
            }
        }
        .padding(.horizontal, 7)
        .frame(width: LapTimesTable.columnWidth, height: LapTimesTable.rowHeight)
        .background(background)
    }

    private func color(_ p: LapPoint) -> Color {
        switch cell.best {
        case .overall: Color(hex: "d8b4fe")
        case .personal: Color(hex: "4ade80")
        case nil: p.pit != nil ? Theme.dim : Color(hex: "f4f4f5")
        }
    }

    private var background: Color {
        switch cell.best {
        case .overall: Theme.purple.opacity(0.15)
        case .personal: Theme.green.opacity(0.10)
        case nil: cell.selected ? Theme.secondary.opacity(0.6) : .clear
        }
    }
}
