import CryptoKit
import Foundation

/// The race brief's network answers (the FIA weekend data, Pirelli nominations, Open-Meteo
/// forecasts, Jolpica history and standings), kept in the app's Caches folder with an age limit,
/// the way the extension keeps its copies in chrome.storage (src/lib/storage.ts). A copy younger
/// than its limit is read back without asking the network; an older one stands in when the network
/// fails. Small values worked out from big downloads (a session's tyre sets) are kept here too.
actor BriefCache {
    static let shared = BriefCache()

    private let folder: URL?
    private var inFlight: [String: Task<Data?, Never>] = [:]
    private var pruned = false

    private static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 20
        c.urlCache = nil
        return URLSession(configuration: c)
    }()

    init() {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
        folder = caches?.appendingPathComponent("com.marcuslai.PitWall/brief", isDirectory: true)
        if let folder { try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
    }

    /// The JSON at `url`: kept on disk if younger than `maxAge` seconds, else fetched (and kept),
    /// else the older copy if there is one.
    func get(_ url: URL, maxAge: TimeInterval) async -> Data? {
        let key = url.absoluteString
        if let kept = stored(key, maxAge: maxAge) { return kept }
        if let running = inFlight[key] { return await running.value }
        let task = Task.detached(priority: .utility) { await Self.download(url) }
        inFlight[key] = task
        let fresh = await task.value
        inFlight[key] = nil
        if let fresh {
            store(key, fresh)
            return fresh
        }
        return stored(key, maxAge: .infinity)
    }

    /// A value kept under `key`, if younger than `maxAge` seconds
    func stored(_ key: String, maxAge: TimeInterval) -> Data? {
        guard let url = file(key),
              let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate,
              Date().timeIntervalSince(modified) < maxAge
        else { return nil }
        return try? Data(contentsOf: url)
    }

    func store(_ key: String, _ data: Data) {
        guard let url = file(key) else { return }
        try? data.write(to: url, options: .atomic)
        if !pruned {
            pruned = true
            prune()
        }
    }

    private func file(_ key: String) -> URL? {
        let name = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        return folder?.appendingPathComponent(name + ".json")
    }

    /// Only answers that are JSON are kept: a captive portal's page must not stand in for a day
    private static func download(_ url: URL) async -> Data? {
        guard let (data, res) = try? await session.data(from: url),
              (res as? HTTPURLResponse)?.statusCode == 200,
              (try? JSONSerialization.jsonObject(with: data)) != nil
        else { return nil }
        return data
    }

    /// Nothing here is worth keeping after a month
    private func prune() {
        guard let folder,
              let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])
        else { return }
        let cutoff = Date().addingTimeInterval(-30 * 86400)
        for url in files {
            let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            if modified < cutoff { try? FileManager.default.removeItem(at: url) }
        }
    }
}
