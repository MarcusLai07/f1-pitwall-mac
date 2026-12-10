import Foundation

// Turns the raw F1 topics into the rows the tower and telemetry show.
// A port of src/data/derive.ts.

enum SessionKind: Equatable {
    case practice, qualifying, race

    init(_ info: JSON?) {
        let type = info?["Type"]?.string?.lowercased() ?? ""
        self = type.contains("qualifying") ? .qualifying : type.contains("race") ? .race : .practice
    }
}

enum DriverStatus: String {
    case run = "RUN", pit = "PIT", pitOut = "PIT OUT", out = "OUT", stopped = "STOPPED", knockedOut = "KO"
}

struct TimeCell: Equatable {
    var value: String
    var pb: Bool // personal best
    var ob: Bool // overall (session) best
}

struct SectorCell: Equatable {
    var cell: TimeCell
    var segments: [Int]
}

struct TyreInfo: Equatable {
    var compound: String
    var age: Int
    var isNew: Bool
}

struct DriverRow: Identifiable, Equatable {
    var num: String
    var tla: String
    var name: String
    var team: String
    var colorHex: String
    var line: Int
    var position: Int
    var status: DriverStatus
    var gap: String
    var interval: String
    var catching: Bool
    var lastLap: TimeCell
    var bestLap: TimeCell
    var sectors: [SectorCell]
    var tyre: TyreInfo?
    var laps: Int
    var pitStops: Int
    var grid: Int?
    var knockedOut: Bool

    var id: String { num }
}

enum TimingModel {
    /// One row per driver, in running order
    static func rows(_ live: LiveState) -> [DriverRow] {
        guard let lines = live["TimingData"]?["Lines"]?.object else { return [] }
        let drivers = live["DriverList"]?.object ?? [:]
        let app = live["TimingAppData"]?["Lines"]?.object ?? [:]
        let stats = live["TimingStats"]?["Lines"]?.object ?? [:]
        let kind = SessionKind(live["SessionInfo"])
        let part = live["TimingData"]?["SessionPart"]?.int ?? 0

        // Laps slower than twice the fastest are out/in laps, not times worth showing
        let fastest = lines.values.compactMap { F1Time.lapSeconds($0["BestLapTime"]?["Value"]?.string) }.min()
        let maxLap = fastest.map { $0 * 2 } ?? 300

        var rows: [DriverRow] = []
        rows.reserveCapacity(lines.count)
        for (num, line) in lines {
            guard let d = drivers[num], let tla = d["Tla"]?.string else { continue }
            let stint = app[num]?["Stints"]?.list.last
            let st = stats[num]
            let q = kind == .qualifying && part > 0 ? line["Stats"]?[part - 1] : nil
            let qBest = kind == .qualifying && part > 0 ? line["BestLapTimes"]?[part - 1]?["Value"]?.string : nil
            let bestValue = (qBest?.isEmpty == false ? qBest : nil) ?? line["BestLapTime"]?["Value"]?.string ?? ""

            let flag = { (key: String) in line[key]?.bool == true }
            let status: DriverStatus =
                flag("Retired") ? .out :
                flag("Stopped") ? .stopped :
                flag("KnockedOut") ? .knockedOut :
                flag("InPit") ? .pit :
                flag("PitOut") ? .pitOut : .run

            let lastValue = line["LastLapTime"]?["Value"]?.string ?? ""
            let sectorList = line["Sectors"]?.list ?? []
            let sectors = (0..<3).map { i -> SectorCell in
                let s = i < sectorList.count ? sectorList[i] : nil
                return SectorCell(
                    cell: TimeCell(value: s?["Value"]?.string ?? "", pb: s?["PersonalFastest"]?.bool == true, ob: s?["OverallFastest"]?.bool == true),
                    segments: s?["Segments"]?.list.map { $0["Status"]?.int ?? 0 } ?? []
                )
            }

            rows.append(DriverRow(
                num: num,
                tla: tla,
                name: d["BroadcastName"]?.string ?? tla,
                team: d["TeamName"]?.string ?? "",
                colorHex: d["TeamColour"]?.string ?? "808080",
                line: line["Line"]?.int ?? d["Line"]?.int ?? 99,
                position: line["Position"]?.int ?? line["Line"]?.int ?? 99,
                status: status,
                gap: kind == .race
                    ? line["GapToLeader"]?.string ?? ""
                    : q?["TimeDiffToFastest"]?.string ?? line["TimeDiffToFastest"]?.string ?? "",
                interval: kind == .race
                    ? line["IntervalToPositionAhead"]?["Value"]?.string ?? ""
                    : q?["TimeDiffToPositionAhead"]?.string ?? line["TimeDiffToPositionAhead"]?.string ?? "",
                catching: line["IntervalToPositionAhead"]?["Catching"]?.bool == true,
                lastLap: TimeCell(
                    value: (F1Time.lapSeconds(lastValue) ?? 0) > maxLap ? "" : lastValue,
                    pb: line["LastLapTime"]?["PersonalFastest"]?.bool == true,
                    ob: line["LastLapTime"]?["OverallFastest"]?.bool == true
                ),
                bestLap: TimeCell(value: bestValue, pb: false, ob: st?["PersonalBestLapTime"]?["Position"]?.int == 1),
                sectors: sectors,
                tyre: stint.map { TyreInfo(compound: $0["Compound"]?.string ?? "UNKNOWN", age: $0["TotalLaps"]?.int ?? 0, isNew: $0["New"]?.string == "true") },
                laps: line["NumberOfLaps"]?.int ?? 0,
                pitStops: line["NumberOfPitStops"]?.int ?? 0,
                grid: app[num]?["GridPos"]?.int,
                knockedOut: flag("KnockedOut")
            ))
        }
        return rows.sorted { $0.line < $1.line }
    }

    /// Qualifying knockout zones for the current part: where the drop zone starts and where the
    /// knocked-out drivers start (positions)
    static func qualifyingZones(part: Int, drivers: Int) -> (dropZone: Int, knockout: Int) {
        // 22 cars from 2026: six out after Q1, six after Q2
        let q1Cut = drivers > 20 ? 17 : 16
        switch part {
        case 1: return (q1Cut, drivers + 1)
        case 2: return (11, q1Cut)
        case 3: return (drivers + 1, 11)
        default: return (drivers + 1, drivers + 1)
        }
    }

    struct RaceControlMessage: Identifiable, Equatable {
        var id: Int
        var utc: Double?
        var lap: Int?
        var category: String
        var message: String
        var flag: String?
    }

    /// Every driver's best time in each sector, ranked per sector (src/data/derive.ts sectorLeaders)
    static func sectorBests(_ live: LiveState) -> [[SectorBest]] {
        let stats = live["TimingStats"]?["Lines"]?.object ?? [:]
        return (0..<3).map { i in
            stats.compactMap { num, s -> SectorBest? in
                let b = s["BestSectors"]?[i]
                guard let value = b?["Value"]?.string, !value.isEmpty, let pos = b?["Position"]?.int, pos > 0 else { return nil }
                return SectorBest(num: num, value: value, position: pos)
            }
            .sorted { $0.position < $1.position }
        }
    }

    /// Newest first
    static func raceControl(_ live: LiveState) -> [RaceControlMessage] {
        let list = live["RaceControlMessages"]?["Messages"]?.list ?? []
        return list.enumerated().map { i, m in
            RaceControlMessage(
                id: i,
                utc: F1Time.parseUtc(m["Utc"]?.string),
                lap: m["Lap"]?.int,
                category: m["Category"]?.string ?? "",
                message: m["Message"]?.string ?? "",
                flag: m["Flag"]?.string
            )
        }
        .reversed()
    }
}
