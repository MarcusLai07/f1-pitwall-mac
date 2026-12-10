import Foundation

// Lap and pit-stop history, caught from TimingData as it changes: each time a car's lap count goes
// up, that lap's time, gap, position and tyre; each time it goes into the pit lane and out, a stop,
// with the official pit-lane time from PitLaneTimeCollection (each entry only lingers a few
// seconds) and the time stood still, estimated from car data. The feed has no lap-by-lap history,
// so live this starts from when Pit Wall starts watching; a replay walks its whole recording once
// (`HistoryTimeline`). A port of src/data/laps.ts and src/data/pits.ts.

/// One lap of one car, as the timing showed it when the lap count went up
struct LapPoint: Equatable, Sendable {
    enum Pit: String, Sendable { case pitIn = "in", pitOut = "out" }

    var lap: Int
    var time: Double? // seconds; nil for garage laps, or when the feed gave no time
    var gap: Double? // seconds behind the leader; nil when lapped or unknown
    var position: Int
    var compound: String?
    var tyreAge: Int?
    var pit: Pit?
    /// Track time the lap was counted (epoch ms)
    var at: Double
}

struct PitStop: Equatable, Sendable {
    var lap: Int // the in-lap
    var inAt: Double // track time, ms
    var outAt: Double?
    var laneSec: Double? // official pit-lane time
    var laneAt: Double? // when that came in
    var stationarySec: Double? // estimated from car data (±0.3 s)

    /// Out for more than a minute: the car went to the garage rather than stopping for tyres
    var isGarage: Bool { outAt.map { $0 - inAt > 60_000 } ?? false }
}

/// Speed samples → the longest stretch at zero, in seconds (to 0.1 s), or nil with too little data.
/// Two changes from the extension's version, checked against F1's official stop times: a short slow
/// blip (wheel guns spin the wheel-speed sensor) doesn't end a stop, and a stop runs from its first
/// zero sample to its last rather than to the first moving one.
func stationarySeconds(_ samples: [(t: Double, speed: Float)]) -> Double? {
    guard samples.count >= 4 else { return nil }
    var best = 0.0
    var start: Double?, lastZero = 0.0, movingSince: Double?
    for s in samples {
        if s.speed <= 1 {
            if start == nil { start = s.t }
            lastZero = s.t
            movingSince = nil
        } else if let st = start {
            if movingSince == nil { movingSince = s.t }
            // Away: faster than a blip, or moving for half a second
            if s.speed > 15 || s.t - movingSince! >= 500 {
                best = max(best, lastZero - st)
                start = nil
                movingSince = nil
            }
        }
    }
    // Moving off as the samples end
    if let st = start, movingSince != nil { best = max(best, lastZero - st) }
    return best > 500 ? (best / 100).rounded() / 10 : nil
}

/// Builds lap and pit history from successive states
struct HistoryRecorder: Sendable {
    private(set) var laps: [String: [LapPoint]] = [:]
    private(set) var stops: [String: [PitStop]] = [:]
    private var lastLap: [String: Int] = [:]
    private var lastLapText: [String: String] = [:]
    private var wasInPit: [String: Bool] = [:]
    /// A counted lap whose time hadn't changed yet (the feed sent the count first): the next new
    /// time is its own
    private var waitingTime: [String: Int] = [:]

    /// Longest real lap: twice the session's fastest so far (five minutes before there is one).
    /// F1 times a "lap" from one line crossing to the next, so a car that sat in the garage
    /// between runs gets one like 21:43.737.
    static func maxLapSeconds(_ lines: [String: JSON]) -> Double {
        let fastest = lines.values.compactMap { F1Time.lapSeconds($0["BestLapTime"]?["Value"]?.string) }.min()
        return fastest.map { $0 * 2 } ?? 300
    }

    static func gap(_ text: String?, position: Int) -> Double? {
        if position == 1 { return 0 }
        guard let text, !text.isEmpty, !text.contains("L") else { return nil } // "1L", "LAP 23"
        return Double(text.replacingOccurrences(of: "+", with: ""))
    }

    /// Feeds one state at track time `at`. `stationary(num, from, to)` estimates the time stood
    /// still from car data. Returns whether laps or stops changed.
    @discardableResult
    mutating func feed(_ state: LiveState, at: Double, stationary: (String, Double, Double) -> Double?) -> (laps: Bool, stops: Bool) {
        guard let lines = state["TimingData"]?["Lines"]?.object else { return (false, false) }
        var lapsChanged = false
        var stopsChanged = false
        var maxLap: Double?

        for (num, line) in lines {
            // Laps
            let n = line["NumberOfLaps"]?.int ?? 0
            let text = line["LastLapTime"]?["Value"]?.string ?? ""
            if let prev = lastLap[num] {
                if n > prev {
                    lastLap[num] = n
                    let limit = maxLap ?? Self.maxLapSeconds(lines)
                    maxLap = limit
                    // The same time as the lap before means the feed hasn't sent this one's yet
                    let fresh = !text.isEmpty && text != lastLapText[num]
                    lastLapText[num] = text
                    let time = fresh ? F1Time.lapSeconds(text).flatMap { $0 > limit ? nil : $0 } : nil
                    let position = line["Position"]?.int.flatMap { $0 > 0 ? $0 : nil } ?? line["Line"]?.int ?? 99
                    let stint = state["TimingAppData"]?["Lines"]?[num]?["Stints"]?.list.last
                    let point = LapPoint(
                        lap: n, time: time, gap: Self.gap(line["GapToLeader"]?.string, position: position), position: position,
                        compound: stint?["Compound"]?.string, tyreAge: stint?["TotalLaps"]?.int,
                        pit: line["InPit"]?.bool == true ? .pitIn : line["PitOut"]?.bool == true ? .pitOut : nil,
                        at: at
                    )
                    laps[num, default: []].append(point)
                    if fresh { waitingTime[num] = nil } else { waitingTime[num] = laps[num]!.count - 1 }
                    lapsChanged = true
                } else if let i = waitingTime[num], !text.isEmpty, text != lastLapText[num] {
                    lastLapText[num] = text
                    waitingTime[num] = nil
                    let limit = maxLap ?? Self.maxLapSeconds(lines)
                    maxLap = limit
                    if let t = F1Time.lapSeconds(text), t <= limit {
                        laps[num]![i].time = t
                        lapsChanged = true
                    }
                }
            } else {
                // First sight of this car: start from here without inventing earlier laps
                lastLap[num] = n
                lastLapText[num] = text
            }

            // Pit stops: in and out of the pit lane
            let inPit = line["InPit"]?.bool == true
            let wasIn = wasInPit[num]
            wasInPit[num] = inPit
            guard let wasIn else { continue } // first sight: don't invent a stop already under way
            if !wasIn && inPit {
                stops[num, default: []].append(PitStop(lap: n + 1, inAt: at))
                stopsChanged = true
            } else if wasIn && !inPit, let i = stops[num]?.indices.last, stops[num]![i].outAt == nil {
                stops[num]![i].outAt = at
                let inAt = stops[num]![i].inAt
                // Only a real stop: a garage visit isn't stood still for a tyre change
                if at - inAt <= 60_000 { stops[num]![i].stationarySec = stationary(num, inAt - 3000, at + 1000) }
                stopsChanged = true
            }
        }

        // The official pit-lane time, which comes in a few seconds after the car leaves
        for (num, p) in state["PitLaneTimeCollection"]?["PitTimes"]?.object ?? [:] {
            guard let lane = p["Duration"]?.double, let list = stops[num], !list.isEmpty else { continue }
            let lap = p["Lap"]?.int
            let i = list.firstIndex { $0.lap == lap } ?? list.count - 1
            if list[i].laneSec != lane {
                stops[num]![i].laneSec = lane
                stops[num]![i].laneAt = at
                stopsChanged = true
            }
        }
        return (lapsChanged, stopsChanged)
    }

    mutating func setStationary(_ seconds: Double, num: String, inAt: Double) {
        guard let i = stops[num]?.firstIndex(where: { $0.inAt == inAt }) else { return }
        stops[num]![i].stationarySec = seconds
    }
}

/// A replay's whole lap and pit history, worked out once by walking every frame of its recording
/// (off the main actor, before playback starts: the frames share one cursor with playback). After
/// a seek, the history is what of it lies before the playhead: exactly what playing up to there
/// from the start would have caught.
struct HistoryTimeline: Sendable {
    let name: String
    let start: Double
    /// Whether the recording has car data to estimate stationary times from (F1's archive does;
    /// OpenF1 streams it as playback goes)
    let hasCarData: Bool
    private(set) var laps: [String: [LapPoint]]
    private(set) var stops: [String: [PitStop]]
    /// Every moment something appears, sorted
    private let moments: [Double]

    init(walking rec: Recording) {
        name = rec.name
        let times = rec.times
        start = times.first ?? 0
        let carTimes = rec.carTimes
        hasCarData = !carTimes.isEmpty
        var recorder = HistoryRecorder()
        for i in times.indices {
            recorder.feed(rec.state(at: i), at: times[i]) { num, from, to in
                let lo = Self.lowerBound(carTimes, from), hi = Self.lowerBound(carTimes, to.nextUp)
                guard hi > lo else { return nil }
                let samples = rec.carData(from: lo, to: hi).compactMap { frame in
                    frame.cars.first { $0.num == num }.map { (t: frame.t, speed: $0.speed) }
                }
                return stationarySeconds(samples)
            }
        }
        laps = recorder.laps
        stops = recorder.stops
        var moments: [Double] = []
        for list in laps.values { moments += list.map(\.at) }
        for list in stops.values {
            for s in list { moments += [s.inAt, s.outAt, s.laneAt].compactMap { $0 } }
        }
        self.moments = moments.sorted()
    }

    func matches(_ replay: ReplayInfo?) -> Bool {
        replay?.name == name && replay?.start == start
    }

    /// The history as it stood at track time t
    func visible(at t: Double) -> (laps: [String: [LapPoint]], stops: [String: [PitStop]]) {
        var shownLaps: [String: [LapPoint]] = [:]
        for (num, list) in laps {
            var n = list.count
            while n > 0 && list[n - 1].at > t { n -= 1 }
            if n > 0 { shownLaps[num] = n == list.count ? list : Array(list[..<n]) }
        }
        var shownStops: [String: [PitStop]] = [:]
        for (num, list) in stops {
            let shown = list.compactMap { s -> PitStop? in
                guard s.inAt <= t else { return nil }
                var s = s
                if let out = s.outAt, out > t { s.outAt = nil; s.stationarySec = nil }
                if let lane = s.laneAt, lane > t { s.laneSec = nil; s.laneAt = nil }
                return s
            }
            if !shown.isEmpty { shownStops[num] = shown }
        }
        return (shownLaps, shownStops)
    }

    /// The next moment after t that something appears
    func nextMoment(after t: Double) -> Double {
        let i = Self.lowerBound(moments, t.nextUp)
        return i < moments.count ? moments[i] : .infinity
    }

    /// Stops already out of the pit lane at t with no stationary time yet
    func unestimated(at t: Double) -> [(num: String, stop: PitStop)] {
        stops.flatMap { num, list in
            list.filter { s in s.stationarySec == nil && !s.isGarage && (s.outAt.map { $0 <= t } ?? false) }.map { (num, $0) }
        }
    }

    mutating func setStationary(_ seconds: Double, num: String, inAt: Double) {
        guard let i = stops[num]?.firstIndex(where: { $0.inAt == inAt }) else { return }
        stops[num]![i].stationarySec = seconds
    }

    /// First index with list[i] >= t
    static func lowerBound(_ list: [Double], _ t: Double) -> Int {
        var lo = 0, hi = list.count
        while lo < hi {
            let mid = (lo + hi) >> 1
            if list[mid] < t { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }
}
