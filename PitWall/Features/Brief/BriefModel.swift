import Foundation
import Observation

/// The brief's sections, in order
enum BriefTab: String, CaseIterable, Identifiable, Sendable {
    case overview, tyres, rules, grid
    var id: Self { self }

    var label: String {
        switch self {
        case .overview: "Overview"
        case .tyres: "Tyres"
        case .rules: "Rules"
        case .grid: "Grid & penalties"
        }
    }
}

/// A value that loads: still loading, not available, or there
enum BriefLoad<T: Equatable & Sendable>: Equatable, Sendable {
    case loading, missing, ready(T)

    var value: T? {
        if case .ready(let v) = self { return v }
        return nil
    }
}

/// The meeting the brief is about
struct BriefTarget: Equatable, Sendable {
    var meeting: Meeting
    var race: SessionRef?
    var season: Int
    var sprint: Bool
    /// The session on the board, when it's this meeting's
    var watched: SessionRef?

    var raceStart: Double? { race?.start.map { $0.timeIntervalSince1970 * 1000 } }
    /// Names to find the city by: location first
    var names: [String] { [meeting.location, meeting.name, meeting.circuitShortName ?? ""] }
    var ref: BriefMeetingRef { BriefMeetingRef(season: season, name: meeting.name, location: meeting.location, circuit: meeting.circuitShortName, raceStart: raceStart) }
    /// The race has been run (a replay of a past weekend)
    var isPast: Bool { (meeting.sessions.last?.phase() ?? .past) == .past }
}

struct BriefTyreRow: Equatable, Identifiable, Sendable {
    var num: String
    var code: String
    var colorHex: String
    var used: BriefCompoundCount
    var id: String { num }
}

/// Each driver's new sets so far: across the weekend, or only in the session on the board
struct BriefTyreSets: Equatable, Sendable {
    var rows: [BriefTyreRow]
    /// The earlier sessions were read, so `used` spans the weekend
    var weekend: Bool
    var skipped: Int
    var source: String
}

/// A grid penalty race control has called, before the FIA files it
struct BriefGridCall: Equatable, Identifiable, Sendable {
    var id: String
    var car: String
    var reason: String
    var outcome: String
}

/// What the race brief shows, worked out off the main actor and kept as `Equatable` values that
/// change only when what they show does. One per store: it hooks the store's state changes once
/// and keeps what it loaded while Pit Wall stays open. A port of the data half of
/// src/drawer/RaceBrief.tsx.
///
/// The brief is about the meeting on the board (a replay's, or the live one), or with nothing on,
/// the next on the calendar. In a replay it shows the weekend as it stood at the playhead: the
/// FIA's documents published by then, the standings going into the weekend, and the tyre sets
/// run in the sessions before the one playing plus this one's so far (as the tower shows them).
@MainActor
@Observable
final class BriefModel {
    private(set) var target: BriefTarget?
    /// Why there's no target, if not just loading
    private(set) var problem: String?

    // FIA weekend data
    private(set) var event: BriefEvent?
    private(set) var grid: [BriefGridDrop] = []
    private(set) var updatedAt: Double?
    private(set) var weekendLoaded = false
    /// The weekend data has this event at all (it only covers the current season's latest)
    private(set) var covered = false
    /// The documents are as published by the replay's playhead
    private(set) var asOfReplay = false
    private(set) var compounds: BriefCompounds?

    private(set) var circuit: BriefCircuitFacts?
    private(set) var weather: BriefLoad<BriefRaceWeather> = .loading
    private(set) var strategy: BriefLoad<BriefRaceStrategy> = .loading
    private(set) var stake: BriefLoad<BriefStake> = .loading
    private(set) var tyres: BriefTyreSets?
    /// Where earlier sessions' tyre sets are read from, for the notes
    private(set) var tyreSource = "OpenF1"
    private(set) var liveGrid: [BriefGridCall] = []

    /// The section on show, kept while Pit Wall stays open
    var tab: BriefTab = .overview

    // MARK: Bookkeeping

    @ObservationIgnored private weak var store: PitwallStore?
    @ObservationIgnored private var active = 0
    @ObservationIgnored private var watchKey: WatchKey?
    @ObservationIgnored private var weekendData: BriefWeekendData?
    @ObservationIgnored private var nominated: BriefCompounds?
    @ObservationIgnored private var earlier: BriefEarlierSets?
    @ObservationIgnored private var currentSets: [String: BriefCompoundCount] = [:]
    @ObservationIgnored private var lastDrivers: [Driver] = []
    @ObservationIgnored private var asOfMinute: Double?
    @ObservationIgnored private var rcStamp: (count: Int, first: Int?) = (-1, nil)
    @ObservationIgnored private var resolving: Task<Void, Never>?
    @ObservationIgnored private var meetingLoads: [Task<Void, Never>] = []
    @ObservationIgnored private var sessionLoads: [Task<Void, Never>] = []
    @ObservationIgnored private var refresher: Task<Void, Never>?
    @ObservationIgnored private var meetingGen = 0
    @ObservationIgnored private var sessionGen = 0

    private static var models: [ObjectIdentifier: BriefModel] = [:]

    /// The store's brief (made on first use)
    static func shared(for store: PitwallStore) -> BriefModel {
        if let m = models[ObjectIdentifier(store)] { return m }
        let m = BriefModel(store: store)
        models[ObjectIdentifier(store)] = m
        return m
    }

    private init(store: PitwallStore) {
        self.store = store
        store.onStateChange { [weak self] store, jump in self?.stateChanged(store, jump: jump) }
    }

    // MARK: Showing and hiding

    /// The brief is on screen: load what it needs, and keep the weekend data fresh
    func activate(_ store: PitwallStore) {
        active += 1
        guard active == 1 else { return }
        sync(store)
        if weekendData != nil { loadWeekend() }
        refresher = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(BriefFeed.refresh))
                guard !Task.isCancelled, let self else { return }
                self.refresh()
            }
        }
    }

    func deactivate() {
        active = max(0, active - 1)
        guard active == 0 else { return }
        refresher?.cancel()
        refresher = nil
    }

    /// The source or session changed (the store doesn't run hooks when a source stops)
    func sync(_ store: PitwallStore) {
        self.store = store
        guard active > 0 else { return }
        let key = WatchKey(store)
        if key != watchKey || (target == nil && resolving == nil) {
            watchKey = key
            retarget(key, ref: store.source == .replay ? store.session : nil)
        }
        currentSets = store.source == .none ? [:] : BriefWeekendTyres.current(store.state["TimingAppData"])
        lastDrivers = store.drivers
        rebuildTyres()
        rebuildLiveGrid()
        recomputeWeekend()
    }

    /// After every state change: cheap checks, work only when something the brief shows moved
    private func stateChanged(_ store: PitwallStore, jump: Bool) {
        guard active > 0 else { return }
        if WatchKey(store) != watchKey {
            sync(store)
            return
        }
        let sets = BriefWeekendTyres.current(store.state["TimingAppData"])
        if sets != currentSets || store.drivers != lastDrivers {
            currentSets = sets
            lastDrivers = store.drivers
            rebuildTyres()
        }
        let rc = (store.raceControl.count, store.raceControl.first?.id)
        if rc != rcStamp {
            rcStamp = rc
            rebuildLiveGrid()
        }
        if store.source == .replay {
            let minute = (store.trackNow() / 60_000).rounded(.down)
            if jump || minute != asOfMinute {
                asOfMinute = minute
                recomputeWeekend()
            }
        }
    }

    /// Every ten minutes while shown: the weekend data, current standings, and with nothing on,
    /// whether the next race has moved on
    private func refresh() {
        loadWeekend()
        guard let store, let target else { return }
        if store.source != .replay { loadStake(target) }
        if store.source == .none {
            resolving = Task { [weak self] in
                guard let account = self?.store?.account else { return }
                let (next, _) = await Self.resolve(WatchKey(source: .none), ref: nil, account: account)
                guard let self, let next, next.meeting.key != self.target?.meeting.key else { return }
                self.apply(next)
            }
        }
    }

    // MARK: Finding the meeting

    /// The session on the board, as far as the brief cares
    private struct WatchKey: Equatable {
        var source: SourceKind
        var sessionKey: Int?
        var meetingKey: Int?
        var meetingName: String?
        var year: Int?

        init(source: SourceKind) { self.source = source }

        @MainActor init(_ store: PitwallStore) {
            source = store.source
            switch store.source {
            case .replay:
                let s = store.session
                sessionKey = s?.key
                meetingKey = s?.meetingKey
                meetingName = s?.meetingName
                year = s.map { $0.start.map { Calendar.utc.component(.year, from: $0) } ?? $0.year }
            case .live:
                let info = store.state["SessionInfo"]
                sessionKey = info?["Key"]?.int
                meetingKey = info?["Meeting"]?["Key"]?.int
                meetingName = info?["Meeting"]?["Name"]?.string
                year = info?["Path"]?.string.flatMap { Int($0.prefix(4)) } ?? info?["StartDate"]?.string.flatMap { Int($0.prefix(4)) }
            case .none:
                break
            }
        }
    }

    private func retarget(_ key: WatchKey, ref: SessionRef?) {
        resolving?.cancel()
        guard let account = store?.account else { return }
        resolving = Task { [weak self] in
            let (next, problem) = await Self.resolve(key, ref: ref, account: account)
            guard !Task.isCancelled, let self, key == self.watchKey else { return }
            self.resolving = nil
            if let next {
                self.apply(next)
            } else {
                self.problem = problem
            }
        }
    }

    /// The meeting for a session on the board, or the next one on the calendar
    private static func resolve(_ key: WatchKey, ref: SessionRef?, account: F1Account) async -> (BriefTarget?, String?) {
        if key.source != .none, let year = key.year {
            let meetings = await meetings(year, account: account) ?? []
            var meeting = meetings.first { $0.key == key.meetingKey }
                ?? meetings.first { $0.sessions.contains { $0.key == key.sessionKey } }
                ?? meetings.first { BriefMatch.norm($0.name) == BriefMatch.norm(key.meetingName) && key.meetingName != nil }
            if meeting == nil, let ref {
                // Not in the schedule (it didn't load): the session alone will do
                meeting = Meeting(key: ref.meetingKey, name: ref.meetingName, location: ref.location, countryName: ref.countryName,
                                  countryCode: ref.countryCode, circuitShortName: ref.circuitShortName, sessions: [ref])
            }
            if let meeting {
                return (target(meeting, watched: meeting.sessions.first { $0.key == key.sessionKey } ?? ref), nil)
            }
        }
        // Nothing on (or a live session the schedule doesn't know): the next race
        let year = Calendar.utc.component(.year, from: Date())
        guard let this = await meetings(year, account: account) else { return (nil, "The schedule didn't load. It's tried again when the brief opens.") }
        if let m = this.first(where: { $0.sessions.contains { $0.phase() != .past } }) { return (target(m, watched: nil), nil) }
        if let next = await meetings(year + 1, account: account), let m = next.first(where: { $0.sessions.contains { $0.phase() != .past } }) {
            return (target(m, watched: nil), nil)
        }
        return (nil, "The season's over. The brief comes back with next season's calendar.")
    }

    private static func target(_ meeting: Meeting, watched: SessionRef?) -> BriefTarget {
        let race = meeting.sessions.first { $0.name.caseInsensitiveCompare("Race") == .orderedSame } ?? meeting.sessions.last
        let season = (race?.start ?? meeting.start).map { Calendar.utc.component(.year, from: $0) } ?? meeting.sessions.first?.year ?? 0
        let sprint = meeting.sessions.contains { $0.name.caseInsensitiveCompare("Sprint") == .orderedSame }
        return BriefTarget(meeting: meeting, race: race, season: season, sprint: sprint, watched: watched)
    }

    /// The season's meetings, kept an hour (the session picker reads the same schedule)
    private static var schedules: [Int: (at: Date, meetings: [Meeting])] = [:]
    private static func meetings(_ year: Int, account: F1Account) async -> [Meeting]? {
        if let s = schedules[year], Date().timeIntervalSince(s.at) < 3600 { return s.meetings }
        guard let m = try? await Catalog.meetings(year: year, account: account), !m.isEmpty else { return schedules[year]?.meetings }
        schedules[year] = (Date(), m)
        return m
    }

    // MARK: Loading

    private func apply(_ next: BriefTarget) {
        let sameMeeting = target?.meeting.key == next.meeting.key && target?.season == next.season
        target = next
        problem = nil
        sessionLoads.forEach { $0.cancel() }
        sessionLoads = []
        sessionGen += 1
        earlier = nil
        tyres = nil
        stake = .loading
        if !sameMeeting {
            meetingLoads.forEach { $0.cancel() }
            meetingLoads = []
            meetingGen += 1
            nominated = nil
            circuit = nil
            weather = .loading
            strategy = .loading
            loadMeeting(next)
        }
        recomputeWeekend()
        rebuildLiveGrid()
        loadStake(next)
        loadEarlierSets(next)
    }

    /// Runs `work` off the main actor, then `done` with its result unless the target moved on
    private func load<T: Sendable>(session: Bool = false, _ work: @escaping @Sendable () async -> T, done: @escaping @MainActor (BriefModel, T) -> Void) {
        let gen = session ? sessionGen : meetingGen
        let task = Task { [weak self] in
            let value = await work()
            guard !Task.isCancelled, let self, gen == (session ? self.sessionGen : self.meetingGen) else { return }
            done(self, value)
        }
        if session { sessionLoads.append(task) } else { meetingLoads.append(task) }
    }

    private func loadMeeting(_ t: BriefTarget) {
        loadWeekend()
        let season = t.season, names = t.names
        load({ await BriefCache.shared.get(BriefFeed.nominationsURL, maxAge: 3600).flatMap { BriefNominations.find($0, season: season, names: names) } }) { m, c in
            m.nominated = c
            m.recomputeWeekend()
        }
        let circuitId = Circuits.id(shortName: t.meeting.circuitShortName, location: t.meeting.location, meetingName: t.meeting.name)
        load({ circuitId.flatMap(BriefCircuitFacts.load) }) { m, c in m.circuit = c }

        let place = BriefPlace.find(names)
        let start = t.raceStart
        load({ () async -> BriefRaceWeather? in
            guard let place, let start else { return nil }
            return await BriefWeather.load(place, start: start)
        }) { m, w in m.weather = w.map { .ready($0) } ?? .missing }
        load({ () async -> BriefRaceStrategy? in
            guard let place else { return nil }
            return await BriefStrategy.load(circuit: place.jolpica, season: season, before: start ?? Date().timeIntervalSince1970 * 1000)
        }) { m, s in m.strategy = s.map { .ready($0) } ?? .missing }
    }

    private func loadWeekend() {
        let task = Task { [weak self] in
            let data = await Task.detached(priority: .utility) {
                await BriefCache.shared.get(BriefFeed.url, maxAge: BriefFeed.refresh).flatMap(BriefWeekendData.parse)
            }.value
            guard let self else { return }
            // Keep what we have if a refresh fails
            if let data, data != self.weekendData { self.weekendData = data }
            self.weekendLoaded = true
            self.recomputeWeekend()
        }
        meetingLoads.append(task)
    }

    /// In a replay, the standings going into the weekend (the race's result would give it away)
    /// and the races from this one on; otherwise the current standings and what's left from now
    private func loadStake(_ t: BriefTarget) {
        guard let store else { return }
        let account = store.account
        let goingIn = store.source == .replay
        let season = t.season, sprint = t.sprint, raceStart = t.raceStart
        let from = goingIn ? (t.meeting.start ?? Date()) : Date()
        load(session: true, { () async -> BriefStake? in
            var round: Int?
            if goingIn, let raceStart {
                guard let r = await BriefStandings.round(season: season, raceStart: raceStart) else { return nil }
                if r <= 1 { return BriefStake(lines: [], maxThisRound: 25 + (sprint ? 8 : 0), sprint: sprint, firstRound: true) }
                round = r - 1
            }
            guard let table = await BriefStandings.load(season: season, round: round) else { return nil }
            // Last season's final table, with the new one yet to start
            if table.season != season {
                return BriefStake(lines: [], maxThisRound: 25 + (sprint ? 8 : 0), sprint: sprint, firstRound: true)
            }
            let left = await Self.meetings(season, account: account)?.flatMap(\.sessions).filter { ($0.start ?? .distantPast) >= from } ?? []
            let races = left.filter { $0.name.caseInsensitiveCompare("Race") == .orderedSame }.count
            let sprints = left.filter { $0.name.caseInsensitiveCompare("Sprint") == .orderedSame }.count
            return BriefStandings.stake(drivers: table.drivers, constructors: table.constructors, races: races, sprints: sprints, sprint: sprint)
        }) { m, s in m.stake = s.map { .ready($0) } ?? .missing }
    }

    /// The new sets run in the meeting's sessions before the one on the board
    private func loadEarlierSets(_ t: BriefTarget) {
        guard let store, let watched = t.watched else { return }
        let token = store.account.validToken
        tyreSource = token == nil ? "OpenF1" : "F1's archive"
        let before = watched.start ?? .distantPast
        let sessions = t.meeting.sessions.filter { $0.key != watched.key && ($0.start ?? .distantFuture) < before }
        let year = t.season
        load(session: true, { await BriefWeekendTyres.earlier(sessions, year: year, token: token) }) { m, sets in
            m.earlier = sets
            m.rebuildTyres()
        }
    }

    // MARK: Deriving what's shown

    /// The FIA event as it stood at the board's time, the grid drops and the compounds
    private func recomputeWeekend() {
        let at = asOfTime()
        let match = BriefMatch.match(weekendData, target?.ref, at: at)
        if match.event != event { event = match.event }
        if match.grid != grid {
            grid = match.grid
            rebuildLiveGrid()
        }
        if match.updatedAt != updatedAt { updatedAt = match.updatedAt }
        let known = target.map { t in weekendData.map { d in d.season == t.season && d.events.contains { BriefMatch.sameEvent($0.name, t.ref) } } ?? false } ?? false
        if known != covered { covered = known }
        if asOfReplay != (at != nil) { asOfReplay = at != nil }
        let c = match.event?.tyres.map { BriefCompounds(hard: $0.hard, medium: $0.medium, soft: $0.soft, source: .fia) } ?? nominated
        if c != compounds { compounds = c }
    }

    /// In a replay of this meeting, the playhead (the session's start while it loads)
    private func asOfTime() -> Double? {
        guard let store, store.source == .replay, let watched = target?.watched else { return nil }
        if store.replay == nil || store.replay?.loadProgress != nil {
            return watched.start.map { $0.timeIntervalSince1970 * 1000 }
        }
        return store.trackNow()
    }

    private func rebuildTyres() {
        guard let store, store.source != .none, target?.watched != nil, !store.drivers.isEmpty else {
            if tyres != nil { tyres = nil }
            return
        }
        var counts = earlier?.counts ?? [:]
        for (num, cc) in currentSets {
            for (c, n) in cc { counts[num, default: [:]][c, default: 0] += n }
        }
        let rows = counts.keys.sorted { (Int($0) ?? 0) < (Int($1) ?? 0) }.compactMap { num -> BriefTyreRow? in
            guard let d = store.driver(num), let used = counts[num], !used.isEmpty else { return nil }
            return BriefTyreRow(num: num, code: d.tla, colorHex: d.colorHex, used: used)
        }
        let weekend = earlier.map { $0.ok && !$0.counts.isEmpty } ?? false
        let next = rows.isEmpty ? nil : BriefTyreSets(rows: rows, weekend: weekend, skipped: earlier?.skipped ?? 0, source: earlier?.source ?? tyreSource)
        if next != tyres { tyres = next }
    }

    /// Grid penalties race control has called in the session on the board that the FIA hasn't
    /// filed yet
    private func rebuildLiveGrid() {
        var next: [BriefGridCall] = []
        if let store, store.source != .none, target?.watched != nil {
            next = Self.gridCalls(store.raceControl).filter { call in !grid.contains { $0.car == call.car } }
        }
        if next != liveGrid { liveGrid = next }
    }

    /// "FIA STEWARDS: 5 PLACE GRID PENALTY FOR CAR 1 (NOR) - CAUSING A COLLISION". A short cut of
    /// the extension's investigations (src/data/stewards.ts): only penalties, and only grid ones.
    static func gridCalls(_ newestFirst: [TimingModel.RaceControlMessage]) -> [BriefGridCall] {
        var seen = Set<String>()
        var out: [BriefGridCall] = []
        for m in newestFirst {
            let text = m.message.uppercased()
            guard text.contains("FOR CAR"), text.contains(#/PENALTY|REPRIMAND|DISQUALIFIED|WARNING FOR/#),
                  let car = text.firstMatch(of: #/FOR CARS? (\d+)/#)?.1 else { continue }
            let parts = text.replacing(#/^FIA STEWARDS:\s*/#, with: "").components(separatedBy: " - ")
            let outcome = parts[0]
            guard outcome.contains(#/GRID|PIT ?LANE START/#), seen.insert("\(car)|\(outcome)").inserted else { continue }
            let reason = parts.dropFirst().joined(separator: " - ").replacing(#/\s*\(\d\d:\d\d:\d\d\)$/#, with: "")
            out.append(BriefGridCall(id: "\(m.id)", car: String(car), reason: reason.capitalizedSentence, outcome: outcome))
        }
        return out
    }
}

private extension String {
    /// "CAUSING A COLLISION" → "Causing a collision"
    var capitalizedSentence: String {
        let lower = lowercased()
        return lower.prefix(1).uppercased() + lower.dropFirst()
    }
}
