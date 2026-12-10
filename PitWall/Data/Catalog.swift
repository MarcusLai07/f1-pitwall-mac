import Foundation

// The season's schedule: from OpenF1 (past, live and upcoming), or F1's archive index while
// OpenF1 is closed (it refuses free requests while a session is live). Both use F1's meeting and
// session keys. A port of src/sessions/catalog.ts.

enum SessionPhase: Sendable { case upcoming, live, past }

extension SessionRef {
    /// Sessions often run past their scheduled end (red flags, delays)
    static let liveGrace: TimeInterval = 45 * 60

    func phase(now: Date = Date()) -> SessionPhase {
        guard let start else { return .past }
        if now < start { return .upcoming }
        if now <= (end ?? start).addingTimeInterval(Self.liveGrace) { return .live }
        return .past
    }
}

enum CatalogSource: Sendable { case openF1, saved, archive }

enum Catalog {
    private static let openF1 = "https://api.openf1.org/v1"

    private static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 20
        c.urlCache = nil
        return URLSession(configuration: c)
    }()

    /// The season's meetings with their sessions, earliest first
    static func meetings(year: Int, account: F1Account) async throws -> [Meeting] {
        try await season(year: year, account: account).meetings
    }

    /// The season, and where it came from: OpenF1, the copy saved last time, or F1's archive
    /// (past sessions only, and only signed in to F1 TV)
    static func season(year: Int, account: F1Account) async throws -> (meetings: [Meeting], source: CatalogSource) {
        do {
            async let m = fetch("\(openF1)/meetings?year=\(year)")
            async let s = fetch("\(openF1)/sessions?year=\(year)")
            let (md, sd) = try await (m, s)
            let meetings = try fromOpenF1(year: year, meetings: md, sessions: sd)
            save(year: year, meetings: md, sessions: sd)
            return (meetings, .openF1)
        } catch {
            let openF1Error = error
            if let saved = loadSaved(year: year), let meetings = try? fromOpenF1(year: year, meetings: saved.0, sessions: saved.1), !meetings.isEmpty {
                return (meetings, .saved)
            }
            if let token = await account.validToken {
                do {
                    if let index = try await Archive.yearIndex(year, token: token) {
                        let meetings = fromArchive(year: year, index: index)
                        if !meetings.isEmpty { return (meetings, .archive) }
                    }
                } catch ArchiveError.auth {
                    await account.reportRefused(token)
                    throw LoginError("\(openF1Error.localizedDescription), and F1's archive refused your F1 TV sign-in")
                } catch {}
            }
            throw openF1Error
        }
    }

    /// The archive folder of a session the schedule came without one for (OpenF1's)
    static func archivePath(for s: SessionRef, token: String?) async throws -> String? {
        if let path = s.path { return path }
        let year = s.start.map { Calendar.utc.component(.year, from: $0) } ?? s.year
        return try await Archive.path(year: year, sessionKey: s.key, token: token)
    }

    private static func fetch(_ url: String) async throws -> Data {
        let (data, res) = try await session.data(from: URL(string: url)!)
        let status = (res as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            let detail = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["detail"].map { "\($0)" } ?? ""
            throw LoginError(detail.range(of: "live", options: .caseInsensitive) != nil
                ? "OpenF1 is closed to free users while a session is live"
                : "OpenF1 answered \(status)")
        }
        return data
    }

    // MARK: OpenF1

    private static func fromOpenF1(year: Int, meetings md: Data, sessions sd: Data) throws -> [Meeting] {
        guard let ms = try JSONSerialization.jsonObject(with: md) as? [[String: Any]],
              let ss = try JSONSerialization.jsonObject(with: sd) as? [[String: Any]]
        else { throw LoginError("OpenF1 sent something unexpected") }
        let byMeeting = Dictionary(grouping: ss) { ($0["meeting_key"] as? NSNumber)?.intValue ?? -1 }
        return ms.compactMap { m -> Meeting? in
            guard let key = (m["meeting_key"] as? NSNumber)?.intValue else { return nil }
            let name = m["meeting_name"] as? String ?? ""
            if name.range(of: "testing", options: .caseInsensitive) != nil { return nil }
            if (m["is_cancelled"] as? NSNumber)?.boolValue == true { return nil }
            let location = m["location"] as? String ?? ""
            let country = m["country_name"] as? String
            let code = m["country_code"] as? String
            let circuit = m["circuit_short_name"] as? String
            let sessions = (byMeeting[key] ?? []).compactMap { s -> SessionRef? in
                guard let sk = (s["session_key"] as? NSNumber)?.intValue else { return nil }
                if (s["is_cancelled"] as? NSNumber)?.boolValue == true { return nil }
                return SessionRef(
                    key: sk, year: year,
                    name: s["session_name"] as? String ?? "",
                    type: s["session_type"] as? String ?? "",
                    meetingKey: key, meetingName: name, location: location,
                    countryName: country, countryCode: code, circuitShortName: circuit,
                    path: nil,
                    start: date(s["date_start"] as? String),
                    end: date(s["date_end"] as? String),
                    gmtOffset: s["gmt_offset"] as? String
                )
            }
            .sorted { ($0.start ?? .distantPast) < ($1.start ?? .distantPast) }
            guard !sessions.isEmpty else { return nil }
            return Meeting(key: key, name: name, location: location, countryName: country, countryCode: code, circuitShortName: circuit, sessions: sessions)
        }
        .sorted { ($0.start ?? .distantPast) < ($1.start ?? .distantPast) }
    }

    private static let isoFrac: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private static let iso = ISO8601DateFormatter()

    private static func date(_ s: String?) -> Date? {
        guard let s else { return nil }
        return iso.date(from: s) ?? isoFrac.date(from: s)
    }

    // MARK: F1's archive index

    static func fromArchive(year: Int, index: [String: Any]) -> [Meeting] {
        let meetings = index["Meetings"] as? [[String: Any]] ?? []
        return meetings.compactMap { m -> Meeting? in
            guard let key = (m["Key"] as? NSNumber)?.intValue else { return nil }
            let name = m["Name"] as? String ?? ""
            if name.range(of: "testing", options: .caseInsensitive) != nil { return nil }
            let location = m["Location"] as? String ?? ""
            let country = m["Country"] as? [String: Any]
            let circuit = (m["Circuit"] as? [String: Any])?["ShortName"] as? String ?? location
            let sessions = (m["Sessions"] as? [[String: Any]] ?? []).compactMap { s -> SessionRef? in
                guard let sk = (s["Key"] as? NSNumber)?.intValue, sk > 0 else { return nil }
                let offset = Decode.gmtOffset(s["GmtOffset"] as? String)
                // StartDate and EndDate are the circuit's local time
                let start = (s["StartDate"] as? String).flatMap(Decode.utc).map { Date(timeIntervalSince1970: ($0 - offset) / 1000) }
                let end = (s["EndDate"] as? String).flatMap(Decode.utc).map { Date(timeIntervalSince1970: ($0 - offset) / 1000) }
                return SessionRef(
                    key: sk, year: year,
                    name: s["Name"] as? String ?? "",
                    type: s["Type"] as? String ?? "",
                    meetingKey: key, meetingName: name, location: location,
                    countryName: country?["Name"] as? String, countryCode: country?["Code"] as? String,
                    circuitShortName: circuit,
                    path: s["Path"] as? String,
                    start: start, end: end,
                    gmtOffset: s["GmtOffset"] as? String
                )
            }
            .sorted { ($0.start ?? .distantPast) < ($1.start ?? .distantPast) }
            guard !sessions.isEmpty else { return nil }
            return Meeting(key: key, name: name, location: location, countryName: country?["Name"] as? String, countryCode: country?["Code"] as? String, circuitShortName: circuit, sessions: sessions)
        }
        .sorted { ($0.start ?? .distantPast) < ($1.start ?? .distantPast) }
    }

    // MARK: The copy saved last time

    private static func cacheURL(_ year: Int, _ kind: String) -> URL? {
        guard let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        let folder = dir.appendingPathComponent("com.marcuslai.PitWall/schedule", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent("\(year)-\(kind).json")
    }

    private static func save(year: Int, meetings: Data, sessions: Data) {
        if let u = cacheURL(year, "meetings") { try? meetings.write(to: u, options: .atomic) }
        if let u = cacheURL(year, "sessions") { try? sessions.write(to: u, options: .atomic) }
    }

    private static func loadSaved(year: Int) -> (Data, Data)? {
        guard let mu = cacheURL(year, "meetings"), let su = cacheURL(year, "sessions"),
              let m = try? Data(contentsOf: mu), let s = try? Data(contentsOf: su) else { return nil }
        return (m, s)
    }
}

extension Calendar {
    static let utc: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()
}
