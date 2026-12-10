import Foundation
import Observation
import QuartzCore

/// Team radio transcripts, made on this Mac (see `RadioSpeech`), one clip at a time, newest first.
/// Opt-in: off until switched on, like the extension's Transcripts setting. Transcripts are kept in
/// the app's Caches folder, keyed by clip URL, so a clip is only ever transcribed once.
/// A port of src/radio/transcriber.ts.
@MainActor
@Observable
final class RadioTranscripts {
    enum Status: Equatable {
        case off
        /// Getting the speech model ready: how much of its download is done, when known
        case preparing(Double?)
        case ready
        /// Speech recognition isn't allowed for the app (System Settings)
        case denied
        /// No on-device speech recognition for English on this Mac
        case unavailable
        case failed(String)
    }

    private static let enabledKey = "radioTranscripts"

    private(set) var enabled = UserDefaults.standard.bool(forKey: RadioTranscripts.enabledKey)
    private(set) var status: Status = .off
    /// Clip URL → text ("" = no speech)
    private(set) var texts: [URL: String] = [:]
    /// Clips that couldn't be fetched or transcribed, this session
    private(set) var failed: Set<URL> = []
    /// Waiting, next first
    private(set) var queue: [URL] = []
    private(set) var working: URL?

    /// Clips not transcribed yet, including the one in hand
    var pending: Int { queue.count + (working == nil ? 0 : 1) }

    @ObservationIgnored private var engine: RadioSpeech?
    /// Bumped when transcripts are switched off or on, so late answers from before are dropped
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var listed: [URL] = []
    /// When each transcript was made, for keeping the newest on disk
    @ObservationIgnored private var order: [URL] = []
    @ObservationIgnored private var loadedSaved = false
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var lastProgress: CFTimeInterval = 0

    init() {
        if enabled { start() }
    }

    func setEnabled(_ on: Bool) {
        guard on != enabled else { return }
        enabled = on
        UserDefaults.standard.set(on, forKey: Self.enabledKey)
        if on {
            start()
        } else {
            generation += 1
            engine = nil
            status = .off
            queue = []
            working = nil
        }
    }

    /// The clips listed now, newest first: whatever hasn't been transcribed goes to the front of the
    /// queue, and clips no longer listed (another session, or after a seek back) leave it.
    /// Remembered while transcripts are off, for when they're switched on.
    func request(_ urls: [URL]) {
        listed = urls
        guard enabled else { return }
        let shown = Set(urls)
        var skip = Set(queue)
        skip.formUnion(failed)
        if let working { skip.insert(working) }
        let fresh = urls.filter { texts[$0] == nil && !skip.contains($0) }
        let next = fresh + queue.filter { shown.contains($0) && texts[$0] == nil }
        if next != queue { queue = next }
        pump()
    }

    // MARK: Engine

    private func start() {
        generation += 1
        let gen = generation
        status = .preparing(nil)
        let report: @Sendable (Double) -> Void = { [weak self] fraction in
            Task { @MainActor in self?.downloaded(fraction, gen) }
        }
        Task { [weak self] in
            guard let self else { return }
            if !loadedSaved {
                loadedSaved = true
                let saved = await Task.detached(priority: .utility) { TranscriptFile.load() }.value
                for e in saved where texts[e.url] == nil {
                    texts[e.url] = e.text
                    order.append(e.url)
                }
                // Asked for while those loaded: no need to do them again
                queue.removeAll { self.texts[$0] != nil }
            }
            do {
                let engine = try await RadioSpeech.make(progress: report)
                guard gen == generation else { return }
                self.engine = engine
                status = .ready
                request(listed)
                pump()
            } catch {
                guard gen == generation else { return }
                status = Self.status(for: error)
            }
        }
    }

    /// The speech model's download, shown at most once a second
    private func downloaded(_ fraction: Double, _ gen: Int) {
        guard gen == generation, case .preparing = status else { return }
        let now = CACurrentMediaTime()
        guard now - lastProgress >= 1 || fraction >= 1 else { return }
        lastProgress = now
        status = .preparing(fraction)
    }

    private static func status(for error: Error) -> Status {
        switch error as? RadioSpeech.Failure {
        case .denied: .denied
        case .unavailable: .unavailable
        default: .failed(error.localizedDescription)
        }
    }

    private func pump() {
        guard working == nil, status == .ready, let engine, !queue.isEmpty else { return }
        let url = queue.removeFirst()
        working = url
        let gen = generation
        Task { [weak self] in
            var text: String?
            var failure: Error?
            do { text = try await engine.transcribe(url) } catch { failure = error }
            guard let self, gen == generation else { return }
            working = nil
            if let text {
                texts[url] = text
                order.append(url)
                saveSoon()
            } else if let failure, case .denied? = failure as? RadioSpeech.Failure {
                // Not allowed: stop here, with the clip back at the front for when it is
                status = .denied
                queue.insert(url, at: 0)
                return
            } else {
                failed.insert(url)
            }
            pump()
        }
    }

    // MARK: Disk

    private func saveSoon() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled, let self else { return }
            var seen = Set<URL>()
            var entries: [TranscriptFile.Entry] = []
            for url in order.reversed() where seen.insert(url).inserted {
                guard let text = texts[url] else { continue }
                entries.append(.init(url: url, text: text))
                if entries.count == TranscriptFile.keep { break }
            }
            let list = Array(entries.reversed())
            await Task.detached(priority: .utility) { TranscriptFile.save(list) }.value
        }
    }
}

/// Transcripts on disk: Caches/com.marcuslai.PitWall/radio/transcripts.json, the newest 600, oldest
/// first, each keyed by its clip's URL
enum TranscriptFile {
    static let keep = 600

    struct Entry: Codable, Sendable {
        var url: URL
        var text: String
    }

    private static var file: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("com.marcuslai.PitWall/radio/transcripts.json")
    }

    static func load() -> [Entry] {
        guard let file, let data = try? Data(contentsOf: file) else { return [] }
        return (try? JSONDecoder().decode([Entry].self, from: data)) ?? []
    }

    static func save(_ entries: [Entry]) {
        guard let file, let data = try? JSONEncoder().encode(entries) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
    }
}
