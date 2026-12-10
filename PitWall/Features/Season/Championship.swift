import Foundation
import Observation

// Championship standings and the title race, for the Championship panel. Standings and each
// driver's results come from Jolpica (Jolpica.swift). The 2026 teams (colours, engines, bases,
// drivers) are built in, so the Teams tab works with no session. Who can still win is worked out
// from the standings and the races left in the season's schedule. A port of
// src/sessions/championship.ts.

@MainActor
@Observable
final class Championship {
    static let shared = Championship()

    // MARK: Teams

    struct Team: Identifiable, Equatable, Sendable {
        var name: String
        var color: String // hex, no '#'
        var engine: String
        var base: String
        var drivers: [String] // TLAs
        var id: String { name }
    }

    /// 2026 constructors and their colours. The roster is fixed; points come from Jolpica.
    nonisolated static let teams2026: [Team] = [
        Team(name: "McLaren", color: "FF8000", engine: "Mercedes", base: "Woking, UK", drivers: ["NOR", "PIA"]),
        Team(name: "Ferrari", color: "E8002D", engine: "Ferrari", base: "Maranello, Italy", drivers: ["LEC", "HAM"]),
        Team(name: "Red Bull Racing", color: "3671C6", engine: "Red Bull Ford", base: "Milton Keynes, UK", drivers: ["VER", "HAD"]),
        Team(name: "Mercedes", color: "27F4D2", engine: "Mercedes", base: "Brackley, UK", drivers: ["RUS", "ANT"]),
        Team(name: "Aston Martin", color: "229971", engine: "Honda", base: "Silverstone, UK", drivers: ["ALO", "STR"]),
        Team(name: "Alpine", color: "00A1E8", engine: "Mercedes", base: "Enstone, UK", drivers: ["GAS", "COL"]),
        Team(name: "Williams", color: "1868DB", engine: "Mercedes", base: "Grove, UK", drivers: ["ALB", "SAI"]),
        Team(name: "Racing Bulls", color: "6692FF", engine: "Red Bull Ford", base: "Faenza, Italy", drivers: ["LAW", "LIN"]),
        Team(name: "Audi", color: "F50537", engine: "Audi", base: "Hinwil, Switzerland", drivers: ["HUL", "BOR"]),
        Team(name: "Haas F1 Team", color: "B6BABD", engine: "Ferrari", base: "Kannapolis, USA", drivers: ["OCO", "BEA"]),
        Team(name: "Cadillac", color: "1C1C1C", engine: "Ferrari", base: "Indianapolis, USA", drivers: ["PER", "BOT"]),
    ]

    /// Jolpica's constructor names → ours (it uses older or short names)
    private nonisolated static let aliases: [String: String] = [
        "Red Bull": "Red Bull Racing",
        "RB F1 Team": "Racing Bulls",
        "Sauber": "Audi",
        "Kick Sauber": "Audi",
        "Alpine F1 Team": "Alpine",
        "Cadillac F1 Team": "Cadillac",
    ]

    nonisolated static func teamName(_ jolpica: String) -> String { aliases[jolpica] ?? jolpica }

    nonisolated static func team(named name: String) -> Team? {
        let ours = teamName(name)
        return teams2026.first { $0.name == ours }
    }

    nonisolated static func teamColor(_ name: String) -> String { team(named: name)?.color ?? "808080" }

    // MARK: Standings

    struct DriverStanding: Identifiable, Equatable, Codable, Sendable {
        var position: Int
        var id: String // Jolpica's driverId, for the per-race results
        var code: String
        var number: Int
        var name: String
        var team: String
        var color: String
        var points: Double
        var wins: Int
    }

    struct ConstructorStanding: Identifiable, Equatable, Codable, Sendable {
        var position: Int
        var name: String
        var color: String
        var points: Double
        var wins: Int
        var id: String { name }
    }

    struct Standings: Equatable, Codable, Sendable {
        var season: Int
        var round: Int
        var drivers: [DriverStanding]
        var constructors: [ConstructorStanding]
    }

    struct RaceResult: Identifiable, Equatable, Codable, Sendable {
        var round: Int
        var name: String // "Singapore"
        var position: Int? // finishing position, nil with no result
        var grid: Int
        var points: Double
        var status: String // "Finished", "Lapped", "Retired"…
        var dnf: Bool
        var id: Int { round }
    }

    enum Entry: Equatable {
        case loading
        case failed(String)
        case loaded(Standings)
    }

    enum Results: Equatable {
        case loading
        case failed
        case loaded([RaceResult])
    }

    private(set) var entry: Entry?
    /// Per-race results of the drivers opened in the panel, by driverId
    private(set) var results: [String: Results] = [:]

    var standings: Standings? {
        if case .loaded(let s) = entry { return s }
        return nil
    }

    @ObservationIgnored private var loadedAt: Date?
    @ObservationIgnored private var resultsAt: [String: Date] = [:]

    /// Loads the standings unless a fresh copy is in hand (or loading)
    func ensure() {
        if entry == .loading { return }
        if standings != nil, let loadedAt, Date().timeIntervalSince(loadedAt) < Jolpica.standingsMaxAge { return }
        if standings == nil { entry = .loading }
        Task { [weak self] in
            let result: Result<Standings, Error>
            do {
                result = .success(try await Task.detached { try await Jolpica.standings() }.value)
            } catch {
                result = .failure(error)
            }
            guard let self else { return }
            switch result {
            case .success(let s):
                loadedAt = Date()
                if entry != .loaded(s) { entry = .loaded(s) }
            case .failure(let error):
                // A failed refresh keeps the standings it had
                if standings == nil { entry = .failed(error.localizedDescription) }
            }
        }
    }

    /// Loads a driver's results for the season unless they're loaded and fresh (or loading)
    func ensureResults(_ driverId: String) {
        let cur = results[driverId]
        if cur == .loading { return }
        if case .loaded = cur, let at = resultsAt[driverId], Date().timeIntervalSince(at) < Jolpica.standingsMaxAge { return }
        if cur == nil || cur == .failed { results[driverId] = .loading }
        let round = standings?.round
        Task { [weak self] in
            let got = try? await Task.detached { try await Jolpica.results(driver: driverId, round: round) }.value
            guard let self else { return }
            if let got {
                resultsAt[driverId] = Date()
                if results[driverId] != .loaded(got) { results[driverId] = .loaded(got) }
            } else if case .loaded = results[driverId] {
                // Keep what it had
            } else {
                results[driverId] = .failed // a later open tries again
            }
        }
    }

    // MARK: The title race

    struct TitleRace: Equatable {
        /// Points still on offer to each entrant from the races left
        var remaining: Int
        var races: Int
        var sprints: Int
        /// Positions still mathematically able to win the title
        var canWin: Set<Int>
        /// The leader has clinched it
        var clinched: Bool
    }

    private nonisolated static let pointsWin = 25
    private nonisolated static let pointsSprint = 8

    /// Who can still win, from the points gap and the races left. Simplified: it uses the maximum
    /// points on offer and ignores count-back on wins, so an entrant it keeps in the hunt on equal
    /// theoretical points might lose a tie-break.
    nonisolated static func titleRace(_ table: [(position: Int, points: Double)], races: Int, sprints: Int) -> TitleRace {
        let remaining = races * pointsWin + sprints * pointsSprint
        var canWin = Set<Int>()
        var clinched = false
        if let leader = table.first {
            for e in table where e.points + Double(remaining) >= leader.points { canWin.insert(e.position) }
            if table.count > 1 { clinched = leader.points > table[1].points + Double(remaining) }
        }
        return TitleRace(remaining: remaining, races: races, sprints: sprints, canWin: canWin, clinched: clinched)
    }

    /// 442 → "442", 12.5 → "12.5" (half points happen)
    nonisolated static func points(_ p: Double) -> String {
        p == p.rounded() ? String(Int(p)) : String(format: "%.1f", p)
    }
}
