import CryptoKit
import Foundation

// OpenF1's free API (api.openf1.org): every session since 2023, no account needed. Free use is
// capped at 3 requests a second and 30 a minute, and big tables come slowly (about a thousand rows
// a second per request), so every request here goes through one limiter, and the car tables
// (positions and telemetry) load in short windows from the playhead (see OpenF1Stream).

enum OpenF1 {
    static let base = "https://api.openf1.org/v1/"

    enum Failure: LocalizedError {
        case http(Int)
        case busy
        case empty

        var errorDescription: String? {
            switch self {
            case .http(let code): "OpenF1 answered \(code)"
            case .busy: "OpenF1 is busy. Try again in a minute."
            case .empty: "OpenF1 has no timing for this session yet"
            }
        }
    }

    private static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        // Big tables start after a few seconds and then trickle in
        c.timeoutIntervalForRequest = 60
        c.timeoutIntervalForResource = 300
        c.httpMaximumConnectionsPerHost = 6
        c.urlCache = nil
        return URLSession(configuration: c)
    }()

    static let limiter = Limiter()

    /// One table's rows as JSON. A 404 is OpenF1's "no results", returned as an empty array.
    /// `filters` are raw query parts, e.g. "date%3E=2026-12-06T13:00:00". A session that's over
    /// doesn't change, so pass `keep` for one: the answer is kept on disk and read back next time.
    static func get(_ table: String, session key: Int, _ filters: [String] = [], keep: Bool = false) async throws -> Data {
        let query = (["session_key=\(key)"] + filters).joined(separator: "&")
        guard let url = URL(string: "\(base)\(table)?\(query)") else { throw Failure.http(0) }
        if keep, let kept = await DiskCache.shared.read(url.absoluteString) { return kept }
        let data = try await fetch(url)
        if keep { await DiskCache.shared.write(url.absoluteString, data) }
        return data
    }

    /// Whether a session scheduled to end at `end` (epoch ms) is over and settled, so its answers
    /// can be kept. Generous, for red flags and OpenF1 catching up.
    static func isSettled(end: Double) -> Bool { end < Date().timeIntervalSince1970 * 1000 - 6 * 3_600_000 }

    private static func fetch(_ url: URL) async throws -> Data {
        var wait: Double = 2
        for attempt in 0..<6 {
            try Task.checkCancellation()
            await limiter.acquire()
            let data: Data, response: URLResponse
            do {
                (data, response) = try await session.data(from: url)
                await limiter.release()
            } catch {
                await limiter.release()
                if error is CancellationError || (error as? URLError)?.code == .cancelled { throw CancellationError() }
                guard attempt < 2 else { throw error }
                try await Task.sleep(for: .seconds(wait))
                wait *= 2
                continue
            }
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            switch code {
            case 200:
                return data
            case 404:
                return Data("[]".utf8)
            case 429, 500, 502, 503, 504:
                // Over the limit or overloaded: wait as told, or back off
                let told = ((response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Retry-After")).flatMap(Double.init)
                try await Task.sleep(for: .seconds(min(60, told ?? wait)))
                wait = min(30, wait * 2)
            default:
                throw Failure.http(code)
            }
        }
        throw Failure.busy
    }

    /// Rows of a table as dictionaries (small tables only: the car tables are parsed in place)
    static func rows(_ data: Data) -> [[String: Any]] {
        autoreleasepool { (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] ?? [] }
    }

    /// Query filters on `date`: from (inclusive) and to (inclusive)
    static func from(_ ms: Double) -> String { "date%3E=\(iso(ms))" }
    static func to(_ ms: Double) -> String { "date%3C=\(iso(ms))" }

    // MARK: Times

    /// "2026-12-06T13:10:00.236000+00:00" (or with no fraction, or Z) → epoch ms. Hand-rolled:
    /// the car tables have hundreds of thousands of these.
    static func ms(_ text: String) -> Double? {
        var s = text
        return s.withUTF8 { b -> Double? in
            guard b.count >= 19 else { return nil }
            func num(_ i: Int, _ n: Int) -> Int? {
                guard i + n <= b.count else { return nil }
                var v = 0
                for k in i..<(i + n) {
                    let c = Int(b[k]) - 48
                    guard c >= 0 && c <= 9 else { return nil }
                    v = v * 10 + c
                }
                return v
            }
            guard let y = num(0, 4), let mo = num(5, 2), let d = num(8, 2),
                  let h = num(11, 2), let mi = num(14, 2), let se = num(17, 2) else { return nil }
            var i = 19
            var frac = 0.0
            if i < b.count && b[i] == UInt8(ascii: ".") {
                i += 1
                var scale = 100.0
                while i < b.count, b[i] >= 48, b[i] <= 57 {
                    frac += Double(b[i] - 48) * scale
                    scale /= 10
                    i += 1
                }
            }
            var offset = 0
            if i < b.count, b[i] == UInt8(ascii: "+") || b[i] == UInt8(ascii: "-"), let oh = num(i + 1, 2), let om = num(i + 4, 2) {
                offset = (b[i] == UInt8(ascii: "-") ? -1 : 1) * (oh * 3600 + om * 60)
            }
            let secs = days(y, mo, d) * 86400 + h * 3600 + mi * 60 + se - offset
            return Double(secs) * 1000 + frac
        }
    }

    /// Days since 1970-01-01 for a civil date
    private static func days(_ y0: Int, _ m: Int, _ d: Int) -> Int {
        let y = m <= 2 ? y0 - 1 : y0
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let doy = (153 * (m + (m > 2 ? -3 : 9)) + 2) / 5 + d - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        return era * 146_097 + doe - 719_468
    }

    private static let isoFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss.SSS"
        return f
    }()

    private static let isoLock = NSLock()

    /// Epoch ms → "2026-12-06T13:10:00.236" (UTC), the form F1's own topics use
    static func iso(_ ms: Double) -> String {
        isoLock.lock()
        defer { isoLock.unlock() }
        return isoFormatter.string(from: Date(timeIntervalSince1970: ms / 1000))
    }
}

/// Paces requests to OpenF1's free limits (3 a second, 30 a minute, with a margin) and keeps a
/// few in flight at most. Waiters are served in order.
actor Limiter {
    private let perSecond = 3
    private let perMinute = 27
    private let maxInFlight = 4
    private var starts: [Double] = []
    private var inFlight = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []

    private var now: Double { ProcessInfo.processInfo.systemUptime }

    func acquire() async {
        if inFlight < maxInFlight {
            inFlight += 1
        } else {
            // release() hands its slot straight over
            await withCheckedContinuation { waiters.append($0) }
        }
        while true {
            // Cancelled (the replay closed): go now, the request fails at once and releases
            if Task.isCancelled { return }
            let t = now
            starts.removeAll { t - $0 >= 60 }
            let recent = starts.filter { t - $0 < 1 }
            if starts.count < perMinute && recent.count < perSecond {
                starts.append(t)
                return
            }
            let wait = starts.count >= perMinute ? 60 - (t - starts[0]) : 1 - (t - recent[0])
            try? await Task.sleep(for: .seconds(max(0.05, wait)))
        }
    }

    func release() {
        if waiters.isEmpty {
            inFlight -= 1
        } else {
            waiters.removeFirst().resume()
        }
    }
}

/// OpenF1 answers for finished sessions, compressed in the app's Caches folder. Kept under
/// `limit` by dropping the least recently read.
actor DiskCache {
    static let shared = DiskCache()
    private let folder: URL?
    private let limit = 600 << 20 // bytes
    private var pruned = false

    init() {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
        folder = caches?.appendingPathComponent("com.marcuslai.PitWall/openf1", isDirectory: true)
        if let folder { try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
    }

    private func file(_ key: String) -> URL? {
        let name = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        return folder?.appendingPathComponent(name)
    }

    func read(_ key: String) -> Data? {
        guard let url = file(key), let packed = try? Data(contentsOf: url),
              let data = try? (packed as NSData).decompressed(using: .lzfse) as Data
        else { return nil }
        // Mark it as recently used
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
        return data
    }

    func write(_ key: String, _ data: Data) {
        guard let url = file(key), let packed = try? (data as NSData).compressed(using: .lzfse) as Data else { return }
        try? packed.write(to: url, options: .atomic)
        if !pruned {
            pruned = true
            prune()
        }
    }

    /// Drop the least recently used answers until the folder is under the limit
    private func prune() {
        guard let folder else { return }
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey]
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys)) ?? []
        var entries = files.compactMap { url -> (URL, Date, Int)? in
            guard let v = try? url.resourceValues(forKeys: Set(keys)) else { return nil }
            return (url, v.contentModificationDate ?? .distantPast, v.fileSize ?? 0)
        }
        var total = entries.reduce(0) { $0 + $1.2 }
        guard total > limit else { return }
        entries.sort { $0.1 < $1.1 }
        for (url, _, size) in entries where total > limit {
            try? FileManager.default.removeItem(at: url)
            total -= size
        }
    }
}
