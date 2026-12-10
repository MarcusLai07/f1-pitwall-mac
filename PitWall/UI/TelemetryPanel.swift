import SwiftUI

/// Speed, gear, RPM and pedals for the picked drivers (the leader when none are picked), with a
/// 20-second speed trace. Redraws 8 times a second only while time is moving.
struct TelemetryPanel: View {
    let store: PitwallStore
    static let traceMs: Double = 20_000

    var body: some View {
        let nums = shown
        Panel("Telemetry") {
            let hasCarData = nums.contains { store.buffers.cars[$0]?.isEmpty == false }
            if nums.isEmpty {
                Text(store.source == .none ? "No session" : "Waiting for car data")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.muted)
            } else if !hasCarData && store.source == .live && store.feed?.withToken != true {
                Text("Telemetry comes with your F1 TV sign-in (Sessions → Sign in)")
                    .font(.system(size: 12.5))
                    .foregroundStyle(Theme.muted)
                    .multilineTextAlignment(.center)
                    .padding()
            } else if !hasCarData && store.source == .replay && store.replay?.origin == "OpenF1" {
                Text("Loading telemetry from OpenF1…")
                    .font(.system(size: 12.5))
                    .foregroundStyle(Theme.muted)
                    .padding()
            } else {
                // Ticks only while the clock runs and there's car data: otherwise it costs nothing
                TimelineView(.animation(minimumInterval: 0.125, paused: !store.isClockRunning || !hasCarData)) { _ in
                    let at = store.trackNow()
                    HStack(spacing: 8) {
                        ForEach(nums.prefix(3), id: \.self) { num in
                            TelemetryCard(
                                driver: store.drivers.first { $0.num == num },
                                num: num,
                                sample: store.buffers.car(num, at: at),
                                trace: Array(store.buffers.carHistory(num, from: at - Self.traceMs, to: at)),
                                at: at,
                                isLeaderFallback: store.selected.isEmpty
                            )
                        }
                    }
                    .padding(8)
                }
            }
        }
    }

    private var shown: [String] {
        if !store.selected.isEmpty { return store.selected }
        let lines = store.state["TimingData"]?["Lines"]?.object ?? [:]
        let leader = lines.min { ($0.value["Line"]?.int ?? 99) < ($1.value["Line"]?.int ?? 99) }?.key
        return leader.map { [$0] } ?? []
    }
}

private struct TelemetryCard: View {
    let driver: Driver?
    let num: String
    let sample: CarSample?
    let trace: [CarSample]
    let at: Double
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

            HStack(alignment: .firstTextBaseline, spacing: 14) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(sample.map { "\(Int($0.speed))" } ?? "–")
                        .font(.timing(30, weight: .bold))
                    Text("KM/H").font(.system(size: 9, weight: .semibold)).foregroundStyle(Theme.dim)
                }
                VStack(alignment: .leading, spacing: 0) {
                    Text(sample.map { $0.gear == 0 ? "N" : "\($0.gear)" } ?? "–")
                        .font(.timing(30, weight: .bold))
                    Text("GEAR").font(.system(size: 9, weight: .semibold)).foregroundStyle(Theme.dim)
                }
                VStack(alignment: .leading, spacing: 5) {
                    Meter(label: "RPM", value: Double(sample?.rpm ?? 0) / 13_000, text: sample.map { "\(Int($0.rpm))" } ?? "", color: Theme.muted)
                    Meter(label: "THR", value: Double(sample?.throttle ?? 0) / 100, text: "", color: Theme.green)
                    Meter(label: "BRK", value: Double(sample?.brake ?? 0) / 100, text: "", color: Color(hex: "ef4444"))
                }
            }

            SpeedTrace(trace: trace, at: at, color: driver?.color ?? .white)
                .frame(maxHeight: .infinity)
        }
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.secondary.opacity(0.55), in: RoundedRectangle(cornerRadius: 8))
    }
}

private struct Meter: View {
    let label: String
    let value: Double
    let text: String
    let color: Color

    var body: some View {
        HStack(spacing: 6) {
            Text(label).font(.system(size: 9, weight: .semibold)).foregroundStyle(Theme.dim).frame(width: 24, alignment: .leading)
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(Theme.faint.opacity(0.6))
                    Capsule().fill(color).frame(width: g.size.width * min(max(value, 0), 1))
                }
            }
            .frame(height: 5)
            Text(text).font(.timing(9.5)).foregroundStyle(Theme.dim).frame(width: 34, alignment: .trailing)
        }
    }
}

/// Speed over the last 20 seconds, newest on the right
private struct SpeedTrace: View {
    let trace: [CarSample]
    let at: Double
    let color: Color

    var body: some View {
        Canvas { ctx, size in
            for kmh in [100.0, 200.0, 300.0] {
                let y = size.height * (1 - kmh / 350)
                ctx.stroke(Path { $0.move(to: CGPoint(x: 0, y: y)); $0.addLine(to: CGPoint(x: size.width, y: y)) }, with: .color(Theme.border), lineWidth: 0.5)
            }
            guard trace.count > 1 else { return }
            var path = Path()
            for (i, s) in trace.enumerated() {
                let x = size.width * (1 - (at - s.t) / TelemetryPanel.traceMs)
                let y = size.height * (1 - Double(s.speed) / 350)
                if i == 0 { path.move(to: CGPoint(x: x, y: y)) } else { path.addLine(to: CGPoint(x: x, y: y)) }
            }
            ctx.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: 1.5, lineJoin: .round))
        }
        .frame(minHeight: 40)
    }
}
