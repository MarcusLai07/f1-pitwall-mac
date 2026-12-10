import Foundation
import Observation

/// The board's state: where the data comes from, the merged topics, the clock and the picked
/// drivers. Sources (Data/LiveSource.swift, Data/ReplaySource.swift) write into it; the views
/// and the map read it. A port of src/data/store.ts.
@MainActor
@Observable
final class PitwallStore {
    static let maxSelected = 5

    // Where the data comes from
    var source: SourceKind = .none
    var status: SourceStatus = .idle
    var error: String?
    var session: SessionRef?
    var replay: ReplayInfo?
    var feed: FeedInfo?

    /// Topics except Position and CarData (those go to `buffers`)
    var state: LiveState = [:] {
        didSet { refreshDrivers(from: oldValue) }
    }
    var clock: LiveClock?
    /// Bumped on a replay seek or source switch: a jump, not playback (no banners)
    var resync = 0

    /// Racing numbers, most recent first
    var selected: [String] = []

    /// How far behind real time live data is shown, to match a video stream. Seconds.
    var liveDelay: Double = UserDefaults.standard.double(forKey: "liveDelay") {
        didSet { UserDefaults.standard.set(liveDelay, forKey: "liveDelay") }
    }

    let account = F1Account()

    @ObservationIgnored let buffers = TelemetryBuffers()
    /// "Now" in the source's wall-clock domain: real time when live, the playhead in replay
    @ObservationIgnored var wallNow: () -> Double = { F1Time.nowMs() }
    @ObservationIgnored private var driver: FeedSource?

    // MARK: Clock

    /// Whether the board's time is moving: a replay playing, or live. Anything that animates with
    /// time (map, telemetry) should only tick while this is true.
    var isClockRunning: Bool {
        switch source {
        case .replay: return replay?.playing == true && replay?.loadProgress == nil
        // Between sessions (or after the flag) nothing moves, even though the clock does
        case .live: return status == .connected && clock?.paused != true
        case .none: return false
        }
    }

    /// Current track time (epoch ms): what the board shows
    func trackNow() -> Double {
        guard let clock else { return wallNow() }
        return clock.paused ? clock.trackTime : clock.trackTime + (wallNow() - clock.systemTime)
    }

    // MARK: Topics

    /// Merge changed topics in (live). Unchanged ones aren't touched, so views reading them stay put.
    func commit(_ topics: LiveState, clock: LiveClock?) {
        var next = state
        var changed = false
        for (topic, value) in topics where topic != "Position" && topic != "CarData" {
            if next[topic] != value {
                next[topic] = value
                changed = true
            }
        }
        if changed { state = next }
        if self.clock != clock { self.clock = clock }
    }

    /// Replace the whole state (replay frames). `jump` marks a seek rather than playback.
    func replace(_ topics: LiveState, clock: LiveClock?, jump: Bool = false) {
        if state != topics { state = topics }
        if self.clock != clock { self.clock = clock }
        if jump { resync += 1 }
    }

    // MARK: Drivers

    /// DriverList, in list order. Kept up to date as `state` changes (the map reads it every frame).
    private(set) var drivers: [Driver] = []

    private func refreshDrivers(from old: LiveState) {
        guard old["DriverList"] != state["DriverList"] else { return }
        drivers = Self.parseDrivers(state["DriverList"])
    }

    static func parseDrivers(_ json: JSON?) -> [Driver] {
        guard let list = json?.object else { return [] }
        return list.compactMap { num, d -> Driver? in
            guard let tla = d["Tla"]?.string else { return nil }
            return Driver(
                num: d["RacingNumber"]?.string ?? num,
                tla: tla,
                name: d["FullName"]?.string ?? d["BroadcastName"]?.string ?? tla,
                team: d["TeamName"]?.string ?? "",
                colorHex: d["TeamColour"]?.string ?? "888888",
                line: d["Line"]?.int ?? 99
            )
        }
        .sorted { $0.line < $1.line }
    }

    func driver(_ num: String) -> Driver? { drivers.first { $0.num == num } }

    func toggleSelected(_ num: String) {
        if let i = selected.firstIndex(of: num) {
            selected.remove(at: i)
        } else {
            selected = Array(([num] + selected).prefix(Self.maxSelected))
        }
    }

    // MARK: Sources

    func startLive() {
        stopSource()
        source = .live
        session = nil
        driver = LiveSource(store: self)
    }

    func startReplay(_ session: SessionRef) {
        stopSource()
        source = .replay
        self.session = session
        driver = ReplaySource(store: self, session: session)
    }

    func stopSource() {
        driver?.stop()
        driver = nil
        source = .none
        status = .idle
        error = nil
        replay = nil
        feed = nil
        clock = nil
        state = [:]
        buffers.reset()
        wallNow = { F1Time.nowMs() }
        resync += 1
    }

    func togglePlaying() {
        guard let replay else { return }
        driver?.setPlaying(!replay.playing)
    }

    func seek(to at: Double) { driver?.seek(to: at) }

    func skip(by seconds: Double) {
        guard let replay else { return }
        driver?.seek(to: min(max(replay.at + seconds * 1000, replay.start), replay.end))
    }

    func setSpeed(_ speed: Double) { driver?.setSpeed(speed) }
}
