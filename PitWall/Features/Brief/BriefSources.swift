import Foundation

// The rest of the brief's data: the race-day forecast (Open-Meteo), the likely strategy and the
// championship standings (Jolpica, the Ergast continuation) and the circuit guide (the bundled
// circuit files). A port of src/drawer/raceWeather.ts and the parts of
// src/sessions/championship.ts the brief uses. Everything here runs off the main actor.

/// Where a race is: coordinates for the forecast and Jolpica's circuit id for pit-stop history.
/// Keyed by city, since the schedule's ids and the circuit ids don't line up. Circuits don't move.
struct BriefPlace: Equatable, Sendable {
    var lat: Double
    var lon: Double
    var jolpica: String

    private static let table: [(String, BriefPlace)] = [
        ("melbourne", .init(lat: -37.8497, lon: 144.968, jolpica: "albert_park")),
        ("shanghai", .init(lat: 31.3389, lon: 121.22, jolpica: "shanghai")),
        ("suzuka", .init(lat: 34.8431, lon: 136.541, jolpica: "suzuka")),
        ("miami", .init(lat: 25.9581, lon: -80.2389, jolpica: "miami")),
        ("montreal", .init(lat: 45.5, lon: -73.5228, jolpica: "villeneuve")),
        ("monte carlo", .init(lat: 43.7347, lon: 7.42056, jolpica: "monaco")),
        ("monaco", .init(lat: 43.7347, lon: 7.42056, jolpica: "monaco")),
        ("barcelona", .init(lat: 41.57, lon: 2.26111, jolpica: "catalunya")),
        ("spielberg", .init(lat: 47.2197, lon: 14.7647, jolpica: "red_bull_ring")),
        ("silverstone", .init(lat: 52.0786, lon: -1.01694, jolpica: "silverstone")),
        ("spa", .init(lat: 50.4372, lon: 5.97139, jolpica: "spa")),
        ("budapest", .init(lat: 47.5789, lon: 19.2486, jolpica: "hungaroring")),
        ("zandvoort", .init(lat: 52.3888, lon: 4.54092, jolpica: "zandvoort")),
        ("monza", .init(lat: 45.6156, lon: 9.28111, jolpica: "monza")),
        ("madrid", .init(lat: 40.46528, lon: -3.61528, jolpica: "madring")),
        ("baku", .init(lat: 40.3725, lon: 49.8533, jolpica: "baku")),
        ("kuala lumpur", .init(lat: 2.76083, lon: 101.738, jolpica: "sepang")),
        ("marina bay", .init(lat: 1.2914, lon: 103.864, jolpica: "marina_bay")),
        ("singapore", .init(lat: 1.2914, lon: 103.864, jolpica: "marina_bay")),
        ("austin", .init(lat: 30.1328, lon: -97.6411, jolpica: "americas")),
        ("mexico city", .init(lat: 19.4042, lon: -99.0907, jolpica: "rodriguez")),
        ("sao paulo", .init(lat: -23.7036, lon: -46.6997, jolpica: "interlagos")),
        ("las vegas", .init(lat: 36.1147, lon: -115.173, jolpica: "vegas")),
        ("lusail", .init(lat: 25.49, lon: 51.4542, jolpica: "losail")),
        ("abu dhabi", .init(lat: 24.4672, lon: 54.6031, jolpica: "yas_marina")),
        // OpenF1 calls Abu Dhabi's location Yas Marina
        ("yas marina", .init(lat: 24.4672, lon: 54.6031, jolpica: "yas_marina")),
    ]

    /// The first of `names` (location first) that holds a known city
    static func find(_ names: [String]) -> BriefPlace? {
        for name in names.map(BriefMatch.norm) where !name.isEmpty {
            if let hit = table.first(where: { name == $0.0 || name.contains($0.0) }) { return hit.1 }
        }
        return nil
    }
}

private extension Data {
    var json: JSON? { try? JSON.parse(self) }
}

// MARK: - Weather

struct BriefRaceWeather: Equatable, Sendable {
    var temp: Int // °C at the race hour
    var rain: Int // precipitation probability %, the worst over the race
    var wind: Int // km/h
    var dry: Bool
}

enum BriefWeather {
    /// The forecast for a race: the hour nearest its start, and the worst rain chance across it.
    /// Nil when the race is beyond the forecast (more than two weeks out) or too long ago.
    static func load(_ place: BriefPlace, start: Double) async -> BriefRaceWeather? {
        let now = Date().timeIntervalSince1970 * 1000
        // A replay of a race that's been run: the forecast keeps the last three months
        let pastDays = start < now ? min(92, Int(((now - start) / 86_400_000).rounded(.up)) + 1) : 0
        var parts = URLComponents(string: "https://api.open-meteo.com/v1/forecast")!
        parts.queryItems = [
            .init(name: "latitude", value: String(place.lat)),
            .init(name: "longitude", value: String(place.lon)),
            .init(name: "hourly", value: "temperature_2m,precipitation_probability,wind_speed_10m"),
            .init(name: "wind_speed_unit", value: "kmh"),
            .init(name: "forecast_days", value: "16"),
        ] + (pastDays > 0 ? [.init(name: "past_days", value: String(pastDays))] : [])
        guard let url = parts.url else { return nil }
        // A forecast moves on through the day; what happened doesn't
        let maxAge: TimeInterval = start < now - 86_400_000 ? 7 * 86400 : 3600
        guard let h = await BriefCache.shared.get(url, maxAge: maxAge)?.json?["hourly"] else { return nil }
        // Open-Meteo times are UTC wall time without a zone
        let times = h["time"]?.list.map { $0.string.flatMap { OpenF1.ms($0 + ":00") } ?? .nan } ?? []
        guard !times.isEmpty, let i = times.indices.min(by: { abs(times[$0] - start) < abs(times[$1] - start) }),
              abs(times[i] - start) <= 24 * 3_600_000 else { return nil }
        let temps = h["temperature_2m"]?.list ?? [], rains = h["precipitation_probability"]?.list ?? [], winds = h["wind_speed_10m"]?.list ?? []
        // Worst rain chance over the ~2 hours of running
        let rain = (0...2).map { i + $0 < rains.count ? rains[i + $0].double ?? 0 : 0 }.max() ?? 0
        guard i < temps.count, let temp = temps[i].double else { return nil }
        let wind = i < winds.count ? winds[i].double ?? 0 : 0
        return BriefRaceWeather(temp: Int(temp.rounded()), rain: Int(rain), wind: Int(wind.rounded()), dry: rain < 40)
    }
}

// MARK: - Jolpica

enum BriefJolpica {
    static let base = "https://api.jolpi.ca/ergast/f1/"

    static func get(_ path: String, maxAge: TimeInterval) async -> JSON? {
        guard let url = URL(string: base + path) else { return nil }
        return await BriefCache.shared.get(url, maxAge: maxAge)?.json
    }

    /// "2026-12-06" and "13:00:00Z" → epoch ms (noon if there's no time)
    static func raceTime(_ race: JSON) -> Double? {
        guard let date = race["date"]?.string else { return nil }
        return OpenF1.ms(date + "T" + (race["time"]?.string ?? "12:00:00Z"))
    }
}

struct BriefRaceStrategy: Equatable, Sendable {
    var season: Int // the season the history is from
    var stops: [(count: Int, drivers: Int)] // by stop count, fewest first
    var typical: Int // the most common stop count
    var pitSeconds: Int? // median pit-lane time per stop in that race

    /// "11 ran 1 · 9 ran 2"
    var summary: String { stops.map { "\($0.drivers) ran \($0.count)" }.joined(separator: " · ") }

    static func == (a: BriefRaceStrategy, b: BriefRaceStrategy) -> Bool {
        a.season == b.season && a.typical == b.typical && a.pitSeconds == b.pitSeconds && a.summary == b.summary
    }
}

enum BriefStrategy {
    /// The typical stop count at a circuit, from the last race there before `before` (epoch ms):
    /// this season's if it's been run, else last season's
    static func load(circuit: String, season: Int, before: Double) async -> BriefRaceStrategy? {
        for year in [season, season - 1] {
            guard let race = await BriefJolpica.get("\(year)/circuits/\(circuit)/results.json?limit=1", maxAge: 86400)?["MRData"]?["RaceTable"]?["Races"]?[0],
                  let round = race["round"]?.string, let at = BriefJolpica.raceTime(race), at < before
            else { continue }
            let pits = await BriefJolpica.get("\(year)/\(round)/pitstops.json?limit=100", maxAge: 30 * 86400)?["MRData"]?["RaceTable"]?["Races"]?[0]?["PitStops"]?.list ?? []
            guard !pits.isEmpty else { continue }
            var perDriver: [String: Int] = [:]
            for p in pits { perDriver[p["driverId"]?.string ?? "", default: 0] += 1 }
            var byCount: [Int: Int] = [:]
            for n in perDriver.values { byCount[n, default: 0] += 1 }
            let stops = byCount.sorted { $0.key < $1.key }.map { (count: $0.key, drivers: $0.value) }
            let typical = stops.max { $0.drivers < $1.drivers }?.count ?? 1
            // The time lost in the pits: the median stop (robust to slow ones)
            let durations = pits.compactMap { $0["duration"]?.string.flatMap(duration) }.filter { $0 > 0 }.sorted()
            let pitSeconds = durations.isEmpty ? nil : Int(durations[durations.count / 2].rounded())
            return BriefRaceStrategy(season: year, stops: stops, typical: typical, pitSeconds: pitSeconds)
        }
        return nil
    }

    /// "23.763", or the rare "1:12.4", in seconds
    private static func duration(_ s: String) -> Double? {
        let parts = s.split(separator: ":")
        if parts.count == 2, let m = Double(parts[0]), let sec = Double(parts[1]) { return m * 60 + sec }
        return Double(s)
    }
}

// MARK: - What's at stake

struct BriefStanding: Equatable, Sendable {
    var position: Int
    var points: Double
    var label: String // the driver's code, or the team's name
}

/// One title race: the leader and how things stand with the points left
struct BriefTitleLine: Equatable, Sendable {
    var what: String // "drivers'"
    var leader: String
    var lead: Double
    var clinched: Bool
    var clinchable: Bool
    var stillIn: Int
    var remaining: Int
}

struct BriefStake: Equatable, Sendable {
    var lines: [BriefTitleLine]
    /// Points one driver can score this weekend
    var maxThisRound: Int
    var sprint: Bool
    /// No standings before this round: it's the season opener
    var firstRound = false
}

enum BriefStandings {
    private static let teamAliases = ["Red Bull": "Red Bull Racing", "RB F1 Team": "Racing Bulls", "Sauber": "Audi", "Kick Sauber": "Audi", "Alpine F1 Team": "Alpine", "Cadillac F1 Team": "Cadillac"]

    /// The standings after `round` of `season`, or the current ones (nil round), with the season
    /// they're for. Nil when there are none (the network failed, or nothing's been run yet).
    static func load(season: Int, round: Int?) async -> (season: Int, drivers: [BriefStanding], constructors: [BriefStanding])? {
        let path = round.map { "\(season)/\($0)/" } ?? "current/"
        // Current standings move on Sunday evening; an old round's are settled
        let maxAge: TimeInterval = round == nil ? 10 * 60 : 86400
        async let d = BriefJolpica.get(path + "driverStandings.json", maxAge: maxAge)
        async let c = BriefJolpica.get(path + "constructorStandings.json", maxAge: maxAge)
        guard let dl = await d?["MRData"]?["StandingsTable"]?["StandingsLists"]?[0],
              let cl = await c?["MRData"]?["StandingsTable"]?["StandingsLists"]?[0] else { return nil }
        let drivers = dl["DriverStandings"]?.list.map { s -> BriefStanding in
            let driver = s["Driver"]
            let code = driver?["code"]?.string ?? String((driver?["familyName"]?.string ?? "").prefix(3)).uppercased()
            return BriefStanding(position: s["position"]?.int ?? 0, points: s["points"]?.double ?? 0, label: code)
        } ?? []
        let constructors = cl["ConstructorStandings"]?.list.map { s -> BriefStanding in
            let name = s["Constructor"]?["name"]?.string ?? ""
            return BriefStanding(position: s["position"]?.int ?? 0, points: s["points"]?.double ?? 0, label: teamAliases[name] ?? name)
        } ?? []
        let of = await d?["MRData"]?["StandingsTable"]?["season"]?.int ?? dl["season"]?.int ?? season
        return drivers.isEmpty ? nil : (of, drivers, constructors)
    }

    /// The round a race was, from the season's calendar (matched on the race day)
    static func round(season: Int, raceStart: Double) async -> Int? {
        let races = await BriefJolpica.get("\(season)/races.json?limit=100", maxAge: 86400)?["MRData"]?["RaceTable"]?["Races"]?.list ?? []
        let hit = races.min { abs((BriefJolpica.raceTime($0) ?? .infinity) - raceStart) < abs((BriefJolpica.raceTime($1) ?? .infinity) - raceStart) }
        guard let hit, let at = BriefJolpica.raceTime(hit), abs(at - raceStart) < 2 * 86_400_000 else { return nil }
        return hit["round"]?.int
    }

    /// Who leads each title, and whether it can be settled this weekend. Simplified like the
    /// extension's: it uses the most points on offer and ignores count-back on wins.
    static func stake(drivers: [BriefStanding], constructors: [BriefStanding], races: Int, sprints: Int, sprint: Bool) -> BriefStake {
        let remaining = races * 25 + sprints * 8
        let maxThisRound = 25 + (sprint ? 8 : 0)
        func line(_ what: String, _ table: [BriefStanding]) -> BriefTitleLine? {
            guard table.count >= 2 else { return nil }
            let leader = table[0], second = table[1]
            let lead = leader.points - second.points
            return BriefTitleLine(
                what: what, leader: leader.label, lead: lead,
                clinched: leader.points > second.points + Double(remaining),
                // Winning the most this round while the rival scores nothing, the lead would be
                // more than the points still on offer afterwards
                clinchable: lead > Double(remaining - 2 * maxThisRound),
                stillIn: table.filter { $0.points + Double(remaining) >= leader.points }.count,
                remaining: remaining
            )
        }
        return BriefStake(lines: [line("drivers'", drivers), line("constructors'", constructors)].compactMap { $0 }, maxThisRound: maxThisRound, sprint: sprint)
    }
}

// MARK: - The circuit guide

struct BriefCircuitFacts: Equatable, Sendable {
    var length: Double?
    var turns: Int?
    var laps: Int?
    var raceDistance: Double?
    var drsZones: Int?
    var pitLoss: Double?
    var firstGP: Int?
    var lapRecord: String?
    var lapRecordBy: String?

    /// From the bundled circuit file (Resources/Circuits)
    static func load(_ id: String) -> BriefCircuitFacts? {
        guard let url = Circuits.baseURL?.appendingPathComponent("\(id).json"),
              let data = try? Data(contentsOf: url), let j = data.json else { return nil }
        let record = j["records"]?["lapRecord"]
        let by = [record?["driver"]?.string, record?["year"]?.string].compactMap { $0 }.joined(separator: " ")
        return BriefCircuitFacts(
            length: j["length"]?.double, turns: j["turns"]?.int, laps: j["laps"]?.int, raceDistance: j["raceDistance"]?.double,
            drsZones: j["drsZones"]?.list.count, pitLoss: j["pitLaneTimeLoss"]?.double, firstGP: j["firstGP"]?.int,
            lapRecord: record?["time"]?.string, lapRecordBy: by.isEmpty ? nil : by
        )
    }
}
