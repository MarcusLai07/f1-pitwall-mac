import Foundation
import QuartzCore

// Replay: downloads a session, then plays it through the same store and buffers as live mode.
// Signed in to F1 TV, it comes from F1's archive (Archive.load); otherwise from OpenF1, which needs
// no account (OpenF1Timing for the timing, OpenF1Stream for the cars as playback goes). A port of
// src/data/replay.ts (startReplay) and the loading half of App.tsx's openReplay.

/// What a replay plays: a session from F1's archive, or one rebuilt from OpenF1
@MainActor
protocol ReplayData: AnyObject {
    var name: String { get }
    /// Frame times (track time, epoch ms)
    var times: [Double] { get }
    var startAt: Double? { get }
    var positionTimes: [Double] { get }
    var carTimes: [Double] { get }
    /// Where it comes from, for the source chip
    var origin: String { get }
    func state(at i: Int) -> LiveState
    func positions(from: Int, to: Int) -> [PositionFrame]
    func carData(from: Int, to: Int) -> [CarDataFrame]
    /// The playhead, so data that streams in can load from there first
    func focus(at t: Double)
    /// A note for the source chip, e.g. that cars are still loading
    func note(at t: Double) -> String?
}

extension Recording: ReplayData {
    var origin: String { "F1 archive" }
    func focus(at t: Double) {}
    func note(at t: Double) -> String? { nil }
}

/// An OpenF1 session: timing built up front, cars streamed by OpenF1Stream
@MainActor
final class OpenF1Replay: ReplayData {
    private let rec: Recording
    let stream: OpenF1Stream

    init(rec: Recording, stream: OpenF1Stream) {
        self.rec = rec
        self.stream = stream
    }

    var name: String { rec.name }
    var times: [Double] { rec.times }
    var startAt: Double? { rec.startAt }
    var positionTimes: [Double] { stream.times }
    var carTimes: [Double] { stream.times }
    var origin: String { "OpenF1" }
    func state(at i: Int) -> LiveState { rec.state(at: i) }
    func positions(from: Int, to: Int) -> [PositionFrame] { stream.positions(from: from, to: to) }
    func carData(from: Int, to: Int) -> [CarDataFrame] { stream.carData(from: from, to: to) }
    func focus(at t: Double) { stream.focus(at: t) }
    func note(at t: Double) -> String? { stream.hasPositions(at: t) ? nil : "loading cars" }
}

@MainActor
final class ReplaySource: FeedSource {
    /// How far ahead of the board's clock samples are let through; the map interpolates inside it
    private static let lookaheadMs: Double = 1500
    /// Replay steps every 100 ms; the replay bar's position is published at most every 250 ms
    private static let stepInterval: TimeInterval = 0.1
    private static let publishEvery: Double = 250

    private weak var store: PitwallStore?
    private let session: SessionRef
    private var loadTask: Task<Void, Never>?
    private var timer: Timer?
    private var rec: ReplayData?
    private var stopped = false

    // Playback
    private var start: Double = 0
    private var end: Double = 0
    private var anchorAt: Double = 0
    private var anchorUptime: Double = 0
    private var playing = false
    private var speed: Double = 1
    private var idx = -1
    private var posPtr = 0
    private var carPtr = 0
    private var lastPublish: Double = 0

    init(store: PitwallStore, session: SessionRef) {
        self.store = store
        self.session = session
        store.status = .loading
        store.error = nil
        store.replay = ReplayInfo(name: Self.displayName(session), start: 0, end: 0, playing: false, speed: 1, loadProgress: 0)
        loadTask = Task { [weak self] in await self?.load() }
    }

    static func displayName(_ s: SessionRef) -> String {
        [s.meetingName, s.name].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    func stop() {
        stopped = true
        loadTask?.cancel()
        loadTask = nil
        timer?.invalidate()
        timer = nil
        (rec as? OpenF1Replay)?.stream.stop()
        rec = nil
    }

    // MARK: Loading

    private func load() async {
        guard let store else { return }
        let me = WeakRef(self)
        let report: @Sendable (Double) -> Void = { fraction in
            Task { @MainActor in me.value?.loaded(fraction) }
        }
        do {
            // Signed in: F1's own archive, the fuller of the two. Refused, or not signed in: OpenF1.
            if let token = store.account.validToken {
                do {
                    guard let path = try await Catalog.archivePath(for: session, token: token) else {
                        throw ArchiveError.failed("This session isn't in F1's archive (yet)")
                    }
                    let rec = try await Task.detached(priority: .userInitiated) {
                        try await Archive.load(path: path, token: token, progress: report)
                    }.value
                    await store.history.prepare(rec)
                    guard !stopped, !Task.isCancelled else { return }
                    begin(rec)
                    return
                } catch ArchiveError.auth {
                    store.account.reportRefused(token)
                }
            }
            setOrigin("OpenF1")
            let session = session
            let built = try await Task.detached(priority: .userInitiated) {
                try await OpenF1Timing.load(session: session, progress: report)
            }.value
            await store.history.prepare(built.rec)
            guard !stopped, !Task.isCancelled else { return }
            let stream = OpenF1Stream(plan: built.plan)
            stream.onLoaded = { [weak self] range in self?.landed(range) }
            begin(OpenF1Replay(rec: built.rec, stream: stream))
        } catch {
            guard !stopped, !(error is CancellationError) else { return }
            store.status = .error
            store.error = error.localizedDescription
            store.replay = nil
        }
    }

    private func setOrigin(_ origin: String) {
        guard let store, var r = store.replay else { return }
        r.origin = origin
        store.replay = r
    }

    /// Car data landed for track times that playback may already have passed: read them again
    private func landed(_ range: ClosedRange<Double>) {
        guard let rec, let store, rec.positionTimes.count > 0 else { return }
        let tn = store.trackNow()
        guard range.lowerBound <= tn + Self.lookaheadMs, range.upperBound >= tn - 150_000 else { return }
        store.buffers.reset()
        posPtr = Self.lowerBound(rec.positionTimes, tn - 150_000)
        carPtr = Self.lowerBound(rec.carTimes, tn - 60_000)
        step()
        // Wakes the map when paused
        store.resync += 1
        publish(force: true)
    }

    private func loaded(_ fraction: Double) {
        guard !stopped, rec == nil, let store, var r = store.replay else { return }
        r.loadProgress = fraction
        store.replay = r
    }

    // MARK: Playback

    private var uptimeMs: Double { CACurrentMediaTime() * 1000 }

    /// The playhead (track time, epoch ms)
    private func now() -> Double {
        playing ? min(end, anchorAt + (uptimeMs - anchorUptime) * speed) : anchorAt
    }

    private func begin(_ rec: ReplayData) {
        guard let store else { return }
        self.rec = rec
        start = rec.times.first ?? 0
        end = rec.times.last ?? 0
        anchorAt = rec.startAt ?? start
        anchorUptime = uptimeMs
        store.wallNow = { [weak self] in
            MainActor.assumeIsolated { self?.now() } ?? F1Time.nowMs()
        }
        store.buffers.reset()
        store.status = .ready
        store.error = nil
        store.replay = ReplayInfo(name: rec.name, start: start, end: end, playing: playing, speed: speed, loadProgress: nil, origin: rec.origin)
        store.replayAt = anchorAt
        step(seeking: true)
        // Loading parsed tens of MB of JSON that's freed now: hand the empty pages back
        malloc_zone_pressure_relief(nil, 0)
        let t = Timer(timeInterval: Self.stepInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.step() }
        }
        t.tolerance = 0.02
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func publish(force: Bool = false) {
        guard let store else { return }
        let t = uptimeMs
        if !force && t - lastPublish < Self.publishEvery { return }
        lastPublish = t
        guard var r = store.replay else { return }
        let at = now()
        // The bar shows whole seconds: move it when that changes, or on a jump
        if force || (at / 1000).rounded(.down) != (store.replayAt / 1000).rounded(.down) { store.replayAt = at }
        r.playing = playing
        r.speed = speed
        r.note = rec?.note(at: at)
        if r != store.replay { store.replay = r }
    }

    private func step(seeking: Bool = false) {
        guard let rec, let store else { return }
        let times = rec.times
        let at = now()
        var i = idx
        if i < 0 || times[i] > at { i = max(0, Self.lowerBound(times, at + 1) - 1) }
        while i + 1 < times.count && times[i + 1] <= at { i += 1 }
        if i != idx {
            idx = i
            // The playhead is the board's clock: no LiveClock, so trackNow() is wallNow()
            store.replace(rec.state(at: i), clock: nil, jump: seeking)
        }
        let tn = store.trackNow()
        rec.focus(at: tn)
        if seeking {
            store.buffers.reset()
            // A few minutes back: enough on-track trace for a live-built track shape
            posPtr = Self.lowerBound(rec.positionTimes, tn - 150_000)
            carPtr = Self.lowerBound(rec.carTimes, tn - 60_000)
        }
        let posEnd = Self.lowerBound(rec.positionTimes, tn + Self.lookaheadMs)
        if posEnd > posPtr { store.buffers.ingest(positions: rec.positions(from: posPtr, to: posEnd)) }
        posPtr = max(posPtr, posEnd)
        let carEnd = Self.lowerBound(rec.carTimes, tn + Self.lookaheadMs)
        if carEnd > carPtr {
            let frames = rec.carData(from: carPtr, to: carEnd)
            if !frames.isEmpty { store.buffers.ingest(carData: frames); store.carDataArrived() }
        }
        carPtr = max(carPtr, carEnd)
        if playing && at >= end {
            anchorAt = end
            playing = false
            publish(force: true)
        } else {
            publish(force: seeking)
        }
    }

    /// First index with times[i] >= t
    private static func lowerBound(_ times: [Double], _ t: Double) -> Int {
        var lo = 0, hi = times.count
        while lo < hi {
            let mid = (lo + hi) >> 1
            if times[mid] < t { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }

    private func reanchor() {
        anchorAt = now()
        anchorUptime = uptimeMs
    }

    // MARK: FeedSource

    func setPlaying(_ play: Bool) {
        guard rec != nil else { return }
        if play {
            guard !playing else { return }
            if anchorAt >= end { anchorAt = start }
            anchorUptime = uptimeMs
            playing = true
            step(seeking: anchorAt == start)
            publish(force: true)
        } else {
            guard playing else { return }
            reanchor()
            playing = false
            publish(force: true)
        }
    }

    func seek(to at: Double) {
        guard rec != nil else { return }
        anchorAt = min(end, max(start, at))
        anchorUptime = uptimeMs
        idx = -1
        step(seeking: true)
    }

    func setSpeed(_ s: Double) {
        guard rec != nil else { return }
        reanchor()
        speed = min(16, max(0.25, s))
        publish(force: true)
    }
}
