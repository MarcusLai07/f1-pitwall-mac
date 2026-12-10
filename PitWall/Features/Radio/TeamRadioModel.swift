import AVFoundation
import Foundation
import Observation

/// One team radio clip, as the panel lists it
struct RadioClip: Identifiable, Equatable {
    var url: URL
    var num: String
    var tla: String
    var colorHex: String
    /// When it was recorded (epoch ms)
    var utc: Double
    /// That moment on the track's clock, "HH:mm:ss"
    var time: String
    /// Recorded in the last 90 seconds of the board's time
    var isNew = false

    var id: URL { url }
}

/// Team radio for the panel: the clips up to the board's time, newest first, worked out once per
/// state change and assigned only when they change. It also owns playback and transcripts.
/// A port of the list half of the extension's src/widgets/TeamRadio.tsx.
///
/// Clips come from F1's TeamRadio topic: `Captures`, each with `Utc`, `RacingNumber` and `Path`.
/// F1's paths are relative to the session's folder in its archive (SessionInfo's `Path`), live and
/// in archive replays alike; OpenF1 replays put the clip's whole URL in `Path`.
@MainActor
@Observable
final class TeamRadioModel {
    /// Where F1 keeps the clips (they're public: no sign-in needed to play them)
    static let audioBase = "https://livetiming.formula1.com/static/"
    /// How long a clip counts as new
    static let newMs: Double = 90_000

    struct Origin: Equatable {
        var source: SourceKind
        var session: Int?
    }

    /// Up to the board's time, newest first
    private(set) var clips: [RadioClip] = []
    /// The source and session `clips` came from: the panel shows none while another one loads
    private(set) var origin = Origin(source: .none, session: nil)
    /// Clip lengths in seconds, as they're found out
    private(set) var lengths: [URL: Double] = [:]

    let player = RadioPlayer()
    let transcripts = RadioTranscripts()

    // The session's clips in time order, rebuilt only when the topic, drivers, folder or offset change
    @ObservationIgnored private var all: [RadioClip] = []
    @ObservationIgnored private var topic: JSON?
    @ObservationIgnored private var drivers: [Driver] = []
    @ObservationIgnored private var folder: String?
    @ObservationIgnored private var offset: Double = 0
    // How many of `all` are shown, and how many of those are no longer new
    @ObservationIgnored private var shownCount = -1
    @ObservationIgnored private var oldCount = -1

    // Lengths: looked up a few at a time for the rows on screen, and published together
    @ObservationIgnored private var lengthAsked = Set<URL>()
    @ObservationIgnored private var lengthQueue: [URL] = []
    @ObservationIgnored private var lengthsLoading = 0
    @ObservationIgnored private var lengthsLanded: [URL: Double] = [:]
    @ObservationIgnored private var lengthFlush: Task<Void, Never>?

    init() {
        player.onLength = { [weak self] url, seconds in self?.noteLength(url, seconds) }
    }

    /// Hooks the model into the store's state changes
    func attach(to store: PitwallStore) {
        store.onStateChange { [weak self] store, jump in self?.update(store, jump: jump) }
    }

    // MARK: The clip list

    private func update(_ store: PitwallStore, jump: Bool) {
        let origin = Origin(source: store.source, session: store.session?.key)
        if origin != self.origin {
            self.origin = origin
            player.stop()
        }

        let topic = store.state["TeamRadio"]
        let folder = store.state["SessionInfo"]?["Path"]?.string ?? store.session?.path
        let offset = Format.gmtOffset(store.header.gmtOffset ?? store.session?.gmtOffset)
        var rebuilt = false
        if topic != self.topic || folder != self.folder || offset != self.offset || store.drivers != drivers {
            self.topic = topic
            self.folder = folder
            self.offset = offset
            drivers = store.drivers
            all = Self.clips(topic, folder: folder, drivers: drivers, offset: offset)
            rebuilt = true
        }

        // In a replay the topic only holds clips up to the playhead; live, the board can run behind
        // the feed (the delay), so clips wait for its clock
        let now = store.trackNow()
        let count = Self.count(all, through: now + 1000)
        let old = min(count, Self.count(all, through: now - Self.newMs))
        guard rebuilt || count != shownCount || old != oldCount else { return }
        shownCount = count
        oldCount = old

        var next: [RadioClip] = []
        next.reserveCapacity(count)
        for i in stride(from: count - 1, through: 0, by: -1) {
            var clip = all[i]
            clip.isNew = i >= old
            next.append(clip)
        }
        if next != clips {
            clips = next
            transcripts.request(next.map(\.url))
        }
        // A seek back to before the clip that's playing: stop it
        if jump, let playing = player.playing, !next.contains(where: { $0.url == playing }) {
            player.stop()
        }
    }

    /// Clips in `all` recorded at or before `t` (they're in time order)
    private static func count(_ all: [RadioClip], through t: Double) -> Int {
        var lo = 0, hi = all.count
        while lo < hi {
            let mid = (lo + hi) >> 1
            if all[mid].utc <= t { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }

    /// Every capture in the topic that has a time and a playable URL, in time order
    static func clips(_ topic: JSON?, folder: String?, drivers: [Driver], offset: Double) -> [RadioClip] {
        let byNum = Dictionary(drivers.map { ($0.num, $0) }, uniquingKeysWith: { a, _ in a })
        var out: [(Int, RadioClip)] = []
        var seen = Set<URL>()
        for (i, c) in (topic?["Captures"]?.list ?? []).enumerated() {
            guard let utc = F1Time.parseUtc(c["Utc"]?.string),
                  let path = c["Path"]?.string,
                  let url = clipURL(path, folder: folder),
                  seen.insert(url).inserted
            else { continue }
            let num = c["RacingNumber"]?.string ?? ""
            let d = byNum[num]
            out.append((i, RadioClip(url: url, num: num, tla: d?.tla ?? num, colorHex: d?.colorHex ?? "808080",
                                     utc: utc, time: Format.trackClock(utc, offset: offset))))
        }
        return out.sorted { ($0.1.utc, $0.0) < ($1.1.utc, $1.0) }.map(\.1)
    }

    /// A capture's audio: an absolute URL as it is (OpenF1), otherwise F1's archive + the session's
    /// folder + the path, as the extension builds it
    static func clipURL(_ path: String, folder: String?) -> URL? {
        if let url = URL(string: path), let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http" {
            return url
        }
        guard var folder, !folder.isEmpty else { return nil }
        while folder.hasPrefix("/") { folder.removeFirst() }
        if !folder.hasSuffix("/") { folder += "/" }
        var file = path
        while file.hasPrefix("/") { file.removeFirst() }
        let text = audioBase + folder + file
        return URL(string: text) ?? text.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed).flatMap { URL(string: $0) }
    }

    // MARK: Lengths

    /// A row came on screen: find out how long its clip is, if that isn't known yet
    func wantLength(_ url: URL) {
        guard lengths[url] == nil, lengthAsked.insert(url).inserted else { return }
        lengthQueue.append(url)
        pumpLengths()
    }

    private func pumpLengths() {
        while lengthsLoading < 3, !lengthQueue.isEmpty {
            let url = lengthQueue.removeFirst()
            lengthsLoading += 1
            Task { [weak self] in
                let seconds = await Self.loadLength(url)
                self?.lengthLoaded(url, seconds)
            }
        }
    }

    /// Reads the clip's header for its duration (AVFoundation fetches only what it needs)
    nonisolated private static func loadLength(_ url: URL) async -> Double? {
        let asset = AVURLAsset(url: url)
        guard let duration = try? await asset.load(.duration), duration.isNumeric else { return nil }
        let seconds = duration.seconds
        return seconds.isFinite && seconds > 0 ? seconds : nil
    }

    private func lengthLoaded(_ url: URL, _ seconds: Double?) {
        lengthsLoading -= 1
        if let seconds { lengthsLanded[url] = seconds }
        pumpLengths()
        // Several land at once as a list comes on screen: publish them together
        guard lengthFlush == nil else { return }
        lengthFlush = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            self?.flushLengths()
        }
    }

    private func flushLengths() {
        lengthFlush = nil
        guard !lengthsLanded.isEmpty else { return }
        lengths.merge(lengthsLanded) { _, new in new }
        lengthsLanded = [:]
    }

    /// The player found a clip's length as it loaded it
    private func noteLength(_ url: URL, _ seconds: Double) {
        guard seconds.isFinite, seconds > 0, lengths[url] == nil else { return }
        lengthAsked.insert(url)
        lengths[url] = seconds
    }
}
