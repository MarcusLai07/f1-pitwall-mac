import SwiftUI

/// The timing tower: one row per car in running order. Click a row to pick the driver for
/// telemetry and the map. Columns drop out as the panel narrows, like the extension's.
struct TimingTower: View {
    let store: PitwallStore

    var body: some View {
        let rows = TimingModel.rows(store.state)
        let kind = SessionKind(store.state["SessionInfo"])
        let part = store.state["TimingData"]?["SessionPart"]?.int ?? 0
        let zones = kind == .qualifying ? TimingModel.qualifyingZones(part: part, drivers: rows.count) : nil

        Panel(kind == .qualifying && part > 0 ? "Timing · Q\(part)" : "Timing") {
            GeometryReader { geo in
                let cols = Columns(width: geo.size.width, isRace: kind == .race)
                if rows.isEmpty {
                    Text(store.source == .none ? "No session" : "Waiting for timing data")
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.muted)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    VStack(spacing: 0) {
                        TowerHeader(cols: cols)
                        ScrollView(.vertical) {
                            LazyVStack(spacing: 0) {
                                ForEach(rows) { row in
                                    TowerRow(
                                        row: row,
                                        cols: cols,
                                        isRace: kind == .race,
                                        selected: store.selected.contains(row.num),
                                        inDropZone: zones.map { row.position >= $0.dropZone && row.position < $0.knockout } ?? false,
                                        eliminated: zones.map { row.knockedOut || row.position >= $0.knockout } ?? false
                                    )
                                    .equatable()
                                    .contentShape(Rectangle())
                                    .onTapGesture { store.toggleSelected(row.num) }
                                }
                            }
                        }
                        .scrollIndicators(.never)
                    }
                }
            }
        }
    }
}

/// Which columns fit, in priority order (src/widgets/TimingTower.tsx columnsFor)
struct Columns: Equatable {
    static let driver: CGFloat = 104, gap: CGFloat = 70, interval: CGFloat = 66, last: CGFloat = 80, best: CGFloat = 80, tyre: CGFloat = 56, pits: CGFloat = 34, sector: CGFloat = 64
    var gap = false, interval = false, pits = false, sectors = false

    init(width: CGFloat, isRace: Bool) {
        var used: CGFloat = 16 + Self.driver + Self.last + Self.best + Self.tyre
        func fits(_ px: CGFloat) -> Bool {
            guard width >= used + px else { return false }
            used += px
            return true
        }
        gap = fits(Self.gap)
        interval = gap && fits(Self.interval)
        pits = isRace && interval && fits(Self.pits)
        sectors = interval && fits(3 * Self.sector)
    }
}

private struct TowerHeader: View {
    let cols: Columns

    var body: some View {
        HStack(spacing: 0) {
            Text("Driver").frame(width: Columns.driver, alignment: .leading).padding(.leading, 4)
            if cols.interval { Text("Int").frame(width: Columns.interval, alignment: .trailing) }
            if cols.gap { Text("Gap").frame(width: Columns.gap, alignment: .trailing) }
            Text("Last").frame(width: Columns.last, alignment: .trailing)
            Text("Best").frame(width: Columns.best, alignment: .trailing)
            Text("Tyre").frame(width: Columns.tyre, alignment: .leading).padding(.leading, 10)
            if cols.pits { Text("Pit").frame(width: Columns.pits, alignment: .center) }
            if cols.sectors {
                ForEach(["S1", "S2", "S3"], id: \.self) { Text($0).frame(width: Columns.sector, alignment: .leading).padding(.leading, 8) }
            }
            Spacer(minLength: 0)
        }
        .font(.system(size: 10.5, weight: .semibold))
        .foregroundStyle(Theme.muted)
        .padding(.horizontal, 8)
        .frame(height: 22)
        .background(Theme.secondary.opacity(0.6))
    }
}

private struct TowerRow: View, Equatable {
    let row: DriverRow
    let cols: Columns
    let isRace: Bool
    let selected: Bool
    let inDropZone: Bool
    let eliminated: Bool

    var body: some View {
        HStack(spacing: 0) {
            // Position, team bar, TLA
            HStack(spacing: 6) {
                Text("\(row.position)")
                    .font(.timing(13, weight: .bold))
                    .frame(width: 20, alignment: .trailing)
                    .foregroundStyle(eliminated ? Theme.dim : .white)
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(Color(hex: row.colorHex))
                    .frame(width: 4, height: 18)
                Text(row.tla)
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(eliminated ? Theme.dim : .white)
                if isRace, let grid = row.grid, grid > 0, row.status == .run {
                    let gained = grid - row.position
                    if gained != 0 {
                        Text(gained > 0 ? "▲\(gained)" : "▼\(-gained)")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(gained > 0 ? Theme.green : Color(hex: "ef4444"))
                            .help("Started P\(grid)")
                    }
                }
            }
            .frame(width: Columns.driver, alignment: .leading)

            if cols.interval { timeText(statusOr(row.interval), color: row.catching ? Theme.green : .white).frame(width: Columns.interval, alignment: .trailing) }
            if cols.gap { timeText(row.position == 1 && isRace ? "Leader" : row.gap, color: Theme.muted).frame(width: Columns.gap, alignment: .trailing) }
            timeText(row.lastLap.value, color: cellColor(row.lastLap, plain: .white)).frame(width: Columns.last, alignment: .trailing)
            timeText(row.bestLap.value, color: row.bestLap.ob ? Theme.purple : Theme.muted).frame(width: Columns.best, alignment: .trailing)
            tyre.frame(width: Columns.tyre, alignment: .leading).padding(.leading, 10)
            if cols.pits {
                Text(row.pitStops > 0 ? "\(row.pitStops)" : "")
                    .font(.timing(12))
                    .foregroundStyle(Theme.muted)
                    .frame(width: Columns.pits)
            }
            if cols.sectors {
                ForEach(0..<3, id: \.self) { i in
                    sector(row.sectors[i]).frame(width: Columns.sector, alignment: .leading).padding(.leading, 8)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .frame(height: 30)
        .background(background)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.border.opacity(0.5)).frame(height: 0.5) }
        .opacity(row.status == .out ? 0.5 : 1)
    }

    private var background: Color {
        if selected { return Color(hex: row.colorHex).opacity(0.22) }
        if inDropZone { return Color(hex: "ef4444").opacity(0.07) }
        return .clear
    }

    /// In the pit or out of the session, the interval column says so instead
    private func statusOr(_ value: String) -> String {
        switch row.status {
        case .pit: "PIT"
        case .pitOut: "OUT LAP"
        case .out: "OUT"
        case .stopped: "STOP"
        case .knockedOut, .run: value
        }
    }

    private func cellColor(_ c: TimeCell, plain: Color) -> Color {
        c.ob ? Theme.purple : c.pb ? Theme.green : plain
    }

    private func timeText(_ s: String, color: Color) -> some View {
        Text(s)
            .font(.timing(12.5))
            .foregroundStyle(color)
            .lineLimit(1)
            .padding(.trailing, 8)
    }

    @ViewBuilder private var tyre: some View {
        if let t = row.tyre {
            HStack(spacing: 5) {
                ZStack {
                    Circle().strokeBorder(Theme.tyre(t.compound), lineWidth: 2.5)
                    Text(Theme.tyreShort(t.compound)).font(.system(size: 9, weight: .heavy))
                }
                .frame(width: 18, height: 18)
                .opacity(t.isNew ? 1 : 0.75)
                Text("\(t.age)").font(.timing(11)).foregroundStyle(Theme.muted)
            }
        }
    }

    private func sector(_ s: SectorCell) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(s.cell.value)
                .font(.timing(11.5))
                .foregroundStyle(cellColor(s.cell, plain: Theme.yellow.opacity(s.cell.value.isEmpty ? 0 : 0.95)))
                .frame(height: 14)
            HStack(spacing: 1.5) {
                ForEach(Array(s.segments.enumerated()), id: \.offset) { _, status in
                    RoundedRectangle(cornerRadius: 1)
                        .fill(Theme.segment(status))
                        .frame(height: 3)
                }
            }
            .frame(width: Columns.sector - 14)
        }
    }
}
