import Foundation

// Jolpica (api.jolpi.ca), the Ergast continuation: the championship standings and each driver's
// results this season. Answers are parsed down to what the panel shows and kept on disk in the
// app's Caches folder. A copy younger than its refresh time is used as is (Jolpica's own answers
// are cached for 10 minutes); an older one is fetched again, and kept as a fallback for up to a
// month when Jolpica can't be reached.

struct JolpicaError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

enum Jolpica {
    private static let base = "https://api.jolpi.ca/ergast/f1/"

    /// How long a copy of the standings is used before asking again (the extension's refresh)
    static let standingsMaxAge: TimeInterval = 10 * 60
    /// A driver's results: as fresh as the standings, or up to a day if they already include the
    /// standings' latest round (they only change after a race)
    static let resultsMaxAge: TimeInterval = 10 * 60
    static let resultsMaxAgeComplete: TimeInterval = 24 * 3600
    /// Kept copies older than this are neither used nor kept
    private static let keepFor: TimeInterval = 30 * 24 * 3600

    private static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 20
        c.urlCache = nil
        return URLSession(configuration: c)
    }()

    // MARK: What the panel asks for

    /// The current drivers' and constructors' standings
    static func standings() async throws -> Championship.Standings {
        try await cached("standings", fresh: { age, _ in age < standingsMaxAge }) {
            async let d = get("current/driverStandings.json", as: Envelope<DriverStandingsData>.self)
            async let c = get("current/constructorStandings.json", as: Envelope<ConstructorStandingsData>.self)
            let (dd, cc) = try await (d, c)
            return try parse(drivers: dd.MRData, constructors: cc.MRData)
        }
    }

    /// A driver's result in every round this season, newest last. `round` is the standings' latest.
    static func results(driver id: String, round: Int?) async throws -> [Championship.RaceResult] {
        let safe = String(id.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) || $0 == "_" || $0 == "-" })
        guard !safe.isEmpty else { throw JolpicaError("Unknown driver") }
        return try await cached("results-\(safe)", fresh: { age, kept in
            age < resultsMaxAge || (age < resultsMaxAgeComplete && (kept.last?.round ?? 0) >= (round ?? .max))
        }) {
            let data = try await get("current/drivers/\(safe)/results.json?limit=100", as: Envelope<ResultsData>.self)
            return parse(results: data.MRData)
        }
    }

    // MARK: Network

    private static func get<T: Decodable>(_ path: String, as: T.Type) async throws -> T {
        guard let url = URL(string: base + path) else { throw JolpicaError("Bad request") }
        let (data, response) = try await session.data(from: url)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw JolpicaError("Jolpica answered \(status)") }
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw JolpicaError("Jolpica sent something unexpected")
        }
    }

    // MARK: Parsing

    private static func parse(drivers: DriverStandingsData, constructors: ConstructorStandingsData) throws -> Championship.Standings {
        guard let dList = drivers.StandingsTable.StandingsLists.first,
              let cList = constructors.StandingsTable.StandingsLists.first
        else { throw JolpicaError("No standings yet") }
        let ds = dList.DriverStandings.enumerated().map { i, d -> Championship.DriverStanding in
            let team = Championship.teamName(d.Constructors.first?.name ?? "")
            return Championship.DriverStanding(
                position: d.position.flatMap { Int($0) } ?? i + 1,
                id: d.Driver.driverId,
                code: d.Driver.code ?? String(d.Driver.familyName.prefix(3)).uppercased(),
                number: d.Driver.permanentNumber.flatMap { Int($0) } ?? 0,
                name: "\(d.Driver.givenName) \(d.Driver.familyName)",
                team: team,
                color: Championship.teamColor(team),
                points: Double(d.points) ?? 0,
                wins: Int(d.wins) ?? 0
            )
        }
        let cs = cList.ConstructorStandings.enumerated().map { i, c -> Championship.ConstructorStanding in
            let name = Championship.teamName(c.Constructor.name)
            return Championship.ConstructorStanding(
                position: c.position.flatMap { Int($0) } ?? i + 1,
                name: name,
                color: Championship.teamColor(name),
                points: Double(c.points) ?? 0,
                wins: Int(c.wins) ?? 0
            )
        }
        return Championship.Standings(season: Int(dList.season) ?? 0, round: Int(dList.round) ?? 0, drivers: ds, constructors: cs)
    }

    private static func parse(results: ResultsData) -> [Championship.RaceResult] {
        results.RaceTable.Races.map { race in
            let r = race.Results.first
            let status = r?.status ?? ""
            let locality = race.Circuit?.Location?.locality ?? ""
            let name = locality.isEmpty
                ? (race.raceName.hasSuffix(" Grand Prix") ? String(race.raceName.dropLast(11)) : race.raceName)
                : locality
            // positionText is the classification ("R" retired, "D" disqualified…); without it,
            // the status says whether the car was running at the end
            let classified = r?.positionText.map { Int($0) != nil } ?? finished(status)
            return Championship.RaceResult(
                round: Int(race.round) ?? 0,
                name: name,
                position: r.flatMap { Int($0.position) },
                grid: r.flatMap { Int($0.grid) } ?? 0,
                points: r.flatMap { Double($0.points) } ?? 0,
                status: status,
                dnf: r == nil || !classified
            )
        }
        .sorted { $0.round < $1.round }
    }

    /// "Finished", "+1 Lap", "Lapped" (Jolpica's newer wording) are classified finishes
    private static func finished(_ status: String) -> Bool {
        if status.hasPrefix("Finished") || status.hasPrefix("Lapped") { return true }
        return status.range(of: #"^\+\d+ Lap"#, options: .regularExpression) != nil
    }

    // MARK: The copies on disk

    private struct Kept<T: Codable>: Codable {
        var savedAt: Date
        var value: T
    }

    /// A kept copy if `fresh` says it's young enough; otherwise fetched and kept. If fetching fails,
    /// the kept copy (up to a month old) stands in.
    private static func cached<T: Codable>(_ key: String, fresh: (TimeInterval, T) -> Bool, fetch: () async throws -> T) async throws -> T {
        let kept: Kept<T>? = read(key)
        if let kept, fresh(Date().timeIntervalSince(kept.savedAt), kept.value) { return kept.value }
        do {
            let value = try await fetch()
            write(key, Kept(savedAt: Date(), value: value))
            return value
        } catch {
            if let kept, Date().timeIntervalSince(kept.savedAt) < keepFor { return kept.value }
            throw error
        }
    }

    private static let folder: URL? = {
        guard let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        let folder = caches.appendingPathComponent("com.marcuslai.PitWall/jolpica", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // Drop copies too old to use (one per driver, so they'd pile up over the seasons)
        let keys: Set<URLResourceKey> = [.contentModificationDateKey]
        for url in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys))) ?? [] {
            let modified = (try? url.resourceValues(forKeys: keys))?.contentModificationDate ?? .distantPast
            if Date().timeIntervalSince(modified) > keepFor { try? FileManager.default.removeItem(at: url) }
        }
        return folder
    }()

    private static func read<T: Codable>(_ key: String) -> Kept<T>? {
        guard let url = folder?.appendingPathComponent("\(key).json"), let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(Kept<T>.self, from: data)
    }

    private static func write<T: Codable>(_ key: String, _ kept: Kept<T>) {
        guard let url = folder?.appendingPathComponent("\(key).json"), let data = try? JSONEncoder().encode(kept) else { return }
        try? data.write(to: url, options: .atomic)
    }
}

// MARK: Jolpica's JSON (only the fields used)

private struct Envelope<T: Decodable>: Decodable {
    let MRData: T
}

private struct JolpicaDriver: Decodable {
    let driverId: String
    let code: String?
    let permanentNumber: String?
    let givenName: String
    let familyName: String
}

private struct JolpicaName: Decodable {
    let name: String
}

private struct DriverStandingsData: Decodable {
    struct Table: Decodable { let StandingsLists: [List] }
    struct List: Decodable {
        let season: String
        let round: String
        let DriverStandings: [Row]
    }
    struct Row: Decodable {
        let position: String?
        let points: String
        let wins: String
        let Driver: JolpicaDriver
        let Constructors: [JolpicaName]
    }
    let StandingsTable: Table
}

private struct ConstructorStandingsData: Decodable {
    struct Table: Decodable { let StandingsLists: [List] }
    struct List: Decodable { let ConstructorStandings: [Row] }
    struct Row: Decodable {
        let position: String?
        let points: String
        let wins: String
        let Constructor: JolpicaName
    }
    let StandingsTable: Table
}

private struct ResultsData: Decodable {
    struct Table: Decodable { let Races: [Race] }
    struct Race: Decodable {
        let round: String
        let raceName: String
        let Circuit: CircuitInfo?
        let Results: [Result]
    }
    struct CircuitInfo: Decodable { let Location: Place? }
    struct Place: Decodable { let locality: String? }
    struct Result: Decodable {
        let position: String
        let positionText: String?
        let grid: String
        let points: String
        let status: String
    }
    let RaceTable: Table
}
