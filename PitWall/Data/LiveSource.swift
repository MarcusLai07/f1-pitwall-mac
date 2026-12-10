import Foundation

// Live, straight from F1: livetiming.formula1.com's SignalR Core hub over its Server-Sent Events
// transport, with the F1 TV token in a header. Signed in, the feed includes car data and team
// radio; signed out it's F1's free feed (timing, positions, race control). Everything is held
// back by the delay setting so the board can match the stream being watched.
// A port of src/data/f1live.ts (without the lap and pit-stop history).

@MainActor
final class LiveSource: FeedSource {
    static let hub = URL(string: "https://livetiming.formula1.com/signalrcore")!
    static let topics = [
        "Heartbeat", "SessionInfo", "SessionStatus", "TrackStatus", "ExtrapolatedClock", "LapCount",
        "DriverList", "TimingData", "TimingAppData", "TimingStats", "RaceControlMessages", "WeatherData",
        "PitLaneTimeCollection", "TeamRadio", "Position.z", "CarData.z",
    ]
    /// Positions and car data are let through slightly ahead of the board's clock, for the map and
    /// telemetry to interpolate into
    private static let lookaheadMs: Double = 1500
    /// Largest believable difference between F1's clock and ours
    private static let maxSkewMs: Double = 5 * 60_000
    /// A 403 means F1 is blocking the connection at its edge, not a passing glitch; wait this long
    /// before trying again so repeated attempts don't deepen a rate-limit
    private static let blockRetry: TimeInterval = 3 * 60

    private struct Pending {
        var at: Double // server time, ms
        var topic: String
        var data: JSON
        var replace: Bool // a full snapshot (subscribe result) rather than a patch
    }

    private weak var store: PitwallStore?
    private var task: Task<Void, Never>?
    private var ticker: Timer?

    private var state: LiveState = [:]
    private var pending: [Pending] = []
    private var posQ: [PositionFrame] = []
    private var carQ: [CarDataFrame] = []
    private var skew: Double = 0 // server clock minus ours, from message timestamps
    private var skews: [Double] = []
    private var sessionKey: Int?
    private var clock: LiveClock
    private var failures = 0
    private var subscribed = false
    private var seen = Set<String>()
    private var withToken = false

    init(store: PitwallStore) {
        self.store = store
        clock = LiveClock(paused: false, systemTime: 0, trackTime: -store.liveDelay * 1000)
        store.buffers.reset()
        store.wallNow = { F1Time.nowMs() }
        store.status = .connecting
        store.error = nil
        store.replay = nil
        store.feed = nil
        store.clock = clock

        let t = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        t.tolerance = 0.03
        RunLoop.main.add(t, forMode: .common)
        ticker = t

        task = Task { [weak self] in await self?.run() }
    }

    func stop() {
        task?.cancel()
        task = nil
        ticker?.invalidate()
        ticker = nil
    }

    // MARK: The board's clock

    private func serverNow() -> Double { F1Time.nowMs() + skew }

    /// Only from updates as they arrive: between sessions the subscribe snapshot holds the last
    /// session's heartbeat, hours old. Anything further off than a few minutes isn't a clock
    /// difference either.
    private func noteSkew(_ t: Double?) {
        guard let t, t.isFinite, abs(t - F1Time.nowMs()) <= Self.maxSkewMs else { return }
        skews.append(t - F1Time.nowMs())
        if skews.count > 40 { skews.removeFirst() }
        // Latency only ever makes a message look older: the largest offset is the closest
        skew = skews.max() ?? 0
    }

    /// Every 200 ms: let through everything the board's clock (server now minus the delay) reached
    private func tick() {
        guard let store else { return }
        let delayMs = store.liveDelay * 1000
        let trackTime = skew - delayMs
        if abs(trackTime - clock.trackTime) > 100 { clock = LiveClock(paused: false, systemTime: 0, trackTime: trackTime) }
        let now = F1Time.nowMs() + clock.trackTime

        var n = 0
        var next = state
        var changed = false
        while n < pending.count && pending[n].at <= now {
            let m = pending[n]
            next[m.topic] = m.replace ? m.data : JSON.merge(next[m.topic], m.data)
            n += 1
            changed = true
        }
        if n > 0 { pending.removeFirst(n) }

        var p = 0
        while p < posQ.count && posQ[p].t <= now + Self.lookaheadMs { p += 1 }
        if p > 0 {
            store.buffers.ingest(positions: Array(posQ[0..<p]))
            posQ.removeFirst(p)
        }
        var c = 0
        while c < carQ.count && carQ[c].t <= now + Self.lookaheadMs { c += 1 }
        if c > 0 {
            store.buffers.ingest(carData: Array(carQ[0..<c]))
            store.carDataArrived()
            carQ.removeFirst(c)
        }

        if changed {
            let key = next["SessionInfo"]?["Key"]?.int
            if let sessionKey, key != sessionKey {
                // A new session began: drop the old one's samples and traces
                store.buffers.reset()
            }
            sessionKey = key
            state = next
            let status = state["SessionStatus"]?["Status"]?.string ?? ""
            let ended = status == "Finalised" || status == "Ends"
            store.commit(state, clock: clock)
            // @Observable notifies on every set, so only set what changed
            let shown: SourceStatus = ended || state["SessionInfo"] == nil ? .waiting : .connected
            if store.status != shown { store.status = shown }
            if store.error != nil { store.error = nil }
        } else if store.clock != clock {
            store.clock = clock
        }
    }

    // MARK: Messages

    private func noteTopic(_ topic: String) {
        let name = topic.hasSuffix(".z") ? String(topic.dropLast(2)) : topic
        guard !seen.contains(name) else { return }
        seen.insert(name)
        store?.feed = FeedInfo(topics: seen.sorted(), withToken: withToken)
    }

    /// A decoded message from the connection, already parsed off the main actor
    fileprivate enum Item {
        case topic(String, JSON, at: Double?, replace: Bool) // at: the message's own time, if any
        case positions([PositionFrame], topic: String)
        case carData([CarDataFrame], topic: String)
        case heartbeat(Double?, replace: Bool)
        case subscribed
    }

    fileprivate func take(_ items: [Item]) {
        for item in items {
            switch item {
            case .subscribed:
                failures = 0 // subscribed: the connection works
                subscribed = true
            case let .topic(topic, data, at, replace):
                if !data.isNull { noteTopic(topic) }
                if !replace { noteSkew(at) }
                pending.append(Pending(at: at ?? serverNow(), topic: topic, data: data, replace: replace))
            case let .positions(frames, topic):
                noteTopic(topic)
                posQ.append(contentsOf: frames)
            case let .carData(frames, topic):
                noteTopic(topic)
                carQ.append(contentsOf: frames)
            case let .heartbeat(t, replace):
                noteTopic("Heartbeat")
                if !replace { noteSkew(t) }
            }
        }
    }

    // MARK: Connection

    private struct Blocked: LocalizedError {
        var errorDescription: String? { "F1 is blocking live timing from your connection (403)" }
    }

    private struct Failure: LocalizedError {
        var message: String
        var errorDescription: String? { message }
    }

    /// Connect, and keep reconnecting with backoff until stopped
    private func run() async {
        while !Task.isCancelled {
            subscribed = false
            // After a clean end (F1 drops idle streams between sessions) reconnect promptly
            var wait: TimeInterval = 1
            do {
                try await connection()
            } catch {
                if Task.isCancelled { return }
                failures += 1
                let blocked = error is Blocked
                // A 403 is a block, not a transient failure — hammering it only risks a deeper
                // rate-limit, so wait minutes and let the edge clear before trying again
                wait = blocked ? Self.blockRetry : min(30, pow(2, Double(min(failures, 5))))
                let base = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                store?.status = failures > 1 ? .offline : .connecting
                store?.error = blocked ? "\(base) — retrying in \(Int(wait / 60)) min" : base
            }
            // Back off, then reconnect (the subscribe result brings the whole state again)
            try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
        }
    }

    /// One connection; returns when F1 ends a stream that had been working
    private func connection() async throws {
        guard let store else { return }
        var token = store.account.validToken
        // One session per connection: F1's load balancer pins the connection with a cookie
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 24 * 3600
        config.urlCache = nil
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }

        func request(_ url: URL, method: String = "GET", contentType: String? = nil, body: Data? = nil) -> URLRequest {
            var r = URLRequest(url: url)
            r.httpMethod = method
            if let contentType { r.setValue(contentType, forHTTPHeaderField: "Content-Type") }
            if let token { r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
            r.httpBody = body
            return r
        }

        let negURL = URL(string: "\(Self.hub.absoluteString)/negotiate?negotiateVersion=1")!
        var (negData, negRes) = try await session.data(for: request(negURL, method: "POST", contentType: "application/json"))
        var status = (negRes as? HTTPURLResponse)?.statusCode ?? 0
        // A 401 means F1 refused the token: drop it and carry on with the free feed. A 403 is the
        // edge blocking the connection itself, which the free feed can't get around either.
        if (400..<500).contains(status) && status != 403, let t = token {
            if status == 401 { store.account.reportRefused(t) }
            token = nil
            (negData, negRes) = try await session.data(for: request(negURL, method: "POST", contentType: "application/json"))
            status = (negRes as? HTTPURLResponse)?.statusCode ?? 0
        }
        guard (200..<300).contains(status) else {
            if status == 403 { throw Blocked() }
            throw Failure(message: "F1 live timing answered \(status)")
        }
        // A first idea of F1's clock (to the second) before any update arrives, so the subscribe
        // snapshot is timed right on a machine whose clock is off
        if skews.isEmpty, let date = (negRes as? HTTPURLResponse)?.value(forHTTPHeaderField: "Date") {
            noteSkew(Self.httpDate(date))
        }
        withToken = token != nil
        store.feed = FeedInfo(topics: seen.sorted(), withToken: withToken)
        guard let neg = try JSONSerialization.jsonObject(with: negData) as? [String: Any],
              let connectionToken = neg["connectionToken"] as? String
        else { throw Failure(message: "F1 live timing sent an unexpected answer") }

        var comps = URLComponents(url: Self.hub, resolvingAgainstBaseURL: false)!
        comps.queryItems = [URLQueryItem(name: "id", value: connectionToken)]
        let url = comps.url!
        let send: @Sendable (String) async throws -> Void = { [token] text in
            var r = URLRequest(url: url)
            r.httpMethod = "POST"
            r.setValue("text/plain;charset=UTF-8", forHTTPHeaderField: "Content-Type")
            if let token { r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
            r.httpBody = Data((text + "\u{1e}").utf8)
            _ = try await session.data(for: r)
        }

        var streamReq = request(url)
        streamReq.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        let (bytes, res) = try await session.bytes(for: streamReq)
        let streamStatus = (res as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(streamStatus) else {
            if streamStatus == 403 { throw Blocked() }
            throw Failure(message: "F1 live timing answered \(streamStatus)")
        }
        try await send(#"{"protocol":"json","version":1}"#)
        // SignalR drops a client that's silent for 30 s
        let keepalive = Task.detached {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 15_000_000_000)
                if Task.isCancelled { break }
                try? await send(#"{"type":6}"#)
            }
        }
        defer { keepalive.cancel() }

        let subscribe = try String(decoding: JSONSerialization.data(withJSONObject: [
            "type": 1, "invocationId": "1", "target": "Subscribe", "arguments": [Self.topics],
        ] as [String: Any]), as: UTF8.self)

        // Read and decode off the main actor; hand decoded items over in small batches
        let reader = StreamReader()
        let me = WeakRef(self)
        let outcome: StreamReader.Outcome = try await Task.detached {
            try await reader.read(bytes, subscribe: { try await send(subscribe) }) { items in
                await me.value?.take(items)
            }
        }.value
        if case .ended = outcome {
            // F1 drops idle streams (between sessions): just reconnect
            if subscribed { return }
            throw Failure(message: "F1 closed the live timing stream")
        }
    }

    private static func httpDate(_ s: String) -> Double? {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "GMT")
        f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return f.date(from: s).map { $0.timeIntervalSince1970 * 1000 }
    }
}

/// Reads the SSE stream: SignalR messages, each ending in the record separator 0x1E, in `data:` lines
private final class StreamReader: @unchecked Sendable {
    enum Outcome { case ended }

    func read(
        _ bytes: URLSession.AsyncBytes,
        subscribe: @Sendable () async throws -> Void,
        deliver: @Sendable ([LiveSource.Item]) async -> Void
    ) async throws -> Outcome {
        var buffer = ""
        var handshaken = false
        for try await line in bytes.lines {
            try Task.checkCancellation()
            guard line.hasPrefix("data:") else { continue }
            var payload = line.dropFirst(5)
            if payload.first == " " { payload = payload.dropFirst() }
            buffer += payload
            var items: [LiveSource.Item] = []
            while let rs = buffer.firstIndex(of: "\u{1e}") {
                let part = String(buffer[..<rs])
                buffer.removeSubrange(...rs)
                guard !part.trimmingCharacters(in: .whitespaces).isEmpty,
                      let msg = (try? JSONSerialization.jsonObject(with: Data(part.utf8))) as? [String: Any]
                else { continue }
                if !handshaken {
                    if let err = msg["error"] as? String { throw StreamError(message: err) }
                    handshaken = true
                    try await subscribe()
                    continue
                }
                try decode(msg, into: &items)
            }
            if !items.isEmpty { await deliver(items) }
        }
        return .ended
    }

    struct StreamError: LocalizedError {
        var message: String
        var errorDescription: String? { message }
    }

    private func decode(_ msg: [String: Any], into items: inout [LiveSource.Item]) throws {
        let type = (msg["type"] as? NSNumber)?.intValue
        if type == 7 { throw StreamError(message: msg["error"] as? String ?? "F1 closed the connection") }
        if type == 3 {
            if let err = msg["error"] as? String { throw StreamError(message: err) }
            items.append(.subscribed)
            for (topic, data) in msg["result"] as? [String: Any] ?? [:] {
                take(topic, data, at: nil, replace: true, into: &items)
            }
        } else if type == 1, msg["target"] as? String == "feed" {
            let args = msg["arguments"] as? [Any] ?? []
            guard args.count >= 2, let topic = args[0] as? String else { return }
            let at = args.count > 2 ? (args[2] as? String).flatMap(Decode.utc) : nil
            take(topic, args[1], at: at, replace: false, into: &items)
        }
    }

    private func take(_ topic: String, _ data: Any, at: Double?, replace: Bool, into items: inout [LiveSource.Item]) {
        if topic.hasSuffix(".z") {
            // One unreadable frame isn't worth dropping the connection over
            guard let b64 = data as? String, let json = Decode.inflate(base64: b64) else { return }
            if topic == "Position.z" {
                var frames: [PositionFrame] = []
                Decode.positionFrames(json) { t, entries in frames.append(Decode.positionFrame(t, entries)) }
                items.append(.positions(frames, topic: topic))
            } else if topic == "CarData.z" {
                var frames: [CarDataFrame] = []
                Decode.carFrames(json) { t, cars in frames.append(Decode.carDataFrame(t, cars)) }
                items.append(.carData(frames, topic: topic))
            }
            return
        }
        if topic == "Heartbeat" {
            let utc = ((data as? [String: Any])?["Utc"] as? String).flatMap(Decode.utc)
            items.append(.heartbeat(utc, replace: replace))
            return
        }
        items.append(.topic(topic, JSON(any: data), at: at, replace: replace))
    }
}

/// A weak reference that can cross into background tasks
final class WeakRef<T: AnyObject>: @unchecked Sendable {
    weak var value: T?
    init(_ value: T) { self.value = value }
}
