import AppKit
import SwiftUI

/// Speed, gear, RPM and pedals for the picked drivers (the leader when none are picked), with a
/// 20-second speed trace. The numbers, meters and trace are an AppKit view per card that
/// repaints itself 8 times a second while they change: a tick never goes through SwiftUI, so
/// it doesn't make the window lay out the rest of the board again.
struct TelemetryPanel: View {
    let store: PitwallStore
    static let traceMs: Double = 20_000

    var body: some View {
        let nums = shown
        Panel("Telemetry") {
            if nums.isEmpty {
                Text(store.source == .none ? "No session" : "Waiting for car data")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.muted)
            } else if !store.hasCarData && store.source == .live && store.feed?.withToken != true {
                Text("Telemetry comes with your F1 TV sign-in (Sessions → Sign in)")
                    .font(.system(size: 12.5))
                    .foregroundStyle(Theme.muted)
                    .multilineTextAlignment(.center)
                    .padding()
            } else if !store.hasCarData && store.source == .replay && store.replay?.origin == "OpenF1" {
                Text("Loading telemetry from OpenF1…")
                    .font(.system(size: 12.5))
                    .foregroundStyle(Theme.muted)
                    .padding()
            } else {
                // Up to five cards, in as many columns as fit (at least 230 pt each), wrapping into rows
                GeometryReader { geo in
                    let columns = max(1, min(nums.count, Int((geo.size.width - 16 + 8) / 238)))
                    let rows = stride(from: 0, to: nums.count, by: columns).map { Array(nums[$0..<min($0 + columns, nums.count)]) }
                    VStack(spacing: 8) {
                        ForEach(rows, id: \.self) { row in
                            HStack(spacing: 8) {
                                ForEach(row, id: \.self) { num in
                                    TelemetryCard(store: store, num: num, driver: store.driver(num), isLeaderFallback: store.selected.isEmpty)
                                }
                                // Keep a short last row's cards the same width as the rest
                                ForEach(0..<(columns - row.count), id: \.self) { _ in Color.clear.frame(maxWidth: .infinity) }
                            }
                        }
                    }
                    .padding(8)
                }
            }
        }
    }

    private var shown: [String] {
        if !store.selected.isEmpty { return Array(store.selected.prefix(PitwallStore.maxSelected)) }
        return store.leader.map { [$0] } ?? []
    }
}

private struct TelemetryCard: View {
    let store: PitwallStore
    let num: String
    let driver: Driver?
    let isLeaderFallback: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                DriverBadge(tla: driver?.tla ?? num, colorHex: driver?.colorHex ?? "808080")
                Text("#\(num)").font(.system(size: 11)).foregroundStyle(Theme.muted)
                if isLeaderFallback {
                    Text("LEADER")
                        .font(.system(size: 9, weight: .semibold))
                        .tracking(0.6)
                        .foregroundStyle(Theme.muted)
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .background(Theme.secondary, in: RoundedRectangle(cornerRadius: 3))
                        .help("Click drivers in the timing tower to choose")
                }
                Spacer(minLength: 0)
                Text(driver?.team ?? "").font(.system(size: 10)).foregroundStyle(Theme.dim).lineLimit(1)
            }

            Gauges(store: store, num: num, color: driver?.colorHex ?? "ffffff")
                .frame(minHeight: 60)
        }
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.secondary.opacity(0.55), in: RoundedRectangle(cornerRadius: 8))
    }
}

/// Speed and gear, the RPM, throttle and brake meters, and the speed trace
private struct Gauges: NSViewRepresentable {
    let store: PitwallStore
    let num: String
    let color: String

    func makeNSView(context: Context) -> GaugesView { GaugesView(store: store) }

    func updateNSView(_ view: GaugesView, context: Context) {
        view.num = num
        view.color = NSColor(Color(hex: color))
    }
}

/// Draws one car's telemetry. Checks 8 times a second while on screen and repaints only when
/// the sample or the playhead moved, so a paused board costs nothing.
final class GaugesView: NSView {
    private weak var store: PitwallStore?
    private var timer: Timer?
    private var drawnAt: Double = .nan
    private var drawnGen = -1

    var num = "" { didSet { if num != oldValue { needsDisplay = true } } }
    var color = NSColor.white { didSet { if color != oldValue { needsDisplay = true } } }

    init(store: PitwallStore) {
        self.store = store
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        timer?.invalidate()
        timer = nil
        guard window != nil else { return }
        let t = Timer(timeInterval: 0.125, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        t.tolerance = 0.03
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func tick() {
        guard let store else { return }
        let at = store.trackNow()
        let gen = store.buffers.generation
        if at != drawnAt || gen != drawnGen { needsDisplay = true }
    }

    // Fonts and colours, made once
    private static let big = NSFont.monospacedDigitSystemFont(ofSize: 30, weight: .bold)
    private static let label = NSFont.systemFont(ofSize: 9, weight: .semibold)
    private static let small = NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .medium)
    private static let dim = NSColor(Theme.dim)
    private static let muted = NSColor(Theme.muted)
    private static let faint = NSColor(Theme.faint).withAlphaComponent(0.6)
    private static let green = NSColor(Theme.green)
    private static let red = NSColor(Color(hex: "ef4444"))
    private static let grid = NSColor(Theme.border)

    override func draw(_ dirtyRect: NSRect) {
        guard let store else { return }
        let at = store.trackNow()
        drawnAt = at
        drawnGen = store.buffers.generation
        let sample = store.buffers.car(num, at: at)
        let size = bounds.size

        func text(_ string: String, _ font: NSFont, _ color: NSColor, x: CGFloat, y: CGFloat, right: Bool = false, middle: Bool = false) {
            let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
            let s = string as NSString
            let w = right || middle ? s.size(withAttributes: attrs) : .zero
            s.draw(at: CGPoint(x: right ? x - w.width : x, y: middle ? y - w.height / 2 : y), withAttributes: attrs)
        }

        // Speed and gear
        text(sample.map { "\(Int($0.speed))" } ?? "–", Self.big, .white, x: 0, y: -2)
        text("KM/H", Self.label, Self.dim, x: 0, y: 36)
        text(sample.map { $0.gear == 0 ? "N" : "\($0.gear)" } ?? "–", Self.big, .white, x: 72, y: -2)
        text("GEAR", Self.label, Self.dim, x: 72, y: 36)

        // Meters
        let x0: CGFloat = 116, barX = x0 + 30
        let barW = max(size.width - barX - 40, 10)
        let meters: [(String, Double, String, NSColor)] = [
            ("RPM", Double(sample?.rpm ?? 0) / 13_000, sample.map { "\(Int($0.rpm))" } ?? "", Self.muted),
            ("THR", Double(sample?.throttle ?? 0) / 100, "", Self.green),
            ("BRK", Double(sample?.brake ?? 0) / 100, "", Self.red),
        ]
        for (i, m) in meters.enumerated() {
            let y = 8 + CGFloat(i) * 15
            text(m.0, Self.label, Self.dim, x: x0, y: y, middle: true)
            Self.faint.setFill()
            NSBezierPath(roundedRect: CGRect(x: barX, y: y - 2.5, width: barW, height: 5), xRadius: 2.5, yRadius: 2.5).fill()
            let w = barW * min(max(m.1, 0), 1)
            if w > 0 {
                m.3.setFill()
                NSBezierPath(roundedRect: CGRect(x: barX, y: y - 2.5, width: w, height: 5), xRadius: 2.5, yRadius: 2.5).fill()
            }
            if !m.2.isEmpty { text(m.2, Self.small, Self.dim, x: size.width, y: y, right: true, middle: true) }
        }

        // Speed over the last 20 seconds, newest on the right
        let top: CGFloat = 56
        let h = size.height - top
        guard h > 10 else { return }
        Self.grid.setStroke()
        for kmh in [100.0, 200.0, 300.0] {
            let y = top + h * (1 - kmh / 350)
            let line = NSBezierPath()
            line.move(to: CGPoint(x: 0, y: y))
            line.line(to: CGPoint(x: size.width, y: y))
            line.lineWidth = 0.5
            line.stroke()
        }
        let trace = store.buffers.carHistory(num, from: at - TelemetryPanel.traceMs, to: at)
        guard trace.count > 1 else { return }
        let path = NSBezierPath()
        for (i, s) in trace.enumerated() {
            let p = CGPoint(x: size.width * (1 - (at - s.t) / TelemetryPanel.traceMs), y: top + h * (1 - Double(s.speed) / 350))
            if i == 0 { path.move(to: p) } else { path.line(to: p) }
        }
        path.lineWidth = 1.5
        path.lineJoinStyle = .round
        color.setStroke()
        path.stroke()
    }
}
