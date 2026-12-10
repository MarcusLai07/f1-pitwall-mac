import SwiftUI

/// Race trace: each car's gap to the leader lap by lap in races and sprints; in practice and
/// qualifying, where gaps mean little, the lap times of the picked drivers (else the top five).
/// Picked drivers stand out. A port of src/drawer/RaceTrace.tsx.
///
/// The lines draw in from the left when the tab opens, and when a lap comes in the axes ease
/// out to take it, so the new piece of each line grows in from the right edge.
struct RaceTraceChart: View {
    let store: PitwallStore
    @State private var reveal: Double = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let history = store.history
        let isRace = history.kind == .race
        let series = Self.series(order: history.order, laps: history.laps, selected: store.selected, isRace: isRace)
        if series.isEmpty {
            EmptyNote(store.source == .none
                ? "No session"
                : "\(isRace ? "The race trace" : "The lap-time chart") builds lap by lap from when Pit Wall starts watching. A replay builds it from the start of the recording.",
                symbol: "chart.xyaxis.line")
        } else {
            let domain = TraceDomain(series: series, isRace: isRace)
            TraceCanvas(series: series, isRace: isRace, domain: domain, reveal: reveal)
                .animation(reduceMotion ? nil : Theme.reorder, value: domain)
                .onAppear {
                    guard reveal < 1 else { return }
                    if reduceMotion { reveal = 1 } else { withAnimation(.easeOut(duration: 0.8)) { reveal = 1 } }
                }
        }
    }

    struct Series {
        var num: String
        var tla: String
        var color: Color
        var points: [CGPoint] // x: lap, y: gap or lap time, seconds
        var highlighted: Bool
    }

    static func series(order: [DriverHead], laps: [String: [LapPoint]], selected: [String], isRace: Bool) -> [Series] {
        // The lap-time view shows only a few drivers: the picked ones, else the top five
        let shown = isRace ? order.map(\.num) : selected.isEmpty ? order.prefix(5).map(\.num) : selected
        let best = laps.values.joined().compactMap(\.time).min() ?? .infinity
        return shown.compactMap { num in
            let head = order.first { $0.num == num }
            let points = (laps[num] ?? []).compactMap { p -> CGPoint? in
                let y: Double? = isRace ? p.gap : p.time.flatMap { $0 <= best * 1.07 ? $0 : nil }
                return y.map { CGPoint(x: Double(p.lap), y: $0) }
            }
            guard !points.isEmpty else { return nil }
            return Series(num: num, tla: head?.tla ?? num, color: Self.readable(head?.colorHex ?? "808080"), points: points,
                          highlighted: selected.isEmpty || selected.contains(num))
        }
    }

    /// A team colour that shows on the dark chart (Cadillac's is near black)
    private static func readable(_ hex: String) -> Color {
        let v = UInt32(hex.trimmingCharacters(in: CharacterSet(charactersIn: "#")), radix: 16) ?? 0
        let luma = (Double((v >> 16) & 0xff) * 299 + Double((v >> 8) & 0xff) * 587 + Double(v & 0xff) * 114) / 1000
        return luma < 60 ? Color(hex: "a1a1aa") : Color(hex: hex)
    }
}

/// What the axes span: laps across, seconds down. Animatable, so a new lap or a wider spread of
/// gaps eases the scale over rather than jumping.
private struct TraceDomain: Equatable {
    var x0: Double, x1: Double, y0: Double, y1: Double

    init(series: [RaceTraceChart.Series], isRace: Bool) {
        let all = series.flatMap(\.points)
        let xs = all.map(\.x), ys = all.map(\.y)
        x0 = xs.min() ?? 0
        x1 = max(x0 + 1, xs.max() ?? 1)
        // Race: leader on top, gaps downward (capped so one straggler doesn't flatten the rest)
        if isRace {
            y0 = 0
            y1 = min(max(5, ys.max() ?? 5), 90)
        } else {
            y0 = (ys.min() ?? 0) - 0.2
            y1 = (ys.max() ?? 1) + 0.2
        }
    }

    var animatableData: AnimatablePair<AnimatablePair<Double, Double>, AnimatablePair<Double, Double>> {
        get { AnimatablePair(AnimatablePair(x0, x1), AnimatablePair(y0, y1)) }
        set {
            x0 = newValue.first.first
            x1 = newValue.first.second
            y0 = newValue.second.first
            y1 = newValue.second.second
        }
    }
}

/// The chart, redrawn at each step while its domain or reveal animates (a lap at a time, so rarely)
private struct TraceCanvas: View, Animatable {
    let series: [RaceTraceChart.Series]
    let isRace: Bool
    var domain: TraceDomain
    var reveal: Double

    var animatableData: AnimatablePair<TraceDomain.AnimatableData, Double> {
        get { AnimatablePair(domain.animatableData, reveal) }
        set {
            domain.animatableData = newValue.first
            reveal = newValue.second
        }
    }

    var body: some View {
        Canvas { ctx, size in
            TraceDrawing(series: series, isRace: isRace, domain: domain, reveal: reveal).draw(in: &ctx, size: size)
        }
    }
}

private extension TraceDomain {
    typealias AnimatableData = AnimatablePair<AnimatablePair<Double, Double>, AnimatablePair<Double, Double>>
}

private struct TraceDrawing {
    let series: [RaceTraceChart.Series]
    let isRace: Bool
    let domain: TraceDomain
    let reveal: Double

    private static let right: CGFloat = 48, top: CGFloat = 14, bottom: CGFloat = 26
    /// Room for the y labels: "+40s", or lap times like "1:24.000"
    private var left: CGFloat { isRace ? 50 : 62 }

    private static let grid = Color.white.opacity(0.06)
    private static let label = Theme.dim

    func draw(in ctx: inout GraphicsContext, size: CGSize) {
        guard !series.isEmpty else { return }
        let w = max(200, size.width), h = max(120, size.height)
        let (x0, x1, y0, y1) = (domain.x0, domain.x1, domain.y0, domain.y1)
        let plot = CGRect(x: left, y: Self.top, width: w - left - Self.right, height: h - Self.top - Self.bottom)
        let sx = { (x: Double) in plot.minX + (x - x0) / max(x1 - x0, 0.0001) * plot.width }
        let sy = { (y: Double) in plot.minY + (min(y, y1) - y0) / ((y1 - y0) == 0 ? 1 : (y1 - y0)) * plot.height }

        // Grid and axes: hairlines, labels in small caps
        for t in Self.niceTicks(y0, y1, 5) {
            let y = sy(t)
            guard y >= plot.minY - 0.5, y <= plot.maxY + 0.5 else { continue }
            var line = Path()
            line.move(to: CGPoint(x: plot.minX, y: y))
            line.addLine(to: CGPoint(x: plot.maxX, y: y))
            let leader = isRace && t == 0
            ctx.stroke(line, with: .color(leader ? Color.white.opacity(0.12) : Self.grid), style: StrokeStyle(lineWidth: 1, dash: leader ? [] : [2, 4]))
            let text = leader
                ? Text("LEADER").font(.caps(9)).tracking(0.9)
                : Text(isRace ? "+\(Self.number(t))s" : Format.lap(t)).font(.timing(10, weight: .semibold))
            ctx.draw(text.foregroundColor(Self.label), at: CGPoint(x: plot.minX - 8, y: y), anchor: .trailing)
        }
        let xTicks = Self.niceTicks(x0, x1, 8).filter { $0 == $0.rounded() }
        for t in xTicks {
            let x = sx(t)
            guard x >= plot.minX - 0.5, x <= plot.maxX + 0.5 else { continue }
            var tick = Path()
            tick.move(to: CGPoint(x: x, y: plot.maxY + 2))
            tick.addLine(to: CGPoint(x: x, y: plot.maxY + 5))
            ctx.stroke(tick, with: .color(Color.white.opacity(0.14)), lineWidth: 1)
            let text = t == xTicks.first
                ? Text("LAP \(Int(t))").font(.caps(9)).tracking(0.9)
                : Text("\(Int(t))").font(.timing(10, weight: .semibold))
            ctx.draw(text.foregroundColor(Self.label), at: CGPoint(x: x, y: h - 9), anchor: .center)
        }

        // The lines draw in from the left on opening; a new lap's piece grows in from the right edge
        var lines = ctx
        lines.clip(to: Path(CGRect(x: plot.minX - 4, y: 0, width: (plot.width + 8) * reveal, height: h)))
        let thick = series.filter(\.highlighted).count <= 6
        // The rest first, faded, then the highlighted ones on top
        for s in series.sorted(by: { !$0.highlighted && $1.highlighted }) {
            var path = Path()
            for (i, p) in s.points.enumerated() {
                let pt = CGPoint(x: sx(p.x), y: sy(p.y))
                if i == 0 { path.move(to: pt) } else { path.addLine(to: pt) }
            }
            if s.highlighted {
                // A soft glow under the line
                lines.stroke(path, with: .color(s.color.opacity(0.16)), style: StrokeStyle(lineWidth: thick ? 6 : 4, lineCap: .round, lineJoin: .round))
                lines.stroke(path, with: .color(s.color), style: StrokeStyle(lineWidth: thick ? 2 : 1.5, lineCap: .round, lineJoin: .round))
            } else {
                lines.stroke(path, with: .color(s.color.opacity(0.24)), style: StrokeStyle(lineWidth: 1.25, lineCap: .round, lineJoin: .round))
            }
            if !isRace {
                for p in s.points {
                    let r: CGFloat = s.highlighted ? 2.4 : 1.8
                    lines.fill(Path(ellipseIn: CGRect(x: sx(p.x) - r, y: sy(p.y) - r, width: 2 * r, height: 2 * r)),
                               with: .color(s.highlighted ? s.color : s.color.opacity(0.24)))
                }
            }
        }

        // End-of-line dots and labels, nudged apart so they stay readable; they come in last
        let shown = max(0, (reveal - 0.75) / 0.25)
        guard shown > 0 else { return }
        var labels = series.filter(\.highlighted).map { s in
            (s: s, end: CGPoint(x: min(sx(s.points.last!.x), plot.maxX), y: sy(s.points.last!.y)), y: sy(s.points.last!.y))
        }
        .sorted { $0.y < $1.y }
        for i in labels.indices.dropFirst() { labels[i].y = max(labels[i].y, labels[i - 1].y + 12) }
        var marks = ctx
        marks.opacity = shown
        for l in labels {
            marks.fill(Path(ellipseIn: CGRect(x: l.end.x - 3, y: l.end.y - 3, width: 6, height: 6)), with: .color(l.s.color))
            marks.stroke(Path(ellipseIn: CGRect(x: l.end.x - 3, y: l.end.y - 3, width: 6, height: 6)), with: .color(Theme.background), lineWidth: 1)
            marks.draw(Text(l.s.tla).font(.f1(size: 10, weight: .bold)).tracking(0.3).foregroundColor(l.s.color),
                       at: CGPoint(x: min(l.end.x + 7, w - Self.right + 8), y: l.y), anchor: .leading)
        }
    }

    private static func number(_ v: Double) -> String {
        v == v.rounded() ? String(Int(v)) : String(format: "%g", v)
    }

    static func niceTicks(_ min: Double, _ max: Double, _ count: Double) -> [Double] {
        let span = max - min == 0 ? 1 : max - min
        let raw = span / count
        let mag = pow(10, (log10(raw)).rounded(.down))
        let step = [1.0, 2, 5, 10].map { $0 * mag }.first { $0 >= raw } ?? raw
        var out: [Double] = []
        var t = (min / step).rounded(.up) * step
        while t <= max + 1e-9 {
            out.append((t * 1e6).rounded() / 1e6)
            t += step
        }
        return out
    }
}
