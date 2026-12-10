import Foundation

// Past sessions straight from F1's timing archive (livetiming.formula1.com/static), signed in
// with F1 TV: timing, map, telemetry. A session is a folder of per-topic .jsonStream files, one
// line per update: the time since the archive started ("HH:MM:SS.mmm"), then a JSON patch
// (base64 raw deflate for the .z topics). This turns them into a `Recording` the replay plays.
// A port of src/data/archive.ts.

enum ArchiveError: LocalizedError {
    /// The archive wants an F1 TV sign-in (401)
    case auth(String)
    /// F1 accepts the sign-in but won't send this session (403)
    case forbidden(String)
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .auth(let s), .forbidden(let s), .failed(let s): return s
        }
    }
}

enum Archive {
    /// F1's archive. A `file://` folder with the same layout works too (development: a saved copy,
    /// set with `defaults write com.marcuslai.PitWall ArchiveBase file:///path/`).
    nonisolated(unsafe) static var base: URL = {
        if let s = UserDefaults.standard.string(forKey: "ArchiveBase"), let u = URL(string: s) { return u }
        return URL(string: "https://livetiming.formula1.com/static/")!
    }()

    static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 30
        c.httpMaximumConnectionsPerHost = 8
        c.urlCache = nil
        return URLSession(configuration: c)
    }()

    /// Fetches one archive file: nil on 404. 401 and 403 become `ArchiveError`s.
    static func fetch(_ url: URL, token: String?, progress: ((Int, Int) -> Void)? = nil) async throws -> Data? {
        if url.isFileURL {
            return FileManager.default.contents(atPath: url.path)
        }
        var req = URLRequest(url: url)
        if let token { req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        let (data, res): (Data, URLResponse)
        if let progress {
            (data, res) = try await Downloader.shared.get(req, progress: progress)
        } else {
            (data, res) = try await session.data(for: req)
        }
        let status = (res as? HTTPURLResponse)?.statusCode ?? 200
        switch status {
        case 200..<300: return data
        case 404: return nil
        case 401:
            throw ArchiveError.auth(token == nil ? "Sign in to F1 TV first" : "F1 TV refused the sign-in")
        case 403:
            // F1's replay archive only goes back about two seasons; a current session can also be
            // region-locked until the season ends, or F1 can block a whole network
            throw ArchiveError.forbidden("F1 won't send this session (403). Its replay archive only covers about this season and last; older ones aren't available.")
        default:
            throw ArchiveError.failed("F1's archive answered \(status)")
        }
    }

    static func json(_ url: URL, token: String?) async throws -> Any? {
        guard let data = try await fetch(url, token: token) else { return nil }
        return try JSONSerialization.jsonObject(with: data.droppingBOM())
    }

    /// The season's sessions as the archive lists them (only ones that have happened)
    static func yearIndex(_ year: Int, token: String?) async throws -> [String: Any]? {
        try await json(base.appendingPathComponent("\(year)/Index.json"), token: token) as? [String: Any]
    }

    /// Folder of a session in the archive, e.g. "2024/2024-10-27_Mexico_City_Grand_Prix/2024-10-27_Race/"
    static func path(year: Int, sessionKey: Int, token: String?) async throws -> String? {
        let index = try await yearIndex(year, token: token)
        for m in index?["Meetings"] as? [[String: Any]] ?? [] {
            for s in m["Sessions"] as? [[String: Any]] ?? [] where (s["Key"] as? NSNumber)?.intValue == sessionKey {
                if let p = s["Path"] as? String { return p }
            }
        }
        return nil
    }

    static func folder(_ path: String) -> URL {
        var p = path
        while p.hasPrefix("/") { p.removeFirst() }
        if !p.hasSuffix("/") { p += "/" }
        return URL(string: p, relativeTo: base)!.absoluteURL
    }

    // MARK: Loading a session

    static let topics = [
        "SessionInfo", "SessionStatus", "TrackStatus", "ExtrapolatedClock", "LapCount", "DriverList",
        "TimingData", "TimingAppData", "TimingStats", "RaceControlMessages", "WeatherData",
        "WeatherDataSeries", "TeamRadio", "PitLaneTimeCollection", "Heartbeat", "Position.z", "CarData.z",
    ]
    /// Rough share of the download, for the progress bar
    private static let weight: [String: Double] = ["Position.z": 8, "CarData.z": 8, "TimingData": 6]
    static let frameMs: Double = 500
    static let keyEvery = 240

    /// Downloads and decodes one archived session. Runs off the main actor; `progress` is called
    /// with 0...1 from background threads.
    static func load(path: String, token: String?, progress: @escaping @Sendable (Double) -> Void) async throws -> Recording {
        let folder = folder(path)
        let index: [String: Any]?
        do {
            index = try await json(folder.appendingPathComponent("Index.json"), token: token) as? [String: Any]
        } catch let e as ArchiveError {
            if case .failed = e { index = nil } else { throw e }
        } catch {
            if error is CancellationError { throw error }
            index = nil
        }
        let listed = (index?["Feeds"] as? [String: Any]).map { Set($0.keys) }
        let wanted = topics.filter { listed == nil || listed!.contains($0) }

        let tracker = ProgressTracker(topics: wanted, weight: weight, report: progress)
        var texts: [String: Data] = [:]
        try await withThrowingTaskGroup(of: (String, Data?).self) { group in
            for topic in wanted {
                group.addTask {
                    let data = try await fetch(folder.appendingPathComponent("\(topic).jsonStream"), token: token) { read, total in
                        if total > 0 { tracker.set(topic, min(0.99, Double(read) / Double(total))) }
                    }
                    tracker.set(topic, 1)
                    return (topic, data)
                }
            }
            for try await (topic, data) in group {
                if let data { texts[topic] = data }
            }
        }
        try Task.checkCancellation()
        guard texts["SessionInfo"] != nil || texts["TimingData"] != nil else {
            throw ArchiveError.failed("F1's archive has no timing for this session yet")
        }

        // Plain topics become patches, kept as their JSON text and parsed when a frame is applied:
        // a race has tens of thousands, and as parsed trees they'd take several times the memory.
        // The compressed ones are packed as they're decoded.
        var msgs: [Msg] = []
        var bodies: [Data] = Array(repeating: Data(), count: topics.count)
        var stamps: [(at: Double, utc: Double)] = [] // archive offset vs. real time, for the base time
        var started: Double? // archive offset when the session clock started
        var firstInfo: JSON?
        for (ti, topic) in topics.enumerated() where !topic.hasSuffix(".z") {
            guard let data = texts.removeValue(forKey: topic) else { continue }
            var body = Data()
            body.reserveCapacity(data.count)
            Decode.streamLines(data) { at, range in
                // JSONSerialization autoreleases its objects: drain them line by line, or a race's
                // worth piles up (hundreds of MB) before the pool around this task ever empties
                autoreleasepool {
                    let line = data.subdata(in: range)
                    switch topic {
                    case "Heartbeat":
                        if stamps.count < 200, let hb = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                           let utc = (hb["Utc"] as? String).flatMap(Decode.utc) {
                            stamps.append((at, utc))
                        }
                        return
                    case "SessionStatus":
                        if started == nil, let st = try? JSONSerialization.jsonObject(with: line) as? [String: Any], st["Status"] as? String == "Started" {
                            started = at
                        }
                    case "SessionInfo":
                        if firstInfo == nil, let any = try? JSONSerialization.jsonObject(with: line) { firstInfo = JSON(any: any) }
                    default:
                        break
                    }
                    let lo = body.count
                    body.append(line)
                    msgs.append(Msg(at: at, topic: Int32(ti), lo: Int32(lo), hi: Int32(body.count)))
                }
            }
            bodies[ti] = body
        }

        let cars = CarSlots()
        var pos = Rows<Int32>(width: Recording.maxCars * Recording.posWidth)
        var car = Rows<Int16>(width: Recording.maxCars * Recording.carWidth)
        let fromHeartbeat = !stamps.isEmpty
        let zTopics = ["Position.z", "CarData.z"].filter { texts[$0] != nil }
        for (n, topic) in zTopics.enumerated() {
            guard let data = texts.removeValue(forKey: topic) else { continue }
            var lines: [(Double, Range<Int>)] = []
            Decode.streamLines(data) { at, range in lines.append((at, range)) }
            for (li, (at, range)) in lines.enumerated() {
                if li % 512 == 0 {
                    try Task.checkCancellation()
                    progress(0.8 + 0.15 * (Double(n) + Double(li) / Double(max(1, lines.count))) / Double(zTopics.count))
                }
                autoreleasepool {
                guard let b64 = Decode.zPayload(data.subdata(in: range)), let json = Decode.inflate(base64: b64) else { return }
                if topic == "Position.z" {
                    Decode.positionFrames(json) { t, entries in
                        if !fromHeartbeat && stamps.count < 200 { stamps.append((at, t)) }
                        let o = pos.push(t)
                        guard o >= 0 else { return }
                        for (num, any) in entries {
                            let s = cars.slot(num)
                            guard s >= 0, let e = Decode.positionEntry(any) else { continue }
                            let p = o + s * Recording.posWidth
                            pos.data[p] = e.status
                            pos.data[p + 1] = e.x
                            pos.data[p + 2] = e.y
                            pos.data[p + 3] = e.z
                        }
                    }
                } else {
                    Decode.carFrames(json) { t, entries in
                        if !fromHeartbeat && stamps.count < 200 { stamps.append((at, t)) }
                        let o = car.push(t)
                        guard o >= 0 else { return }
                        for (num, any) in entries {
                            let s = cars.slot(num)
                            guard s >= 0, let c = Decode.carEntry(any) else { continue }
                            let p = o + s * Recording.carWidth
                            car.data[p] = 1
                            car.data[p + 1] = Int16(clamping: c.rpm)
                            car.data[p + 2] = Int16(clamping: c.speed)
                            car.data[p + 3] = Int16(clamping: c.gear)
                            car.data[p + 4] = Int16(clamping: c.throttle)
                            car.data[p + 5] = Int16(clamping: c.brake)
                        }
                    }
                }
                }
            }
        }

        msgs.sort { $0.at < $1.at }

        // Real time of the archive's start: median of (timestamp - offset) over the first samples
        let offsets = stamps.map { $0.utc - $0.at }.sorted()
        var base0 = offsets.isEmpty ? Double.nan : offsets[offsets.count / 2]
        if !base0.isFinite {
            // No car data either: say the session started on schedule (StartDate is local time)
            let start = (firstInfo?["StartDate"]?.string).flatMap(Decode.utc) ?? 0
            base0 = start - Decode.gmtOffset(firstInfo?["GmtOffset"]?.string) - (started ?? msgs.first?.at ?? 0)
        }

        // Frames every half second: frame i applies msgs[firstMsg[i] ..< firstMsg[i + 1]]
        var times: [Double] = []
        var firstMsg: [Int32] = []
        for (k, m) in msgs.enumerated() {
            let ft = (m.at / frameMs).rounded(.up) * frameMs + base0
            if times.last != ft {
                times.append(ft)
                firstMsg.append(Int32(k))
            }
        }
        firstMsg.append(Int32(msgs.count))
        guard !times.isEmpty else { throw ArchiveError.failed("F1's archive has no timing for this session yet") }

        let nums = cars.nums
        pos.shrink(to: nums.count * Recording.posWidth)
        car.shrink(to: nums.count * Recording.carWidth)
        let rec = Recording(times: times, msgs: msgs, firstMsg: firstMsg, bodies: bodies, nums: nums, pos: pos, car: car)
        let info = rec.state(at: times.count - 1)["SessionInfo"]
        let name = [info?["Meeting"]?["Name"]?.string, info?["Name"]?.string].compactMap { $0 }.joined(separator: " · ")
        rec.name = name.isEmpty ? path : name
        // A minute before the lights (or the session clock) start
        if let started { rec.startAt = max(times[0], base0 + started - 60_000) }
        progress(1)
        return rec
    }
}

// MARK: - Recording

/// One patch: when it came (ms since the archive started), its topic (index into Archive.topics)
/// and where its JSON text is in that topic's body
struct Msg {
    var at: Double
    var topic: Int32
    var lo: Int32
    var hi: Int32
}

/// A growable table of fixed-width rows, one per frame time
struct Rows<T: FixedWidthInteger> {
    var times: [Double] = []
    var data: [T]
    var width: Int

    init(width: Int) {
        self.width = width
        data = [T](repeating: 0, count: width * 4096)
    }

    /// Adds a zeroed row at time t; returns its offset, or -1 when out of order
    mutating func push(_ t: Double) -> Int {
        guard t > (times.last ?? -.infinity) else { return -1 }
        let i = times.count
        if (i + 1) * width > data.count {
            data.append(contentsOf: repeatElement(0, count: data.count))
        }
        times.append(t)
        return i * width
    }

    /// Drops the growth slack and the unused car slots once loading is done
    mutating func shrink(to newWidth: Int) {
        var out = [T](repeating: 0, count: times.count * newWidth)
        if newWidth > 0 {
            for i in 0..<times.count {
                let src = i * width, dst = i * newWidth
                for k in 0..<newWidth { out[dst + k] = data[src + k] }
            }
        }
        data = out
        width = newWidth
    }
}

final class CarSlots {
    private(set) var nums: [String] = []
    private var slots: [String: Int] = [:]

    func slot(_ num: String) -> Int {
        if let s = slots[num] { return s }
        guard nums.count < Recording.maxCars else { return -1 }
        let s = nums.count
        nums.append(num)
        slots[num] = s
        return s
    }
}

/// One downloaded session: the topics as frames every half second (full states every two minutes,
/// the rest rebuilt on demand), and Position / CarData packed into integer rows.
/// Built off the main actor, then only used from the main actor (`state(at:)` keeps a cursor).
final class Recording: @unchecked Sendable {
    static let maxCars = 30
    static let posWidth = 4 // status (0 none, 1 on track, 2 off track), x, y, z
    static let carWidth = 6 // present, rpm, speed, gear, throttle, brake

    var name = ""
    /// Frame times (track time, epoch ms)
    let times: [Double]
    /// Where playback starts, if not at the first frame
    var startAt: Double?
    let nums: [String]
    private let msgs: [Msg]
    private let firstMsg: [Int32]
    private let bodies: [Data]
    private var keys: [LiveState] = []
    private let pos: Rows<Int32>
    private let car: Rows<Int16>

    var positionTimes: [Double] { pos.times }
    var carTimes: [Double] { car.times }

    init(times: [Double], msgs: [Msg], firstMsg: [Int32], bodies: [Data], nums: [String], pos: Rows<Int32>, car: Rows<Int16>) {
        self.times = times
        self.msgs = msgs
        self.firstMsg = firstMsg
        self.bodies = bodies
        self.nums = nums
        self.pos = pos
        self.car = car
        var s: LiveState = [:]
        for i in times.indices {
            s = apply(s, frame: i)
            if i % Archive.keyEvery == 0 { keys.append(s) }
        }
    }

    /// Applies frame i's patches, parsing each from its text
    private func apply(_ state: LiveState, frame i: Int) -> LiveState {
        var next = state
        for k in Int(firstMsg[i])..<Int(firstMsg[i + 1]) {
            let m = msgs[k]
            let topic = Archive.topics[Int(m.topic)]
            autoreleasepool {
                guard let any = try? JSONSerialization.jsonObject(with: bodies[Int(m.topic)].subdata(in: Int(m.lo)..<Int(m.hi)), options: [.fragmentsAllowed]) else { return }
                next[topic] = JSON.merge(next[topic], JSON(any: any))
            }
        }
        return next
    }

    private var cur = -1
    private var curState: LiveState = [:]

    /// All topics except Position/CarData at frame i
    func state(at i: Int) -> LiveState {
        if i == cur { return curState }
        var from = cur
        if !(cur >= 0 && cur < i && i - cur <= Archive.keyEvery) {
            let k = i / Archive.keyEvery
            from = k * Archive.keyEvery
            curState = keys[k]
        }
        if from + 1 <= i {
            for j in (from + 1)...i { curState = apply(curState, frame: j) }
        }
        cur = i
        return curState
    }

    /// Position frames [from, to) by index into positionTimes
    func positions(from: Int, to: Int) -> [PositionFrame] {
        guard from < to else { return [] }
        var out: [PositionFrame] = []
        out.reserveCapacity(to - from)
        let w = pos.width
        for i in from..<to {
            let o = i * w
            var entries: [(num: String, x: Float, y: Float, z: Float, onTrack: Bool)] = []
            entries.reserveCapacity(nums.count)
            for s in 0..<nums.count {
                let p = o + s * Self.posWidth
                let st = pos.data[p]
                guard st != 0 else { continue }
                entries.append((nums[s], Float(pos.data[p + 1]), Float(pos.data[p + 2]), Float(pos.data[p + 3]), st == 1))
            }
            out.append(PositionFrame(t: pos.times[i], entries: entries))
        }
        return out
    }

    /// CarData frames [from, to) by index into carTimes
    func carData(from: Int, to: Int) -> [CarDataFrame] {
        guard from < to else { return [] }
        var out: [CarDataFrame] = []
        out.reserveCapacity(to - from)
        let w = car.width
        for i in from..<to {
            let o = i * w
            var cars: [(num: String, rpm: Float, speed: Float, gear: Int8, throttle: Float, brake: Float)] = []
            cars.reserveCapacity(nums.count)
            for s in 0..<nums.count {
                let p = o + s * Self.carWidth
                guard car.data[p] != 0 else { continue }
                let d = car.data
                let c = Decode.carSample(rpm: Int32(d[p + 1]), speed: Int32(d[p + 2]), gear: Int32(d[p + 3]), throttle: Int32(d[p + 4]), brake: Int32(d[p + 5]))
                cars.append((nums[s], c.rpm, c.speed, c.gear, c.throttle, c.brake))
            }
            out.append(CarDataFrame(t: car.times[i], cars: cars))
        }
        return out
    }

    /// Bytes held for Position/CarData (for checking memory use)
    var packedBytes: Int {
        pos.data.count * MemoryLayout<Int32>.size + car.data.count * MemoryLayout<Int16>.size + (pos.times.count + car.times.count + times.count) * 8
            + msgs.count * MemoryLayout<Msg>.stride + bodies.reduce(0) { $0 + $1.count }
    }
}

/// Downloads with byte progress (URLSession's async API has none, and reading its byte stream
/// one byte at a time is slow for multi-megabyte topics)
private final class Downloader: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    static let shared = Downloader()

    private struct Job {
        var data = Data()
        var response: URLResponse?
        var progress: (Int, Int) -> Void
        var done: CheckedContinuation<(Data, URLResponse), Error>
    }

    private let lock = NSLock()
    private var jobs: [Int: Job] = [:]
    private lazy var session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 30
        c.httpMaximumConnectionsPerHost = 8
        c.urlCache = nil
        return URLSession(configuration: c, delegate: self, delegateQueue: nil)
    }()

    func get(_ req: URLRequest, progress: @escaping (Int, Int) -> Void) async throws -> (Data, URLResponse) {
        let task = session.dataTask(with: req)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { cont in
                lock.lock()
                jobs[task.taskIdentifier] = Job(progress: progress, done: cont)
                lock.unlock()
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        lock.lock()
        jobs[dataTask.taskIdentifier]?.response = response
        if response.expectedContentLength > 0 { jobs[dataTask.taskIdentifier]?.data.reserveCapacity(Int(response.expectedContentLength)) }
        lock.unlock()
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        jobs[dataTask.taskIdentifier]?.data.append(data)
        let job = jobs[dataTask.taskIdentifier]
        lock.unlock()
        if let job { job.progress(job.data.count, Int(job.response?.expectedContentLength ?? 0)) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let job = jobs.removeValue(forKey: task.taskIdentifier)
        lock.unlock()
        guard let job else { return }
        if let error {
            job.done.resume(throwing: (error as? URLError)?.code == .cancelled ? CancellationError() : error)
        } else if let response = job.response ?? task.response {
            job.done.resume(returning: (job.data, response))
        } else {
            job.done.resume(throwing: URLError(.badServerResponse))
        }
    }
}

/// Download progress across topics, weighted by their rough size
private final class ProgressTracker: @unchecked Sendable {
    private let lock = NSLock()
    private var share: [String: Double]
    private let weight: [String: Double]
    private let total: Double
    private let report: @Sendable (Double) -> Void
    private var lastReported = -1.0

    init(topics: [String], weight: [String: Double], report: @escaping @Sendable (Double) -> Void) {
        share = Dictionary(uniqueKeysWithValues: topics.map { ($0, 0) })
        self.weight = weight
        total = topics.reduce(0) { $0 + (weight[$1] ?? 0.3) }
        self.report = report
    }

    func set(_ topic: String, _ fraction: Double) {
        lock.lock()
        share[topic] = fraction
        let f = 0.8 * share.reduce(0) { $0 + $1.value * (weight[$1.key] ?? 0.3) } / max(total, 1)
        let send = f - lastReported >= 0.01 || fraction >= 1
        if send { lastReported = f }
        lock.unlock()
        if send { report(f) }
    }
}

extension Data {
    func droppingBOM() -> Data {
        count >= 3 && self[startIndex] == 0xEF && self[startIndex + 1] == 0xBB && self[startIndex + 2] == 0xBF ? dropFirst(3) : self
    }
}
