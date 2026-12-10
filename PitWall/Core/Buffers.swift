import Foundation

// Per-car sample buffers for the high-rate topics (Position ~4 Hz, CarData ~4 Hz). Kept
// outside SwiftUI's observation: the map reads them every frame it draws and the telemetry
// on a ticker, interpolating at the current track time. A port of src/data/buffers.ts.

struct PosSample {
    var t: Double // track time, epoch ms
    var x: Float
    var y: Float
    var z: Float
    var onTrack: Bool
}

struct CarSample {
    var t: Double
    var rpm: Float
    var speed: Float
    var gear: Int8
    var throttle: Float // 0...100
    var brake: Float // 0 or 100
}

/// One frame of Position.z: every car's place on track at `t`. Coordinates are F1's, in decimetres.
struct PositionFrame {
    var t: Double
    var entries: [(num: String, x: Float, y: Float, z: Float, onTrack: Bool)]
}

/// One frame of CarData.z
struct CarDataFrame {
    var t: Double
    var cars: [(num: String, rpm: Float, speed: Float, gear: Int8, throttle: Float, brake: Float)]
}

@MainActor
final class TelemetryBuffers {
    static let posKeepMs: Double = 20_000
    static let carKeepMs: Double = 90_000
    /// Longer on-track traces, for drawing a track from live positions when there's no stored shape
    static let traceKeepMs: Double = 300_000

    private(set) var positions: [String: [PosSample]] = [:]
    private(set) var cars: [String: [CarSample]] = [:]
    private(set) var traces: [String: [PosSample]] = [:]
    private var lastPosT = -Double.infinity
    private var lastCarT = -Double.infinity

    /// Bumped whenever new samples arrive, so a renderer can tell if anything moved
    private(set) var generation = 0

    func reset() {
        positions.removeAll(keepingCapacity: true)
        cars.removeAll(keepingCapacity: true)
        traces.removeAll(keepingCapacity: true)
        lastPosT = -.infinity
        lastCarT = -.infinity
        generation &+= 1
    }

    func ingest(positions frames: [PositionFrame]) {
        guard !frames.isEmpty else { return }
        for frame in frames {
            guard frame.t > lastPosT else { continue }
            lastPosT = frame.t
            for e in frame.entries {
                positions[e.num, default: []].append(PosSample(t: frame.t, x: e.x, y: e.y, z: e.z, onTrack: e.onTrack))
                if e.onTrack && (e.x != 0 || e.y != 0) {
                    traces[e.num, default: []].append(PosSample(t: frame.t, x: e.x, y: e.y, z: e.z, onTrack: true))
                }
            }
        }
        Self.trim(&positions, before: lastPosT - Self.posKeepMs)
        Self.trim(&traces, before: lastPosT - Self.traceKeepMs)
        generation &+= 1
    }

    func ingest(carData frames: [CarDataFrame]) {
        guard !frames.isEmpty else { return }
        for frame in frames {
            guard frame.t > lastCarT else { continue }
            lastCarT = frame.t
            for c in frame.cars {
                cars[c.num, default: []].append(CarSample(t: frame.t, rpm: c.rpm, speed: c.speed, gear: c.gear, throttle: c.throttle, brake: c.brake))
            }
        }
        Self.trim(&cars, before: lastCarT - Self.carKeepMs)
        generation &+= 1
    }

    private static func trim<T>(_ map: inout [String: [T]], before: Double) where T: TimedSample {
        for key in map.keys {
            guard let list = map[key], list.count > 1, list[0].t < before else { continue }
            var i = 0
            while i < list.count - 1 && list[i].t < before { i += 1 }
            map[key]!.removeFirst(i)
        }
    }

    /// Index of the last sample with t <= at, or -1
    private static func lastAtOrBefore<T: TimedSample>(_ list: [T], _ at: Double) -> Int {
        var lo = 0, hi = list.count - 1, ans = -1
        while lo <= hi {
            let mid = (lo + hi) >> 1
            if list[mid].t <= at { ans = mid; lo = mid + 1 } else { hi = mid - 1 }
        }
        return ans
    }

    /// Interpolated position at track time `at`; holds the nearest sample at the edges.
    func position(of num: String, at: Double) -> PosSample? {
        guard let list = positions[num], let first = list.first, let last = list.last else { return nil }
        let i = Self.lastAtOrBefore(list, at)
        if i < 0 { return first }
        if i >= list.count - 1 { return last }
        let a = list[i], b = list[i + 1]
        // Don't glide across a gap (a car off the feed): snap instead
        if b.t - a.t > 3000 { return a }
        let k = Float((at - a.t) / (b.t - a.t))
        return PosSample(t: at, x: a.x + (b.x - a.x) * k, y: a.y + (b.y - a.y) * k, z: a.z + (b.z - a.z) * k, onTrack: a.onTrack)
    }

    func car(_ num: String, at: Double) -> CarSample? {
        guard let list = cars[num], !list.isEmpty else { return nil }
        let i = Self.lastAtOrBefore(list, at)
        return i < 0 ? nil : list[i]
    }

    func carHistory(_ num: String, from: Double, to: Double) -> ArraySlice<CarSample> {
        guard let list = cars[num], !list.isEmpty else { return [] }
        let end = Self.lastAtOrBefore(list, to)
        guard end >= 0 else { return [] }
        var start = end
        while start > 0 && list[start - 1].t >= from { start -= 1 }
        return list[start...end]
    }
}

protocol TimedSample { var t: Double { get } }
extension PosSample: TimedSample {}
extension CarSample: TimedSample {}
