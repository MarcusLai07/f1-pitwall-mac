import Foundation

// Tyre sets across the weekend. The feed only reports the session being watched, so the new sets
// each driver fitted in the meeting's earlier sessions are counted from elsewhere and added to the
// live session's: from F1's archive when signed in to F1 TV (as the extension does), else from
// OpenF1's stints. A port of src/drawer/weekendTyres.ts.

/// New sets fitted, by compound ("SOFT": 4)
typealias BriefCompoundCount = [String: Int]

/// The meeting's earlier sessions, counted
struct BriefEarlierSets: Equatable, Sendable {
    /// Racing number → new sets per compound
    var counts: [String: BriefCompoundCount] = [:]
    /// Sessions that wouldn't load (so usage may be undercounted)
    var skipped = 0
    /// The meeting was found, so `counts` spans the weekend's earlier sessions
    var ok = false
    /// Where they came from, for the notes: "F1's archive" or "OpenF1"
    var source = "OpenF1"
}

enum BriefWeekendTyres {
    static let compounds = ["SOFT", "MEDIUM", "HARD", "INTERMEDIATE", "WET"]

    /// The new sets in the live session, from TimingAppData as the tower shows it
    static func current(_ timingApp: JSON?) -> [String: BriefCompoundCount] {
        var out: [String: BriefCompoundCount] = [:]
        for (num, line) in timingApp?["Lines"]?.object ?? [:] {
            for stint in line["Stints"]?.list ?? [] where stint["New"]?.string == "true" {
                guard let c = stint["Compound"]?.string, compounds.contains(c) else { continue }
                out[num, default: [:]][c, default: 0] += 1
            }
        }
        return out
    }

    /// New sets per driver across `sessions` (the meeting's sessions before the one watched).
    /// Signed in, each comes from F1's archive; refused there, or not signed in, from OpenF1.
    static func earlier(_ sessions: [SessionRef], year: Int, token: String?) async -> BriefEarlierSets {
        var result = BriefEarlierSets(ok: true, source: token == nil ? "OpenF1" : "F1's archive")
        guard !sessions.isEmpty else { return result }
        var paths: [Int: String] = [:]
        if let token, let index = try? await Archive.yearIndex(year, token: token) {
            for m in index["Meetings"] as? [[String: Any]] ?? [] {
                for s in m["Sessions"] as? [[String: Any]] ?? [] {
                    if let k = (s["Key"] as? NSNumber)?.intValue, let p = s["Path"] as? String { paths[k] = p }
                }
            }
        }
        // One at a time: OpenF1's limit is shared with everything else loading
        for s in sessions {
            if Task.isCancelled { break }
            var counts: [String: BriefCompoundCount]?
            if let token, let path = s.path ?? paths[s.key] { counts = await archive(s, path: path, token: token) }
            if counts == nil { counts = await openF1(s) }
            guard let counts else {
                result.skipped += 1
                continue
            }
            for (num, cc) in counts {
                for (c, n) in cc { result.counts[num, default: [:]][c, default: 0] += n }
            }
        }
        return result
    }

    /// A session that's over and settled: its counts won't change, so they're kept
    private static func settled(_ s: SessionRef) -> Bool {
        s.end.map { OpenF1.isSettled(end: $0.timeIntervalSince1970 * 1000) } ?? false
    }

    /// OpenF1's stints: a set is new when it had no laps on it at the start of the stint (the same
    /// rule the replay's tower uses, OpenF1Timing)
    private static func openF1(_ s: SessionRef) async -> [String: BriefCompoundCount]? {
        guard let data = try? await OpenF1.get("stints", session: s.key, keep: settled(s)) else { return nil }
        var out: [String: BriefCompoundCount] = [:]
        for r in OpenF1.rows(data) {
            guard let num = (r["driver_number"] as? NSNumber)?.intValue, (r["tyre_age_at_start"] as? NSNumber)?.intValue == 0,
                  let c = r["compound"] as? String, compounds.contains(c) else { continue }
            out[String(num), default: [:]][c, default: 0] += 1
        }
        return out
    }

    /// F1's archive: the session's TimingAppData, merged to its final state, new sets counted
    private static func archive(_ s: SessionRef, path: String, token: String) async -> [String: BriefCompoundCount]? {
        let key = "tyres:archive:\(path)"
        if let kept = await BriefCache.shared.stored(key, maxAge: 30 * 86400),
           let counts = try? JSONDecoder().decode([String: BriefCompoundCount].self, from: kept) { return counts }
        let url = Archive.folder(path).appendingPathComponent("TimingAppData.jsonStream")
        let data: Data?
        do {
            data = try await Archive.fetch(url, token: token)
        } catch {
            return nil
        }
        // Not in the archive: nothing was run
        guard let data else { return [:] }
        var state: JSON?
        Decode.streamLines(data) { _, range in
            guard let patch = try? JSON.parse(data.subdata(in: range)) else { return }
            state = JSON.merge(state, patch)
        }
        let counts = current(state)
        if settled(s), let encoded = try? JSONEncoder().encode(counts) { await BriefCache.shared.store(key, encoded) }
        return counts
    }
}
