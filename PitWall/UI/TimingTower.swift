import SwiftUI

/// The timing tower: one row per car in running order. Click a row to pick the driver for
/// telemetry and the map. Columns drop out as the panel narrows, like the extension's.
/// Rows glide to their new places when the order changes, a finished lap lights its time up
/// for a moment, and times roll from one value to the next.
struct TimingTower: View {
    let store: PitwallStore

    var body: some View {
        let rows = store.timing.rows
        let kind = store.timing.kind
        let part = store.timing.part
        let zones = kind == .qualifying ? TimingModel.qualifyingZones(part: part, drivers: rows.count) : nil

        Panel {
            GeometryReader { geo in
                let cols = Columns(width: geo.size.width, isRace: kind == .race)
                if rows.isEmpty {
                    HStack(spacing: 8) {
                        if store.source != .none { PulseDot(color: Theme.amber, size: 6) }
                        Text(store.source == .none ? "No session" : "Waiting for timing data")
                            .font(.f1(size: 13, weight: .semibold))
                            .foregroundStyle(Theme.muted)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    VStack(spacing: 0) {
                        TowerHeader(cols: cols, part: kind == .qualifying ? part : 0)
                        TowerRows(
                            rows: rows.map { row in
                                TowerRow(
                                    row: row,
                                    cols: cols,
                                    isRace: kind == .race,
                                    selected: store.selected.contains(row.num),
                                    inDropZone: zones.map { row.position >= $0.dropZone && row.position < $0.knockout } ?? false,
                                    eliminated: zones.map { row.knockedOut || row.position >= $0.knockout } ?? false
                                )
                            },
                            resync: store.resync,
                            store: store
                        )
                    }
                }
            }
        }
    }
}

/// The tower's rows, each in a SwiftUI host of its own inside an AppKit scroll view. When the
/// order changes the hosts slide to their new places with Core Animation, which the render
/// server runs. Animated in SwiftUI, every frame of a reorder laid out and redrew the whole
/// tower's text on the CPU, and in a race the order changes every few seconds. A row's own
/// changes (a gap, a hover) redraw just that row.
private struct TowerRows: NSViewRepresentable {
    let rows: [TowerRow]
    /// Goes up on a seek: the rows then jump to their places
    let resync: Int
    let store: PitwallStore

    func makeNSView(context: Context) -> TowerRowsView { TowerRowsView() }

    func updateNSView(_ view: TowerRowsView, context: Context) {
        let store = store
        let animate = !context.environment.accessibilityReduceMotion && !context.transaction.disablesAnimations
        view.update(rows, resync: resync, animate: animate, animation: context.transaction.animation) { row in
            AnyView(
                row.equatable()
                    .contentShape(Rectangle())
                    .onTapGesture { withAnimation(Theme.snappy) { store.toggleSelected(row.row.num) } }
                    .environment(store.history)
                    .font(.f1(size: 13))
                    .environment(\.colorScheme, .dark)
                    .ignoresSafeArea()
            )
        }
    }
}

private final class TowerRowsView: NSScrollView {
    private let stack = SlidingStack<TowerRow>(rowHeight: 32, inset: 3)

    init() {
        super.init(frame: .zero)
        drawsBackground = false
        contentView.drawsBackground = false
        hasVerticalScroller = false
        hasHorizontalScroller = false
        horizontalScrollElasticity = .none
        automaticallyAdjustsContentInsets = false
        documentView = stack
    }

    required init?(coder: NSCoder) { fatalError() }

    func update(_ rows: [TowerRow], resync: Int, animate: Bool, animation: Animation?, wrap: (TowerRow) -> AnyView) {
        stack.update(rows, id: \.row.num, resync: resync, animate: animate, animation: animation, wrap: wrap)
        fit()
    }

    override func layout() {
        super.layout()
        fit()
    }

    private func fit() {
        let size = CGSize(width: contentView.bounds.width, height: stack.contentHeight)
        if stack.frame.size != size { stack.setFrameSize(size) }
    }
}

/// Which columns fit, in priority order (src/widgets/TimingTower.tsx columnsFor)
struct Columns: Equatable {
    static let driver: CGFloat = 112, gap: CGFloat = 72, interval: CGFloat = 68, last: CGFloat = 80, best: CGFloat = 80, tyre: CGFloat = 58, pits: CGFloat = 34, sector: CGFloat = 66
    var gap = false, interval = false, pits = false, sectors = false

    init(width: CGFloat, isRace: Bool) {
        var used: CGFloat = 20 + Self.driver + Self.last + Self.best + Self.tyre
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
    let part: Int

    var body: some View {
        HStack(spacing: 0) {
            HStack(spacing: 6) {
                Text("Driver")
                if part > 0 {
                    Text("Q\(part)")
                        .font(.f1(size: 9.5, weight: .black))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 5)
                        .background(Theme.gold, in: RoundedRectangle(cornerRadius: 3))
                }
            }
            .frame(width: Columns.driver, alignment: .leading).padding(.leading, 4)
            if cols.interval { Text("Int").frame(width: Columns.interval, alignment: .trailing) }
            if cols.gap { Text("Gap").frame(width: Columns.gap, alignment: .trailing) }
            Text("Last").frame(width: Columns.last, alignment: .trailing)
            Text("Best").frame(width: Columns.best, alignment: .trailing)
            Text("Tyre").frame(width: Columns.tyre, alignment: .leading).padding(.leading, 12)
            if cols.pits { Text("Pit").frame(width: Columns.pits, alignment: .center) }
            if cols.sectors {
                ForEach(["S1", "S2", "S3"], id: \.self) { Text($0).frame(width: Columns.sector, alignment: .leading).padding(.leading, 10) }
            }
            Spacer(minLength: 0)
        }
        .textCase(.uppercase)
        .font(.f1(size: 10, weight: .bold))
        .tracking(1)
        .foregroundStyle(Theme.dim)
        .padding(.horizontal, 10)
        .frame(height: 30)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 1) }
    }
}

private struct TowerRow: View, Equatable {
    let row: DriverRow
    let cols: Columns
    let isRace: Bool
    let selected: Bool
    let inDropZone: Bool
    let eliminated: Bool

    @State private var hover = false

    static func == (a: Self, b: Self) -> Bool {
        a.row == b.row && a.cols == b.cols && a.isRace == b.isRace && a.selected == b.selected
            && a.inDropZone == b.inDropZone && a.eliminated == b.eliminated
    }

    var body: some View {
        HStack(spacing: 0) {
            driverCell.frame(width: Columns.driver, alignment: .leading)

            if cols.interval {
                intervalCell.frame(width: Columns.interval, alignment: .trailing)
            }
            if cols.gap {
                if row.position == 1 && isRace {
                    Text("LEADER").font(.f1(size: 10, weight: .bold)).tracking(0.8).foregroundStyle(Theme.dim)
                        .padding(.trailing, 8).frame(width: Columns.gap, alignment: .trailing)
                } else {
                    timeText(row.gap, color: Theme.muted).frame(width: Columns.gap, alignment: .trailing)
                }
            }
            timeText(row.lastLap.value, color: cellColor(row.lastLap, plain: Theme.text), weight: .bold, rolls: true)
                // A finished lap lights the time up for a moment
                .frame(width: Columns.last, alignment: .trailing)
            timeText(row.bestLap.value, color: row.bestLap.ob ? Theme.purple : Theme.muted, rolls: true)
                .frame(width: Columns.best, alignment: .trailing)
            TyreHistoryButton(row: row) { tyre }
                .frame(width: Columns.tyre, alignment: .leading)
                .padding(.leading, 12)
            if cols.pits {
                RollingText(text: row.pitStops > 0 ? "\(row.pitStops)" : "", size: 12.5, weight: .regular, color: Theme.muted, alignment: .center)
                    .frame(width: Columns.pits)
            }
            if cols.sectors {
                ForEach(0..<3, id: \.self) { i in
                    sector(row.sectors[i]).frame(width: Columns.sector, alignment: .leading).padding(.leading, 10)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .frame(height: 32)
        // A finished lap lights the time up for a moment (Core Animation)
        .background(alignment: .leading) {
            LapFlash(color: cellColor(row.lastLap, plain: .white), count: row.laps)
                .frame(width: Columns.last - 6, height: 24)
                .offset(x: lastLapX + 4)
        }
        .background { background }
        .overlay(alignment: .bottom) {
            if !selected { Rectangle().fill(Theme.line.opacity(0.6)).frame(height: 1).padding(.horizontal, 10) }
        }
        .opacity(row.status == .out ? 0.45 : eliminated ? 0.6 : 1)
        .onHover { hover = $0 }
        .animation(.easeOut(duration: 0.12), value: hover)
    }

    /// Where the last lap column starts
    private var lastLapX: CGFloat {
        10 + Columns.driver + (cols.interval ? Columns.interval : 0) + (cols.gap ? Columns.gap : 0)
    }

    @ViewBuilder private var background: some View {
        if selected {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(LinearGradient(colors: [Color(hex: row.colorHex).opacity(0.22), Color(hex: row.colorHex).opacity(0.05)], startPoint: .leading, endPoint: .trailing))
                .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Color.white.opacity(0.55), lineWidth: 1))
                .padding(.horizontal, 4).padding(.vertical, 1)
                .transition(.opacity)
        } else if inDropZone {
            Theme.danger.opacity(0.08)
        } else if hover {
            Theme.hover
        }
    }

    /// Position box, team badge, places gained
    private var driverCell: some View {
        HStack(spacing: 6) {
            // Rolls through Core Animation: a SwiftUI roll redraws the text every frame
            RollingText(text: "\(row.position)", size: 12.5, weight: .black, color: positionInk, alignment: .center)
                .frame(width: 24, height: 22)
                .background(positionFill, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            Text(row.tla)
                .font(.f1(size: 13, weight: .bold))
                .tracking(0.4)
                .foregroundStyle(Theme.isLight(row.colorHex) ? .black : .white)
                .frame(width: 46, height: 22)
                .background(
                    LinearGradient(colors: [Color(hex: row.colorHex), Color(hex: row.colorHex).opacity(0.78)], startPoint: .top, endPoint: .bottom),
                    in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                )
                .saturation(eliminated ? 0.3 : 1)
            if isRace, let grid = row.grid, grid > 0, row.status == .run {
                let gained = grid - row.position
                if gained != 0 {
                    HStack(spacing: 1) {
                        Image(systemName: gained > 0 ? "arrowtriangle.up.fill" : "arrowtriangle.down.fill").font(.system(size: 6))
                        Text("\(abs(gained))").font(.f1(size: 10, weight: .bold))
                    }
                    .foregroundStyle(gained > 0 ? Theme.green : Theme.danger)
                    .help("Started P\(grid)")
                    .transition(.opacity)
                }
            }
        }
    }

    private var positionFill: Color {
        switch row.position {
        case 1: Theme.gold
        case 2: Color(hex: "d4d4d8")
        case 3: Color(hex: "d97706")
        default: Theme.secondary
        }
    }

    private var positionInk: Color {
        row.position <= 3 ? .black : eliminated ? Theme.dim : .white
    }

    /// In the pit or out of the session, the interval column says so instead
    @ViewBuilder private var intervalCell: some View {
        switch row.status {
        case .pit, .pitOut, .out, .stopped:
            Text(statusLabel)
                .font(.f1(size: 10, weight: .black))
                .tracking(0.5)
                .foregroundStyle(row.status == .pit ? .black : Theme.text)
                .padding(.horizontal, 6)
                .frame(height: 18)
                .background(row.status == .pit ? Theme.amber : row.status == .pitOut ? Theme.secondary : Theme.danger.opacity(0.75),
                            in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                .padding(.trailing, 8)
                .transition(.scale(scale: 0.7).combined(with: .opacity))
        case .knockedOut, .run:
            timeText(row.interval, color: row.catching ? Theme.green : Theme.text)
        }
    }

    private var statusLabel: String {
        switch row.status {
        case .pit: "IN PIT"
        case .pitOut: "OUT LAP"
        case .out: "OUT"
        case .stopped: "STOP"
        case .knockedOut, .run: ""
        }
    }

    private func cellColor(_ c: TimeCell, plain: Color) -> Color {
        c.ob ? Theme.purple : c.pb ? Theme.green : plain
    }

    /// Lap times roll up to their new value, with Core Animation doing the roll (see RollingText).
    /// Gaps change every second or two for every car, so they just change.
    @ViewBuilder private func timeText(_ s: String, color: Color, weight: Font.Weight = .semibold, rolls: Bool = false) -> some View {
        if rolls {
            RollingText(text: s, size: 13, weight: weight, color: color)
                .padding(.trailing, 8)
        } else {
            Text(s)
                .font(.timing(13, weight: weight))
                .foregroundStyle(color)
                .lineLimit(1)
                .padding(.trailing, 8)
        }
    }

    @ViewBuilder private var tyre: some View {
        if let t = row.tyre {
            HStack(spacing: 6) {
                TowerTyre(compound: t.compound, size: 20)
                .frame(width: 20, height: 20)
                .opacity(t.isNew ? 1 : 0.7)
                .id(t.compound)
                .transition(.scale(scale: 0.5).combined(with: .opacity))
                // Goes up every lap for every car, so it just changes
                Text("\(t.age)")
                    .font(.timing(12))
                    .foregroundStyle(Theme.muted)
            }
            .animation(Theme.roll, value: t.compound)
        }
    }

    private func sector(_ s: SectorCell) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(s.cell.value)
                .font(.timing(12, weight: .semibold))
                .foregroundStyle(cellColor(s.cell, plain: Theme.yellow))
                .frame(height: 14)
            HStack(spacing: 2) {
                ForEach(Array(s.segments.enumerated()), id: \.offset) { _, status in
                    Capsule().fill(Theme.segment(status)).frame(height: 3)
                }
            }
            .frame(width: Columns.sector - 16)
        }
    }
}

/// A tyre as the extension draws it: filled in the compound's colour, letter in the middle
private struct TowerTyre: View {
    let compound: String
    var size: CGFloat = 20

    var body: some View {
        let color = Theme.tyre(compound)
        let light = compound == "MEDIUM" || compound == "HARD"
        Text(Theme.tyreShort(compound))
            .font(.f1(size: size * 0.48, weight: .black))
            .foregroundStyle(light ? Color.black : .white)
            .frame(width: size, height: size)
            .background(Circle().fill(LinearGradient(colors: [color, color.opacity(0.8)], startPoint: .top, endPoint: .bottom)))
            .overlay(Circle().strokeBorder(Color.black.opacity(0.35), lineWidth: 1))
    }
}
