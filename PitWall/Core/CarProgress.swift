import Foundation

// Where each car probably is on its lap when F1 sends no positions: live timing without an F1 TV
// sign-in. F1's free feed still says when each car passes the end of each of the lap's 25 or so
// mini-sectors (TimingData's segments). Between two, a car moves on at the pace it took that
// mini-sector last time through (or the field's recent pace there), easing up to the next
// boundary rather than past it, and catches up smoothly when the next one comes in.
//
// Checked against real positions on a recorded F1 feed (FastF1's test recording of Bahrain 2021,
// third practice): half the time within 37 m of where the car really was, nine times in ten
// within 100 m. Placing each car at the last mini-sector it passed, as other free live maps do,
// is out by 70 m and 160 m.

/// Where the mini-sectors end, as lap fractions in lap order: each timing sector split evenly
/// between the circuit's measured sector boundaries
struct MiniSectorLayout: Equatable {
    var ends: [Double]
    var lapMeters: Double

    /// `counts`: mini-sectors in each timing sector; `sectors`: where sectors 1 and 2 end
    init?(counts: [Int], sectors: [Double]?, lapMeters: Double) {
        let total = counts.reduce(0, +)
        guard total > 1, counts.allSatisfy({ $0 > 0 }), lapMeters > 0 else { return nil }
        var edges: [Double]
        if let s = sectors, s.count >= 2, counts.count == 3, 0 < s[0], s[0] < s[1], s[1] < 1 {
            edges = [0, s[0], s[1], 1]
        } else {
            // No measured sectors: spread the mini-sectors evenly round the whole lap
            edges = [0]
            var done = 0
            for c in counts {
                done += c
                edges.append(Double(done) / Double(total))
            }
        }
        var ends: [Double] = []
        for (k, c) in counts.enumerated() {
            for j in 1...c { ends.append(edges[k] + (edges[k + 1] - edges[k]) * Double(j) / Double(c)) }
        }
        self.ends = ends
        self.lapMeters = lapMeters
    }

    func start(_ s: Int) -> Double { s > 0 ? ends[s - 1] : 0 }

    func length(_ s: Int) -> Double { ends[s] - start(s) }
}

@MainActor
final class CarProgress {
    /// How long a car takes to catch up once it's passed a mini-sector it hadn't got to yet
    static let catchUpMs: Double = 600
    /// For a mini-sector no car has been timed through yet, m/s
    static let fallbackSpeed: Double = 50
    /// In the pit lane longer than this, a car is in its garage and off the map
    static let garageAfterMs: Double = 30_000
    /// No mini-sector for this long: the car isn't lapping (stopped, or the feed lost it)
    static let staleAfterMs: Double = 120_000

    private struct Pass {
        var t: Double
        var seg: Int
        /// How long the next mini-sector should take, settled as the car passed this one so the
        /// estimate never steps back when someone else's time changes the field's
        var next: Double?
    }

    private struct Car {
        var last: Pass?
        var prev: Pass?
        /// How long the car took through each mini-sector, the last time through, ms
        var took: [Int: Double] = [:]
        /// In the pit lane since (track time)
        var pitSince: Double?
        var retired = false
    }

    private var cars: [String: Car] = [:]
    /// Each mini-sector's last 30 times through, any car, and their median
    private var recent: [Int: [Double]] = [:]
    private var usual: [Int: Double] = [:]
    /// Each car's mini-sector statuses at the last look
    private var seen: [String: [Int]] = [:]
    /// Mini-sectors in each timing sector, from the feed
    private(set) var counts: [Int] = []
    private var session: String?

    /// After every state change (PitwallStore.onStateChange)
    func update(_ store: PitwallStore, jump: Bool) {
        let state = store.state
        let key = state["SessionInfo"]?["Path"]?.string
        if key != session {
            session = key
            forget(all: true)
        } else if jump {
            forget(all: false)
        }
        guard let lines = state["TimingData"]?["Lines"]?.object else { return }
        let now = store.trackNow()
        // Every car has the same mini-sectors, but a car's list only runs as far as the feed has
        // filled it in: go by the longest
        var most = counts.count == 3 ? counts : [0, 0, 0]
        for line in lines.values {
            for (k, sector) in (line["Sectors"]?.list ?? []).prefix(3).enumerated() {
                most[k] = max(most[k], sector["Segments"]?.list.count ?? 0)
            }
        }
        if most != counts, most.allSatisfy({ $0 > 0 }) {
            // More mini-sectors than thought: what was learned no longer lines up
            counts = most
            forget(all: false)
            recent.removeAll()
            usual.removeAll()
        }
        guard !counts.isEmpty else { return }
        for (num, line) in lines {
            let sectors = line["Sectors"]?.list ?? []
            var statuses: [Int] = []
            for k in 0..<3 {
                let segs = k < sectors.count ? sectors[k]["Segments"]?.list ?? [] : []
                statuses += (0..<counts[k]).map { $0 < segs.count ? segs[$0]["Status"]?.int ?? 0 : 0 }
            }
            var car = cars[num] ?? Car()
            let first = seen[num] == nil
            car.retired = line["Retired"]?.bool == true
            if line["InPit"]?.bool == true {
                // Already there at the first look (joining live, or after a seek): count it as parked
                if car.pitSince == nil { car.pitSince = first ? now - Self.garageAfterMs : now }
            } else {
                car.pitSince = nil
            }
            if let s = Self.furthest(old: seen[num], new: statuses, from: car.last?.seg) { pass(&car, s, at: now) }
            seen[num] = statuses
            cars[num] = car
        }
    }

    /// Where `num` is at track time `t`: a lap fraction, and whether it's in the pit lane (then
    /// shown by the line, where the garages are). Nil when it can't be placed or is off the map.
    func place(_ num: String, at t: Double, _ layout: MiniSectorLayout) -> (fraction: Double, inPit: Bool)? {
        guard let car = cars[num], !car.retired, let last = car.last, last.seg < layout.ends.count else { return nil }
        if let since = car.pitSince {
            return t - since < Self.garageAfterMs ? (0, true) : nil
        }
        guard t - last.t < Self.staleAfterMs else { return nil }
        var f = along(car, from: last, at: t, layout)
        if let prev = car.prev, t >= last.t, t - last.t < Self.catchUpMs {
            // Where the estimate had got to when the car passed: if it was behind, close the gap
            // over a moment instead of jumping
            var behind = along(car, from: prev, at: last.t, layout) - layout.ends[last.seg]
            behind -= (behind + 0.5).rounded(.down)
            if behind < 0 { f += behind * (1 - (t - last.t) / Self.catchUpMs) }
        }
        return (f - f.rounded(.down), false)
    }

    // MARK: -

    private func forget(all: Bool) {
        cars.removeAll()
        seen.removeAll()
        if all {
            counts = []
            recent.removeAll()
            usual.removeAll()
        }
    }

    /// The mini-sector a car has just passed, from how its statuses changed: the one furthest on
    /// from the last it passed (a car leaving the pits can pass a few at once)
    static func furthest(old: [Int]?, new: [Int], from: Int?) -> Int? {
        let n = new.count
        var changed: [Int] = []
        var cleared = false
        for i in 0..<n {
            let o = old.map { i < $0.count ? $0[i] : 0 } ?? 0
            // Only a mini-sector going from empty to filled is a pass: F1 also recolours ones
            // already passed (a time that's no longer a best)
            if new[i] != 0 && o == 0 { changed.append(i) }
            if o != 0 && new[i] == 0 { cleared = true }
        }
        // A new lap clears the last one's mini-sectors as it passes the first, which keeps a
        // colour from the lap before and so doesn't show as a pass
        if cleared && new[0] != 0 && !changed.contains(0) { changed.append(0) }
        guard let from else { return changed.max() }
        return changed.max { ($0 - from + n) % n < ($1 - from + n) % n }
    }

    private func pass(_ car: inout Car, _ s: Int, at t: Double) {
        let n = counts.reduce(0, +)
        if let last = car.last {
            if last.seg == s { return }
            if (last.seg + 1) % n == s && t > last.t {
                let took = t - last.t
                car.took[s] = took
                var list = recent[s, default: []]
                list.append(took)
                if list.count > 30 { list.removeFirst(list.count - 30) }
                recent[s] = list
                if list.count >= 3 { usual[s] = list.sorted()[list.count / 2] }
            }
            car.prev = last
        }
        car.last = Pass(t: t, seg: s, next: expected(car, (s + 1) % n))
    }

    /// Lap fraction at `t`, moving on from the pass `from` towards the next boundary
    private func along(_ car: Car, from: Pass, at t: Double, _ layout: MiniSectorLayout) -> Double {
        let next = (from.seg + 1) % layout.ends.count
        let takes = from.next ?? max(1, layout.length(next) * layout.lapMeters / Self.fallbackSpeed * 1000)
        return layout.ends[from.seg] + layout.length(next) * Self.ease(max(0, t - from.t) / takes)
    }

    /// How long the car should take through mini-sector `s`: its own last time, unless that was
    /// unusual (a slow lap, the pit lane), else the field's. Nil when nobody's been timed through
    /// it yet (then it goes by the distance).
    private func expected(_ car: Car, _ s: Int) -> Double? {
        let field = usual[s]
        if let own = car.took[s], field.map({ own > 0.6 * $0 && own < 1.6 * $0 }) ?? true { return own }
        return field
    }

    /// Progress through a mini-sector at a fraction `x` of the time it should take: steady, then
    /// easing towards (never quite reaching) the far end while the car's late
    static func ease(_ x: Double) -> Double {
        x <= 0.8 ? x : 0.8 + 0.18 * (1 - exp(-(x - 0.8) / 0.18))
    }
}
