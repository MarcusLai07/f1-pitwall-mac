import SwiftUI

// The investigation tracker and track-limits tally, parsed from race control messages. The feed
// tags these with SubCategory (IncidentNoted, IncidentUnderInvestigation,
// IncidentNoFurtherInvestigation, LapTimeDeleted, ...); the text carries the cars, the reason and,
// for incidents, the time they happened, e.g. "(16:40:50)". A port of src/data/stewards.ts.

/// A race control message, as the drawer needs it (with the SubCategory the store's list leaves out)
struct RaceMessage: Identifiable, Equatable, Sendable {
    var id: Int // place in the feed's list
    var utc: String
    var at: Double?
    var lap: Int?
    var category: String
    var subCategory: String
    var message: String
    var flag: String?

    var key: String { "\(utc)|\(message)" }

    /// Oldest first, as the feed lists them
    static func parse(_ list: [JSON]) -> [RaceMessage] {
        list.enumerated().map { i, m in
            RaceMessage(
                id: i,
                utc: m["Utc"]?.string ?? "",
                at: F1Time.parseUtc(m["Utc"]?.string),
                lap: m["Lap"]?.int.flatMap { $0 > 0 ? $0 : nil },
                category: m["Category"]?.string ?? "",
                subCategory: m["SubCategory"]?.string ?? "",
                message: m["Message"]?.string ?? "",
                flag: m["Flag"]?.string
            )
        }
    }

    /// The dot beside a message (src/drawer/Panels.tsx messageColor)
    var color: Color {
        switch flag {
        case "GREEN", "CLEAR": return Theme.green
        case "YELLOW", "DOUBLE YELLOW": return Theme.yellow
        case "RED": return Color(hex: "ef4444")
        case "BLUE": return Color(hex: "3b82f6")
        case "CHEQUERED": return .white
        case "BLACK AND WHITE": return Theme.muted
        default: break
        }
        if category == "SafetyCar" || subCategory == "SafetyCar" { return Theme.amber }
        // OpenF1 replays have no SubCategory: go by the text
        let untagged = subCategory.isEmpty
        if subCategory.hasPrefix("Incident") || (untagged && Stewards.status(of: self) != nil) { return Color(hex: "f97316") }
        if subCategory == "LapTimeDeleted" || (untagged && message.contains("DELETED - TRACK LIMITS")) { return Theme.purple }
        return Color(hex: "52525b")
    }

    /// Blue flags and sector clears are constant chatter; everything else is worth a pop-up
    var isNotable: Bool {
        category == "Flag" ? flag != "BLUE" && flag != "CLEAR" : true
    }

    /// Which drawer tab the message belongs to
    var tab: DrawerTab {
        if subCategory == "LapTimeDeleted" || message.contains("TRACK LIMITS") { return .trackLimits }
        if Stewards.status(of: self) != nil { return .investigations }
        return .raceControl
    }
}

enum IncidentStatus: Sendable {
    case noted, investigating, afterSession, noAction, penalty, info

    var label: String {
        switch self {
        case .noted: "Noted"
        case .investigating: "Under investigation"
        case .afterSession: "After the session"
        case .noAction: "No further action"
        case .penalty: "Penalty"
        case .info: "Stewards"
        }
    }

    /// Still with the stewards: what the Investigations badge counts
    var isOpen: Bool { self == .investigating || self == .afterSession }
}

struct Incident: Identifiable, Equatable, Sendable {
    struct Update: Equatable, Sendable {
        var at: Double?
        var status: IncidentStatus
        var text: String
    }

    var key: String
    var place: String // "Turn 9", "Pit Lane", ""
    var cars: [String] // racing numbers
    var reason: String
    var status: IncidentStatus
    var outcome: String // the penalty, when there is one
    var happenedAt: String // "16:40:50" from the message, if given
    var updatedAt: Double?
    var lap: Int?
    var updates: [Update]

    var id: String { key }
}

struct TrackLimitStrike: Equatable, Sendable {
    var at: Double?
    var lap: Int?
    var turn: String
    var lapTime: String // the deleted time, if the message gives it
    var reinstated: Bool
}

struct TrackLimitsTally: Identifiable, Equatable, Sendable {
    var num: String
    var strikes: [TrackLimitStrike] = []
    var count = 0 // not counting reinstated laps
    var blackWhiteFlag = false
    var penalty = ""

    var id: String { num }
}

enum Stewards {
    static func status(of m: RaceMessage) -> IncidentStatus? {
        let sub = m.subCategory
        let text = m.message.uppercased()
        if text.contains(#/PENALTY|REPRIMAND|DISQUALIFIED|WARNING FOR/#) && text.contains("FOR CAR") { return .penalty }
        if sub == "IncidentNoted" || text.contains(#/ NOTED( -|$)/#) { return .noted }
        if sub == "IncidentUnderInvestigation" || text.contains("UNDER INVESTIGATION") { return .investigating }
        if text.contains("WILL BE INVESTIGATED AFTER") { return .afterSession }
        if sub == "IncidentNoFurtherInvestigation" || text.contains(#/NO FURTHER (INVESTIGATION|ACTION)/#) { return .noAction }
        if sub.hasPrefix("Incident") || text.hasPrefix("FIA STEWARDS") { return .info }
        return nil
    }

    /// "… - CAUSING A COLLISION (16:40:50)" → "CAUSING A COLLISION"
    private static func reason(_ text: String) -> String {
        text.components(separatedBy: " - ").dropFirst().joined(separator: " - ")
            .replacing(#/\s*\(\d\d:\d\d:\d\d\)$/#, with: "")
    }

    /// Incidents, newest update first. `messages` oldest first.
    static func investigations(_ messages: [RaceMessage]) -> [Incident] {
        var byKey: [String: Incident] = [:]
        var order: [String] = []
        for m in messages {
            guard let status = status(of: m) else { continue }
            let text = m.message.replacing(#/(?i)^FIA STEWARDS:\s*/#, with: "")
            let at = m.at
            let happenedAt = text.firstMatch(of: #/\((\d\d:\d\d:\d\d)\)\s*$/#).map { String($0.1) } ?? ""
            let update = Incident.Update(at: at, status: status, text: m.message)

            if status == .penalty {
                // "5 SECOND TIME PENALTY FOR CAR 5 (BOR) - CAUSING A COLLISION": attach it to that car's open incident
                let car = text.firstMatch(of: #/FOR CARS? (\d+)/#).map { String($0.1) }
                let outcome = text.components(separatedBy: " - ")[0]
                if let car, let open = order.reversed().first(where: { k in
                    let i = byKey[k]!
                    return i.cars.contains(car) && i.status != .noAction && i.status != .penalty
                }) {
                    byKey[open]!.status = .penalty
                    byKey[open]!.outcome = outcome
                    byKey[open]!.updatedAt = at
                    byKey[open]!.updates.append(update)
                    continue
                }
                let key = "pen-\(m.utc)-\(car ?? "")"
                if byKey[key] == nil { order.append(key) }
                byKey[key] = Incident(key: key, place: "", cars: car.map { [$0] } ?? [], reason: reason(text), status: status,
                                      outcome: outcome, happenedAt: happenedAt, updatedAt: at, lap: m.lap, updates: [update])
                continue
            }

            let carsText = text.firstMatch(of: #/CARS? ((?:\d+ \(\w{3}\)(?:,| AND)? ?)+)/#).map { String($0.1) } ?? ""
            let cars = carsText.matches(of: #/(\d+) \(\w{3}\)/#).map { String($0.1) }
            let place = text.firstMatch(of: #/^(.*?)\s*INCIDENT INVOLVING/#).map { String($0.1) } ?? ""
            let why = reason(text)
            let key = "\(happenedAt)|\(cars.sorted().joined(separator: ","))|\(place)"
            if byKey[key] != nil {
                byKey[key]!.status = status
                byKey[key]!.updatedAt = at
                if !why.isEmpty { byKey[key]!.reason = why }
                byKey[key]!.updates.append(update)
            } else {
                order.append(key)
                byKey[key] = Incident(key: key, place: place.capitalized, cars: cars, reason: why, status: status, outcome: "",
                                      happenedAt: happenedAt, updatedAt: at, lap: m.lap, updates: [update])
            }
        }
        // Newest update first; ties keep the order they came in
        return order.compactMap { byKey[$0] }.enumerated()
            .sorted { a, b in
                let ta = a.element.updatedAt ?? -.infinity, tb = b.element.updatedAt ?? -.infinity
                return ta != tb ? ta > tb : a.offset < b.offset
            }
            .map(\.element)
    }

    /// Strikes per driver, most first. `messages` oldest first.
    static func trackLimits(_ messages: [RaceMessage]) -> [TrackLimitsTally] {
        var by: [String: TrackLimitsTally] = [:]
        for m in messages {
            let text = m.message.uppercased()
            guard let car = text.firstMatch(of: #/CAR (\d+) \(/#).map({ String($0.1) }) else { continue }
            if m.subCategory == "LapTimeDeleted" || text.contains(#/DELETED - TRACK LIMITS/#) {
                let lap = text.firstMatch(of: #/ LAP (\d+) \d\d:/#).flatMap { Int($0.1) }.flatMap { $0 > 0 ? $0 : nil } ?? m.lap
                by[car, default: TrackLimitsTally(num: car)].strikes.append(TrackLimitStrike(
                    at: m.at, lap: lap,
                    turn: text.firstMatch(of: #/TURN (\d+)/#).map { String($0.1) } ?? "",
                    lapTime: text.firstMatch(of: #/TIME ([\d:.]+) DELETED/#).map { String($0.1) } ?? "",
                    reinstated: false
                ))
            } else if text.contains("REINSTATED") {
                // "CAR 43 (COL) LAP 13 WILL BE REINSTATED" / "… TIME 1:35.2 … REINSTATED"
                let lap = text.firstMatch(of: #/LAP (\d+)/#).flatMap { Int($0.1) }.flatMap { $0 > 0 ? $0 : nil }
                if let i = by[car]?.strikes.firstIndex(where: { !$0.reinstated && (lap == nil || $0.lap == lap) }) {
                    by[car]!.strikes[i].reinstated = true
                }
            } else if m.flag == "BLACK AND WHITE" || text.contains("BLACK AND WHITE FLAG") {
                by[car, default: TrackLimitsTally(num: car)].blackWhiteFlag = true
            } else if text.contains("PENALTY") && text.contains("TRACK LIMITS") {
                by[car, default: TrackLimitsTally(num: car)].penalty =
                    text.components(separatedBy: " - ")[0].replacing(#/^FIA STEWARDS:\s*/#, with: "")
            }
        }
        return by.values
            .map { t in var t = t; t.count = t.strikes.filter { !$0.reinstated }.count; return t }
            .filter { !$0.strikes.isEmpty || $0.blackWhiteFlag }
            .sorted { $0.count != $1.count ? $0.count > $1.count : $0.num < $1.num }
    }
}
