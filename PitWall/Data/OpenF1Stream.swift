import Foundation
import QuartzCore

// Car positions and telemetry for an OpenF1 replay. OpenF1 gives each car's samples at its own
// times (about 3.7 a second); they're resampled onto one 250 ms grid, the shape F1's archive has,
// so the replay plays them the same way. The grid fills in 2.5-minute windows, nearest the playhead
// first, and only up to 20 minutes ahead: a whole race is ~100 requests and OpenF1 allows 30 a minute.

/// What the stream needs to know about a session, worked out with its timing
struct OpenF1Plan: Sendable {
    var key: Int
    var nums: [String]
    var start: Double // epoch ms
    var end: Double
}

/// The grid and the resampling, off the main actor
enum OpenF1Grid {
    static let stepMs: Double = 250
    static let slotMs: Double = 150_000
    static let rowsPerSlot = Int(slotMs / stepMs)
    /// Interpolate between samples at most this far apart (a gap means the car stopped reporting)
    static let bridgeMs: Double = 2000
    /// Without a neighbour, a sample stands for this long either side
    static let holdMs: Double = 400
    /// Telemetry holds its last sample this long
    static let carHoldMs: Double = 1000

    private struct Pos { var t: Double; var x: Int32; var y: Int32; var z: Int32 }
    private struct Car { var t: Double; var rpm: Int16; var speed: Int16; var gear: Int16; var throttle: Int16; var brake: Int16 }

    /// Location rows → `rows` grid rows from `gridStart`, each [status, x, y, z] per car slot
    static func locations(_ data: Data, slots: [String: Int], cars: Int, gridStart: Double, rows: Int) -> [Int32] {
        var out = [Int32](repeating: 0, count: rows * cars * 4)
        var samples = [[Pos]](repeating: [], count: cars)
        autoreleasepool {
            guard let list = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else { return }
            for r in list {
                guard let n = r["driver_number"] as? NSNumber, let s = slots[n.stringValue],
                      let d = r["date"] as? String, let t = OpenF1.ms(d),
                      let x = r["x"] as? NSNumber, let y = r["y"] as? NSNumber, let z = r["z"] as? NSNumber else { continue }
                let p = Pos(t: t, x: x.int32Value, y: y.int32Value, z: z.int32Value)
                // All zeros: the car isn't reporting (in the garage, or before the session)
                if p.x == 0 && p.y == 0 && p.z == 0 { continue }
                samples[s].append(p)
            }
        }
        for s in 0..<cars {
            var list = samples[s]
            guard !list.isEmpty else { continue }
            list.sort { $0.t < $1.t }
            var j = 0
            for r in 0..<rows {
                let g = gridStart + Double(r) * stepMs
                while j + 1 < list.count && list[j + 1].t <= g { j += 1 }
                let a = list[j]
                var v: (Int32, Int32, Int32)?
                if a.t <= g, j + 1 < list.count, list[j + 1].t - a.t <= bridgeMs {
                    let b = list[j + 1]
                    let f = (g - a.t) / (b.t - a.t)
                    func mix(_ p: Int32, _ q: Int32) -> Int32 { Int32((Double(p) + Double(q - p) * f).rounded()) }
                    v = (mix(a.x, b.x), mix(a.y, b.y), mix(a.z, b.z))
                } else if abs(g - a.t) <= holdMs {
                    v = (a.x, a.y, a.z)
                }
                guard let v else { continue }
                let p = (r * cars + s) * 4
                out[p] = 1
                out[p + 1] = v.0
                out[p + 2] = v.1
                out[p + 3] = v.2
            }
        }
        return out
    }

    /// car_data rows → grid rows, each [present, rpm, speed, gear, throttle, brake] per car slot
    static func carData(_ data: Data, slots: [String: Int], cars: Int, gridStart: Double, rows: Int) -> [Int16] {
        var out = [Int16](repeating: 0, count: rows * cars * 6)
        var samples = [[Car]](repeating: [], count: cars)
        autoreleasepool {
            guard let list = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else { return }
            for r in list {
                guard let n = r["driver_number"] as? NSNumber, let s = slots[n.stringValue],
                      let d = r["date"] as? String, let t = OpenF1.ms(d) else { continue }
                func v(_ k: String) -> Int16 { Int16(clamping: (r[k] as? NSNumber)?.intValue ?? 0) }
                samples[s].append(Car(t: t, rpm: v("rpm"), speed: v("speed"), gear: v("n_gear"), throttle: v("throttle"), brake: v("brake")))
            }
        }
        for s in 0..<cars {
            var list = samples[s]
            guard !list.isEmpty else { continue }
            list.sort { $0.t < $1.t }
            var j = 0
            for r in 0..<rows {
                let g = gridStart + Double(r) * stepMs
                while j + 1 < list.count && list[j + 1].t <= g { j += 1 }
                let a = list[j]
                guard a.t <= g, g - a.t <= carHoldMs else { continue }
                let p = (r * cars + s) * 6
                out[p] = 1
                out[p + 1] = a.rpm
                out[p + 2] = a.speed
                out[p + 3] = a.gear
                out[p + 4] = a.throttle
                out[p + 5] = a.brake
            }
        }
        return out
    }
}

@MainActor
final class OpenF1Stream {
    private static let aheadSlots = 8 // 20 minutes past the playhead's window
    private static let maxLoading = 3
    private static let marginMs: Double = 2000
    private static let maxTries = 4

    private enum Kind: Int { case location = 0, car = 1 }
    private enum SlotState: Equatable {
        case idle, loading, done
        case failed(tries: Int, retryAt: Double)
    }
    private enum Filled: Sendable {
        case location([Int32])
        case car([Int16])
    }

    let key: Int
    let nums: [String]
    private let slotOf: [String: Int]
    let times: [Double]
    private var pos: [Int32]
    private var car: [Int16]
    private var state: [[SlotState]]
    private var playheadSlot = 0
    private var loading = 0
    private var tasks: [Int: Task<Void, Never>] = [:]
    private var stopped = false
    /// The session is long over: windows are kept on disk once loaded
    private let settled: Bool

    /// A window landed: the track times it covers (rows before the playhead need reading again)
    var onLoaded: ((ClosedRange<Double>) -> Void)?

    init(plan: OpenF1Plan) {
        key = plan.key
        nums = plan.nums
        settled = OpenF1.isSettled(end: plan.end)
        slotOf = Dictionary(uniqueKeysWithValues: plan.nums.enumerated().map { ($1, $0) })
        let start = (plan.start / OpenF1Grid.stepMs).rounded(.down) * OpenF1Grid.stepMs
        let count = max(1, Int(((plan.end - start) / OpenF1Grid.stepMs).rounded(.up)) + 1)
        times = (0..<count).map { start + Double($0) * OpenF1Grid.stepMs }
        pos = [Int32](repeating: 0, count: count * plan.nums.count * 4)
        car = [Int16](repeating: 0, count: count * plan.nums.count * 6)
        let slots = (count + OpenF1Grid.rowsPerSlot - 1) / OpenF1Grid.rowsPerSlot
        state = [Array(repeating: .idle, count: slots), Array(repeating: .idle, count: slots)]
    }

    func stop() {
        stopped = true
        for t in tasks.values { t.cancel() }
        tasks = [:]
        onLoaded = nil
    }

    private func slot(at t: Double) -> Int {
        guard let first = times.first else { return 0 }
        return min(state[0].count - 1, max(0, Int((t - first) / OpenF1Grid.slotMs)))
    }

    /// Whether car positions have loaded for track time t
    func hasPositions(at t: Double) -> Bool {
        state[Kind.location.rawValue][slot(at: t)] == .done
    }

    /// The playhead moved (or time passed): load what's missing near it
    func focus(at t: Double) {
        playheadSlot = slot(at: t)
        pump()
    }

    private func pump() {
        guard !stopped else { return }
        let now = CACurrentMediaTime()
        while loading < Self.maxLoading, let (kind, k) = next(now) {
            start(kind, k)
        }
    }

    private func next(_ now: Double) -> (Kind, Int)? {
        let last = state[0].count - 1
        func wanted(_ kind: Kind, _ k: Int) -> Bool {
            guard k >= 0 && k <= last else { return false }
            switch state[kind.rawValue][k] {
            case .idle: return true
            case .failed(let tries, let retryAt): return tries < Self.maxTries && now >= retryAt
            case .loading, .done: return false
            }
        }
        // The playhead's window and the next ones, positions a window ahead of telemetry (the map
        // matters more); then the window before (a couple of minutes of trace, for drawing the
        // track from a lap)
        let k = playheadSlot
        for i in 0...(Self.aheadSlots + 1) {
            if i <= Self.aheadSlots, wanted(.location, k + i) { return (.location, k + i) }
            if i > 0, wanted(.car, k + i - 1) { return (.car, k + i - 1) }
        }
        if wanted(.location, playheadSlot - 1) { return (.location, playheadSlot - 1) }
        return nil
    }

    private func start(_ kind: Kind, _ k: Int) {
        state[kind.rawValue][k] = .loading
        loading += 1
        let lo = k * OpenF1Grid.rowsPerSlot
        let hi = min(times.count, lo + OpenF1Grid.rowsPerSlot)
        let from = times[lo] - Self.marginMs, to = times[hi - 1] + Self.marginMs
        let key = key, slots = slotOf, cars = nums.count, gridStart = times[lo], rows = hi - lo, settled = settled
        let id = kind.rawValue * 100_000 + k
        tasks[id] = Task { [weak self] in
            do {
                let table = kind == .location ? "location" : "car_data"
                let data = try await OpenF1.get(table, session: key, [OpenF1.from(from), OpenF1.to(to)], keep: settled)
                let filled = await Task.detached(priority: .utility) { () -> Filled in
                    kind == .location
                        ? .location(OpenF1Grid.locations(data, slots: slots, cars: cars, gridStart: gridStart, rows: rows))
                        : .car(OpenF1Grid.carData(data, slots: slots, cars: cars, gridStart: gridStart, rows: rows))
                }.value
                self?.landed(kind, k, lo: lo, hi: hi, filled)
            } catch {
                self?.failed(kind, k, error)
            }
            self?.tasks[id] = nil
        }
    }

    private func landed(_ kind: Kind, _ k: Int, lo: Int, hi: Int, _ filled: Filled) {
        guard !stopped else { return }
        let cars = nums.count
        switch filled {
        case .location(let rows):
            pos.replaceSubrange((lo * cars * 4)..<(lo * cars * 4 + rows.count), with: rows)
        case .car(let rows):
            car.replaceSubrange((lo * cars * 6)..<(lo * cars * 6 + rows.count), with: rows)
        }
        state[kind.rawValue][k] = .done
        loading -= 1
        onLoaded?(times[lo]...times[hi - 1])
        pump()
    }

    private func failed(_ kind: Kind, _ k: Int, _ error: Error) {
        guard !stopped, !(error is CancellationError) else { return }
        let tries: Int
        if case .failed(let n, _) = state[kind.rawValue][k] { tries = n + 1 } else { tries = 1 }
        state[kind.rawValue][k] = .failed(tries: tries, retryAt: CACurrentMediaTime() + 5 * Double(tries))
        loading -= 1
        pump()
    }

    // MARK: Frames for the replay

    func positions(from: Int, to: Int) -> [PositionFrame] {
        guard from < to else { return [] }
        let cars = nums.count
        var out: [PositionFrame] = []
        out.reserveCapacity(to - from)
        for i in from..<to {
            var entries: [(num: String, x: Float, y: Float, z: Float, onTrack: Bool)] = []
            for s in 0..<cars {
                let p = (i * cars + s) * 4
                guard pos[p] != 0 else { continue }
                entries.append((nums[s], Float(pos[p + 1]), Float(pos[p + 2]), Float(pos[p + 3]), true))
            }
            // Empty rows (not loaded, or no car reporting) are left out
            if !entries.isEmpty { out.append(PositionFrame(t: times[i], entries: entries)) }
        }
        return out
    }

    func carData(from: Int, to: Int) -> [CarDataFrame] {
        guard from < to else { return [] }
        let cars = nums.count
        var out: [CarDataFrame] = []
        out.reserveCapacity(to - from)
        for i in from..<to {
            var list: [(num: String, rpm: Float, speed: Float, gear: Int8, throttle: Float, brake: Float)] = []
            for s in 0..<cars {
                let p = (i * cars + s) * 6
                guard car[p] != 0 else { continue }
                let c = Decode.carSample(rpm: Int32(car[p + 1]), speed: Int32(car[p + 2]), gear: Int32(car[p + 3]), throttle: Int32(car[p + 4]), brake: Int32(car[p + 5]))
                list.append((nums[s], c.rpm, c.speed, c.gear, c.throttle, c.brake))
            }
            if !list.isEmpty { out.append(CarDataFrame(t: times[i], cars: list)) }
        }
        return out
    }
}
