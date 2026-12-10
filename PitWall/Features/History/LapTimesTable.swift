import SwiftUI

/// Every lap time: one column per driver in running order, one row per lap, newest at the top.
/// Green is the driver's best lap, purple the fastest overall; pit in- and out-laps are tagged and
/// each lap shows the tyre it was done on. A port of src/drawer/LapTimes.tsx.
struct LapTimesTable: View {
    let store: PitwallStore

    static let lapWidth: CGFloat = 48
    static let columnWidth: CGFloat = 124
    static let rowHeight: CGFloat = 30
    static let headerHeight: CGFloat = 32

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let history = store.history
        let table = LapData(order: history.order, laps: history.laps)
        if table.lapNumbers.isEmpty {
            EmptyNote(store.source == .none
                ? "No session"
                : "Lap times fill in lap by lap from when Pit Wall starts watching. A replay fills them from the start of the recording.",
                symbol: "list.number")
        } else {
            let selected = Set(store.selected)
            // A new lap slides in at the top; drivers changing places glide to their new columns
            let shape = TableShape(newest: table.lapNumbers.first, order: table.drivers.map(\.num))
            ScrollView([.horizontal, .vertical]) {
                LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                    Section {
                        ForEach(table.lapNumbers, id: \.self) { lap in
                            LapRow(lap: lap, cells: table.cells(lap: lap, selected: selected)).equatable()
                                .transition(.asymmetric(insertion: .move(edge: .top).combined(with: .opacity), removal: .opacity))
                        }
                    } header: {
                        HeaderRow(drivers: table.drivers, selected: selected)
                    }
                }
                .animation(reduceMotion ? nil : Theme.reorder, value: shape)
            }
            .scrollIndicators(.automatic)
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

    private struct TableShape: Equatable {
        var newest: Int?
        var order: [String]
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

/// Opaque, so the rows scrolling under the pinned header and lap column stay hidden
private enum TableTone {
    static let header = Color(hex: "17171a")
    static let row = Theme.panel
    static let altRow = Color(hex: "141417")
    static let selectedColumn = Color.white.opacity(0.035)
}

private struct HeaderRow: View {
    let drivers: [DriverHead]
    let selected: Set<String>

    var body: some View {
        HStack(spacing: 0) {
            Text("LAP")
                .font(.caps(9.5))
                .tracking(1)
                .foregroundStyle(Theme.dim)
                .frame(width: LapTimesTable.lapWidth, height: LapTimesTable.headerHeight)
                .background(TableTone.header)
                .overlay(alignment: .trailing) { Rectangle().fill(Theme.border).frame(width: 1) }
                .modifier(StickyLeading())
            ForEach(drivers) { d in
                let picked = selected.contains(d.num)
                HStack(spacing: 6) {
                    Text("\(d.position)")
                        .font(.timing(11, weight: .bold))
                        .foregroundStyle(picked ? Theme.text : Theme.dim)
                        .frame(minWidth: 14, alignment: .trailing)
                    DriverBadge(tla: d.tla, colorHex: d.colorHex, size: 11)
                }
                .frame(width: LapTimesTable.columnWidth, height: LapTimesTable.headerHeight)
                .background(picked ? TableTone.selectedColumn : .clear)
                // A picked driver's column is underlined in their colour
                .overlay(alignment: .bottom) {
                    if picked {
                        Capsule().fill(Color(hex: d.colorHex)).frame(width: 40, height: 2).offset(y: -1)
                    }
                }
            }
        }
        .background(TableTone.header)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.border).frame(height: 1) }
    }
}

private struct LapRow: View, Equatable {
    let lap: Int
    let cells: [LapTimesTable.Cell]

    var body: some View {
        let alt = lap % 2 == 0
        HStack(spacing: 0) {
            Text("\(lap)")
                .font(.timing(12, weight: .bold))
                .foregroundStyle(Theme.muted)
                .frame(width: LapTimesTable.lapWidth, height: LapTimesTable.rowHeight)
                .background(alt ? TableTone.altRow : TableTone.row)
                .overlay(alignment: .trailing) { Rectangle().fill(Theme.border).frame(width: 1) }
                .modifier(StickyLeading())
            ForEach(cells, id: \.num) { cell in
                LapCell(cell: cell)
            }
        }
        .background(alt ? TableTone.altRow : TableTone.row)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 1) }
    }
}

private struct LapCell: View {
    let cell: LapTimesTable.Cell

    var body: some View {
        HStack(spacing: 5) {
            Spacer(minLength: 0)
            if let p = cell.point {
                if let pit = p.pit {
                    Text(pit.rawValue.uppercased())
                        .font(.f1(size: 8.5, weight: .bold))
                        .tracking(0.6)
                        .foregroundStyle(Theme.muted)
                        .padding(.horizontal, 4)
                        .frame(height: 14)
                        .background(Color(hex: "27272a"), in: RoundedRectangle(cornerRadius: 3, style: .continuous))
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
        .padding(.horizontal, 9)
        .frame(width: LapTimesTable.columnWidth, height: LapTimesTable.rowHeight)
        .background {
            ZStack {
                if cell.selected { TableTone.selectedColumn }
                // Fastest overall in purple, a driver's best in green, on an inset pill
                if let best = cell.best {
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(best == .overall ? Theme.purple.opacity(0.18) : Theme.green.opacity(0.11))
                        .overlay(
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .strokeBorder(best == .overall ? Theme.purple.opacity(0.35) : Theme.green.opacity(0.22), lineWidth: 1)
                        )
                        .padding(.horizontal, 3)
                        .padding(.vertical, 3)
                }
            }
        }
    }

    private func color(_ p: LapPoint) -> Color {
        switch cell.best {
        case .overall: Color(hex: "d8b4fe")
        case .personal: Color(hex: "4ade80")
        case nil: p.pit != nil ? Theme.dim : Theme.text
        }
    }
}
