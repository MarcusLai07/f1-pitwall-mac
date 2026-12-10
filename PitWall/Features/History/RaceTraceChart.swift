import SwiftUI

/// Race trace: each car's gap to the leader lap by lap in races and sprints; in practice and
/// qualifying, where gaps mean little, the lap times of the picked drivers (else the top five).
/// Picked drivers stand out. A port of src/drawer/RaceTrace.tsx.
struct RaceTraceChart: View {
    let store: PitwallStore

    var body: some View {
        let history = store.history
        let isRace = history.kind == .race
        let series = Self.series(order: history.order, laps: history.laps, selected: store.selected, isRace: isRace)
        if series.isEmpty {
            EmptyNote(store.source == .none
                ? "No session"
                : "\(isRace ? "The race trace" : "The lap-time chart") builds lap by lap from when Pit Wall starts watching. A replay builds it from the start of the recording.")
        } else {
            Canvas { ctx, size in
                TraceDrawing(series: series, isRace: isRace).draw(in: &ctx, size: size)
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
            return Series(num: num, tla: head?.tla ?? num, color: Color(hex: head?.colorHex ?? "808080"), points: points,
                          highlighted: selected.isEmpty || selected.contains(num))
        }
    }
}

private struct TraceDrawing {
    let series: [RaceTraceChart.Series]
    let isRace: Bool

    private static let right: CGFloat = 46, top: CGFloat = 12, bottom: CGFloat = 24
    /// Room for the y labels: "+40s", or lap times like "1:24.000"
    private var left: CGFloat { isRace ? 46 : 60 }

    func draw(in ctx: inout GraphicsContext, size: CGSize) {
        let all = series.flatMap(\.points)
        guard !all.isEmpty else { return }
        let w = max(200, size.width), h = max(120, size.height)
        let minX = all.map(\.x).min()!
        let maxX = max(minX + 1, all.map(\.x).max()!)
        let ys = all.map(\.y)
        // Race: leader on top, gaps downward (capped so one straggler doesn't flatten the rest)
        let (y0, y1) = isRace ? (0.0, min(max(5, ys.max()!), 90)) : (ys.min()! - 0.2, ys.max()! + 0.2)
        let sx = { (x: Double) in left + (x - minX) / (maxX - minX) * (w - left - Self.right) }
        let sy = { (y: Double) in Self.top + (min(y, y1) - y0) / ((y1 - y0) == 0 ? 1 : (y1 - y0)) * (h - Self.top - Self.bottom) }

        // Grid and axes
        for t in Self.niceTicks(y0, y1, 5) {
            var line = Path()
            line.move(to: CGPoint(x: left, y: sy(t)))
            line.addLine(to: CGPoint(x: w - Self.right, y: sy(t)))
            ctx.stroke(line, with: .color(Theme.border), style: StrokeStyle(lineWidth: 1, dash: [2, 3]))
            let label = isRace ? (t == 0 ? "Leader" : "+\(Self.number(t))s") : Format.lap(t)
            ctx.draw(Text(label).font(.timing(10, weight: .regular)).foregroundColor(Theme.dim),
                     at: CGPoint(x: left - 6, y: sy(t)), anchor: .trailing)
        }
        let xTicks = Self.niceTicks(minX, maxX, 8).filter { $0 == $0.rounded() }
        for t in xTicks {
            ctx.draw(Text(t == xTicks.first ? "Lap \(Int(t))" : "\(Int(t))").font(.timing(10, weight: .regular)).foregroundColor(Theme.dim),
                     at: CGPoint(x: sx(t), y: h - 8), anchor: .center)
        }

        // Lines: the rest first, faded, then the highlighted ones on top
        let thick = series.filter(\.highlighted).count <= 6
        for s in series.sorted(by: { !$0.highlighted && $1.highlighted }) {
            let color = s.highlighted ? s.color : s.color.opacity(0.22)
            var path = Path()
            for (i, p) in s.points.enumerated() {
                let pt = CGPoint(x: sx(p.x), y: sy(p.y))
                if i == 0 { path.move(to: pt) } else { path.addLine(to: pt) }
            }
            ctx.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: s.highlighted && thick ? 2.25 : 1.5, lineJoin: .round))
            if !isRace {
                for p in s.points {
                    ctx.fill(Path(ellipseIn: CGRect(x: sx(p.x) - 2.2, y: sy(p.y) - 2.2, width: 4.4, height: 4.4)), with: .color(color))
                }
            }
        }

        // End-of-line labels, nudged apart so they stay readable
        var labels = series.filter(\.highlighted).map { s in
            (s: s, x: sx(s.points.last!.x), y: sy(s.points.last!.y))
        }
        .sorted { $0.y < $1.y }
        for i in labels.indices.dropFirst() { labels[i].y = max(labels[i].y, labels[i - 1].y + 11) }
        for l in labels {
            ctx.draw(Text(l.s.tla).font(.system(size: 10, weight: .bold)).foregroundColor(l.s.color),
                     at: CGPoint(x: min(l.x + 5, w - Self.right + 6), y: l.y), anchor: .leading)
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
