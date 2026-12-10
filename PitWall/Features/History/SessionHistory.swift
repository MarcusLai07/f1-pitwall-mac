import Foundation
import Observation
import QuartzCore

/// A set of tyres as TimingAppData lists it
struct Stint: Equatable, Sendable {
    var compound: String
    var isNew: Bool
    var totalLaps: Int // the set's age now
    var startLaps: Int // its age when fitted
    var lapTime: String? // the best lap on it, when the feed gives one
}

/// A car in running order, for the lap table's columns and the race trace's lines
struct DriverHead: Equatable, Identifiable, Sendable {
    var num: String
    var tla: String
    var colorHex: String
    var position: Int
    var id: String { num }
}

/// What the session has been so far: every car's laps and pit stops, its tyre sets, and race
/// control with the investigations and track-limits strikes parsed from it. The store owns one
/// and calls `stateChanged` after every state change; views read the properties, which change
/// at most once a second.
///
/// Live, laps and stops count from when Pit Wall starts watching. A replay has them all: its
/// recording is walked once while it loads (`prepare`), and after a seek the history is what of
/// that lies before the playhead.
@MainActor
@Observable
final class SessionHistory {
    // MARK: What the views read

    private(set) var laps: [String: [LapPoint]] = [:]
    private(set) var stops: [String: [PitStop]] = [:]
    private(set) var stints: [String: [Stint]] = [:]
    /// Newest first
    private(set) var messages: [RaceMessage] = []
    /// Newest update first
    private(set) var incidents: [Incident] = []
    private(set) var trackLimits: [TrackLimitsTally] = []
    /// Running order
    private(set) var order: [DriverHead] = []
    private(set) var kind: SessionKind = .practice
    /// The track's offset from UTC, seconds
    private(set) var gmtOffset: Double = 0
    /// No official pit-lane times in this session (OpenF1 replays): stops show the time between
    /// pit entry and exit instead
    private(set) var laneFromFlags = false

    /// The drawer's open tab, unread counts and pop-ups
    let drawer = DrawerState()

    /// Cases still with the stewards
    var openCases: Int { incidents.filter { $0.status.isOpen }.count }

    // MARK: Working state

    private struct Shown: Equatable {
        var laps: [String: [LapPoint]] = [:]
        var stops: [String: [PitStop]] = [:]
        var stints: [String: [Stint]] = [:]
        var messages: [RaceMessage] = []
        var incidents: [Incident] = []
        var trackLimits: [TrackLimitsTally] = []
        var order: [DriverHead] = []
        var kind: SessionKind = .practice
        var gmtOffset: Double = 0
        var laneFromFlags = false
    }

    @ObservationIgnored private var next = Shown()
    @ObservationIgnored private var dirty = false
    @ObservationIgnored private var identity = ""
    @ObservationIgnored private var recorder = HistoryRecorder()
    @ObservationIgnored private var timeline: HistoryTimeline?
    @ObservationIgnored private var prepared: HistoryTimeline?
    @ObservationIgnored private var nextMoment = Double.infinity
    /// Replays without car data in the recording: stops to estimate from the live buffers
    @ObservationIgnored private var unestimated: [(num: String, stop: PitStop)] = []
    @ObservationIgnored private var appData: JSON?
    @ObservationIgnored private var messagesKey = ""
    @ObservationIgnored private var lastPublish = -Double.infinity
    @ObservationIgnored private var publishQueued = false

    // MARK: Replays

    /// Walks a replay's recording for its whole lap and pit history, off the main actor. Call it
    /// before playback starts: the recording's frames share one cursor with playback.
    func prepare(_ rec: Recording) async {
        prepared = await Task.detached(priority: .userInitiated) { HistoryTimeline(walking: rec) }.value
    }

    // MARK: Following the state

    /// After every state change; `jump` is a seek or a source switch
    func stateChanged(_ store: PitwallStore, jump: Bool) {
        let state = store.state
        let now = store.trackNow()
        var immediate = jump

        let id = Self.identity(store, state)
        if id != identity {
            identity = id
            startOver(store)
            immediate = true
        }
        if jump { drawer.forget() }

        // Laps and pit stops
        if timeline != nil {
            if jump || now >= nextMoment { reveal(at: now) }
            estimateLate(store, now: now)
        } else {
            // Live (or a replay whose recording wasn't walked): from here on
            if jump { recorder = HistoryRecorder() }
            let buffers = store.buffers
            let changed = recorder.feed(state, at: now) { num, from, to in
                Self.stationary(buffers.carHistory(num, from: from, to: to), from: from, to: to)
            }
            if changed.laps || jump { set(\.laps, recorder.laps) }
            if changed.stops || jump { set(\.stops, recorder.stops) }
        }

        // Tyre sets, running order, what kind of session
        if jump || state["TimingAppData"] != appData {
            appData = state["TimingAppData"]
            set(\.stints, Self.stints(appData))
        }
        set(\.order, store.timing.rows.map { DriverHead(num: $0.num, tla: $0.tla, colorHex: $0.colorHex, position: $0.position) })
        set(\.kind, store.timing.kind)
        set(\.gmtOffset, Format.gmtOffset(state["SessionInfo"]?["GmtOffset"]?.string ?? store.session?.gmtOffset))
        set(\.laneFromFlags, store.source == .replay && store.replay?.origin == "OpenF1")

        // Race control: parsed again only when a message comes in
        let list = state["RaceControlMessages"]?["Messages"]?.list ?? []
        let key = "\(list.count)|\(list.last?["Utc"]?.string ?? "")|\(list.last?["Message"]?.string ?? "")"
        if key != messagesKey || jump {
            messagesKey = key
            let parsed = RaceMessage.parse(list)
            let newestFirst = Array(parsed.reversed())
            set(\.messages, newestFirst)
            set(\.incidents, Stewards.investigations(parsed))
            set(\.trackLimits, Stewards.trackLimits(parsed))
            drawer.take(newestFirst, now: now)
        }

        if dirty { publish(immediately: immediate) }
    }

    private static func identity(_ store: PitwallStore, _ state: LiveState) -> String {
        switch store.source {
        case .replay: "replay|\(store.replay?.name ?? "")|\(store.replay?.start ?? 0)"
        // Live never jumps: `resync` moves only when the source is stopped and started again
        case .live: "live|\(state["SessionInfo"]?["Key"]?.string ?? "")|\(store.resync)"
        case .none: "none"
        }
    }

    /// A new source or session: drop the last one's history
    private func startOver(_ store: PitwallStore) {
        recorder = HistoryRecorder()
        timeline = nil
        if store.source == .replay, let p = prepared, p.matches(store.replay) {
            timeline = p
            prepared = nil
        }
        nextMoment = .infinity
        unestimated = []
        appData = nil
        messagesKey = ""
        drawer.forget()
        let kept = next
        next = Shown()
        if next != kept { dirty = true }
    }

    private func set<T: Equatable>(_ key: WritableKeyPath<Shown, T>, _ value: T) {
        if next[keyPath: key] != value {
            next[keyPath: key] = value
            dirty = true
        }
    }

    // MARK: Replay timeline

    private func reveal(at now: Double) {
        guard let timeline else { return }
        let shown = timeline.visible(at: now)
        set(\.laps, shown.laps)
        set(\.stops, shown.stops)
        nextMoment = timeline.nextMoment(after: now)
        // Without car data in the recording, stops just out of the pit lane can still be timed
        // from what's streamed in for the last minute
        unestimated = timeline.hasCarData ? [] : timeline.unestimated(at: now).filter { now - ($0.stop.outAt ?? 0) < 60_000 }
    }

    private func estimateLate(_ store: PitwallStore, now: Double) {
        guard !unestimated.isEmpty, timeline != nil else { return }
        var found = false
        unestimated.removeAll { item in
            guard let out = item.stop.outAt, now - out < 60_000 else { return true }
            // OpenF1's pit time (our in flag) comes late, near the end of the lane visit: the car was
            // stopped up to a lane length before it. Look that far back; the longest stop wins.
            let lead = laneFromFlags ? out - item.stop.inAt : 0
            let from = item.stop.inAt - lead - 3000, to = out + 1000
            guard let s = Self.stationary(store.buffers.carHistory(item.num, from: from, to: to), from: from, to: to) else { return false }
            timeline!.setStationary(s, num: item.num, inAt: item.stop.inAt)
            found = true
            return true
        }
        if found { reveal(at: now) }
    }

    /// Stationary time from buffered car samples, if they cover the whole stop
    private static func stationary(_ samples: ArraySlice<CarSample>, from: Double, to: Double) -> Double? {
        guard let first = samples.first, let last = samples.last, first.t <= from + 3000, last.t >= to - 1000 else { return nil }
        return stationarySeconds(samples.map { (t: $0.t, speed: $0.speed) })
    }

    // MARK: Parsing

    private static func stints(_ app: JSON?) -> [String: [Stint]] {
        var out: [String: [Stint]] = [:]
        for (num, line) in app?["Lines"]?.object ?? [:] {
            let list = line["Stints"]?.list ?? []
            guard !list.isEmpty else { continue }
            out[num] = list.map { s in
                let best = s["LapTime"]?.string
                return Stint(compound: s["Compound"]?.string ?? "UNKNOWN", isNew: s["New"]?.string == "true",
                             totalLaps: s["TotalLaps"]?.int ?? 0, startLaps: s["StartLaps"]?.int ?? 0,
                             lapTime: best?.isEmpty == false ? best : nil)
            }
        }
        return out
    }

    // MARK: Publishing, at most once a second

    private func publish(immediately: Bool) {
        let t = CACurrentMediaTime()
        if immediately || t - lastPublish >= 1 {
            flush()
            return
        }
        guard !publishQueued else { return }
        publishQueued = true
        let wait = 1 - (t - lastPublish)
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            guard let self else { return }
            self.publishQueued = false
            if self.dirty { self.flush() }
        }
    }

    private func flush() {
        lastPublish = CACurrentMediaTime()
        dirty = false
        if laps != next.laps { laps = next.laps }
        if stops != next.stops { stops = next.stops }
        if stints != next.stints { stints = next.stints }
        if messages != next.messages { messages = next.messages }
        if incidents != next.incidents { incidents = next.incidents }
        if trackLimits != next.trackLimits { trackLimits = next.trackLimits }
        if order != next.order { order = next.order }
        if kind != next.kind { kind = next.kind }
        if gmtOffset != next.gmtOffset { gmtOffset = next.gmtOffset }
        if laneFromFlags != next.laneFromFlags { laneFromFlags = next.laneFromFlags }
    }
}

// MARK: - The drawer's tabs and pop-ups

/// The drawer's tabs, in order. To add one, add a case here, its title, and its content in
/// `DrawerPanel.content(for:)`.
enum DrawerTab: String, CaseIterable, Identifiable, Sendable {
    case raceControl, investigations, trackLimits, lapTimes, raceTrace, raceBrief

    var id: Self { self }

    var title: String {
        switch self {
        case .raceControl: "Race control"
        case .investigations: "Investigations"
        case .trackLimits: "Track limits"
        case .lapTimes: "Lap times"
        case .raceTrace: "Race trace"
        case .raceBrief: "Race brief"
        }
    }
}

/// A race control message popping up over the board
struct RaceToast: Identifiable, Equatable {
    var id: Int
    var message: RaceMessage
    var tab: DrawerTab
}

/// Which drawer tab is open, what's unread in the others, and the pop-ups for new messages.
/// A port of src/drawer/notifyStore.ts.
@MainActor
@Observable
final class DrawerState {
    static let maxToasts = 3
    static let toastSeconds = 9.0
    /// Only messages this recent (track time) pop up; older ones are history, e.g. on connect
    static let freshMs = 120_000.0

    private(set) var tab: DrawerTab = .raceControl
    private(set) var unread: [DrawerTab: Int] = [:]
    private(set) var toasts: [RaceToast] = [] // newest first
    /// Race control: blue flags are hidden unless asked for
    var showBlueFlags = false

    @ObservationIgnored private var seen: Set<String>?
    @ObservationIgnored private var nextToast = 0

    func open(_ tab: DrawerTab) {
        if self.tab != tab { self.tab = tab }
        if unread[tab, default: 0] != 0 { unread[tab] = 0 }
        if toasts.contains(where: { $0.tab == tab }) { toasts.removeAll { $0.tab == tab } }
    }

    func dismiss(_ id: Int) {
        toasts.removeAll { $0.id == id }
    }

    /// A seek or a new session: what's listed next is history, not news
    func forget() { seen = nil }

    /// The current list, newest first
    func take(_ messages: [RaceMessage], now: Double) {
        let keys = Set(messages.map(\.key))
        let prev = seen
        seen = keys
        guard let prev, keys.count >= prev.count else { return }
        let fresh = messages.filter { !prev.contains($0.key) }
        guard !fresh.isEmpty, fresh.count <= 15 else { return }

        var counts = unread
        var added: [RaceToast] = []
        for m in fresh.reversed() { // oldest first
            let tab = m.tab
            guard tab != self.tab else { continue }
            counts[tab, default: 0] += 1
            if m.isNotable, let at = m.at, now - at < Self.freshMs {
                nextToast += 1
                added.append(RaceToast(id: nextToast, message: m, tab: tab))
            }
        }
        if counts != unread { unread = counts }
        guard !added.isEmpty else { return }
        toasts = Array((added.reversed() + toasts).prefix(Self.maxToasts))
        for t in added {
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(Self.toastSeconds))
                self?.dismiss(t.id)
            }
        }
    }
}
