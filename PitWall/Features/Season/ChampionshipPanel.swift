import SwiftUI

/// The championship at a glance: drivers' and constructors' standings with the title race (who can
/// still win, and when it's clinched), each driver's season race by race, and the teams. Opens from
/// the trophy button in the header. A port of src/sessions/ChampionshipPanel.tsx.
struct ChampionshipPanel: View {
    enum Tab: String, CaseIterable {
        case drivers = "Drivers"
        case constructors = "Constructors"
        case teams = "Teams"
    }

    static let size = CGSize(width: 560, height: 640)

    let account: F1Account
    var height = Self.size.height
    var model = Championship.shared
    var schedule = SeasonSchedule.shared
    @State private var tab: Tab
    /// The driverId whose results are open
    @State private var expanded: String?

    init(account: F1Account, tab: Tab = .drivers, expanded: String? = nil, height: CGFloat = Self.size.height) {
        self.account = account
        self.height = height
        _tab = State(initialValue: tab)
        _expanded = State(initialValue: expanded)
    }

    var body: some View {
        let standings = model.standings
        VStack(spacing: 0) {
            SeasonPopoverHeader(title: "Championship", detail: standings.map { "\(String($0.season)) · after round \($0.round)" }) {
                Picker("Table", selection: $tab) {
                    ForEach(Tab.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)
                .fixedSize()
            }
            Divider().overlay(Theme.border)

            if let standings {
                let race = titleRace(standings)
                if tab != .teams, let race {
                    TitleRaceLine(race: tab == .constructors ? race.constructors : race.drivers, what: tab == .constructors ? "constructor" : "driver")
                    Divider().overlay(Theme.border)
                }
                ScrollView {
                    LazyVStack(spacing: tab == .teams ? 6 : 1) {
                        switch tab {
                        case .drivers:
                            ForEach(standings.drivers) { d in
                                StandingsDriverRow(
                                    driver: d,
                                    canWin: race?.drivers.canWin.contains(d.position) ?? true,
                                    open: expanded == d.id,
                                    results: model.results[d.id]
                                ) {
                                    expanded = expanded == d.id ? nil : d.id
                                    if expanded == d.id { model.ensureResults(d.id) }
                                }
                            }
                        case .constructors:
                            ForEach(standings.constructors) { c in
                                StandingsConstructorRow(constructor: c, canWin: race?.constructors.canWin.contains(c.position) ?? true)
                            }
                        case .teams:
                            TeamRosterList(constructors: standings.constructors)
                        }
                    }
                    .padding(8)
                }
            } else if case .failed(let error) = model.entry {
                message("Couldn't load standings. \(sentence(error))", color: SeasonStyle.amber400)
            } else if tab == .teams {
                ScrollView {
                    LazyVStack(spacing: 6) { TeamRosterList(constructors: []) }.padding(8)
                }
            } else {
                message("Loading standings…", color: SeasonStyle.zinc500)
            }

            Divider().overlay(Theme.border)
            Text("Standings from Jolpica (Ergast) · the title race is an estimate (max points left, no tie-breaks)")
                .font(.system(size: 10))
                .foregroundStyle(SeasonStyle.zinc500)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12)
                .frame(height: 26)
        }
        .frame(width: Self.size.width, height: height)
        .background(Theme.panel)
        .task {
            // Fresh standings now and every 10 minutes while it's open
            while !Task.isCancelled {
                model.ensure()
                if let id = expanded { model.ensureResults(id) }
                try? await Task.sleep(for: .seconds(Jolpica.standingsMaxAge))
            }
        }
        .task(id: standings?.season) {
            // The title maths needs the season's races left
            schedule.start(account: account)
            schedule.ensure(standings?.season ?? SeasonSchedule.year(of: schedule.now()))
        }
    }

    private struct Races {
        var drivers: Championship.TitleRace
        var constructors: Championship.TitleRace
    }

    /// Nil until the season's schedule is in: without it, the races left aren't known
    private func titleRace(_ s: Championship.Standings) -> Races? {
        guard let left = schedule.roundsLeft(in: s.season) else { return nil }
        return Races(
            drivers: Championship.titleRace(s.drivers.map { ($0.position, $0.points) }, races: left.races, sprints: left.sprints),
            constructors: Championship.titleRace(s.constructors.map { ($0.position, $0.points) }, races: left.races, sprints: left.sprints)
        )
    }

    private func message(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: 12))
            .foregroundStyle(color)
            .multilineTextAlignment(.center)
            .padding(20)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func sentence(_ s: String) -> String {
        s.hasSuffix(".") ? s : s + "."
    }
}

/// "3 drivers can still win · 58 pts left (2 races, 1 sprint)", or the title decided
private struct TitleRaceLine: View {
    let race: Championship.TitleRace
    let what: String

    var body: some View {
        HStack(spacing: 6) {
            if race.clinched {
                Image(systemName: "trophy.fill").foregroundStyle(SeasonStyle.amber400)
                Text("Title decided — the leader can't be caught.")
                    .font(.system(size: 11.5, weight: .bold))
                    .foregroundStyle(SeasonStyle.amber300)
            } else {
                let n = race.canWin.count
                let detail = "\(race.races) race\(race.races == 1 ? "" : "s")"
                    + (race.sprints > 0 ? ", \(race.sprints) sprint\(race.sprints == 1 ? "" : "s")" : "")
                let count = Text(verbatim: "\(n)").bold().foregroundStyle(SeasonStyle.zinc100)
                let left = Text(verbatim: "\(race.remaining)").bold().foregroundStyle(SeasonStyle.zinc100)
                let which = Text(verbatim: "(\(detail))").foregroundStyle(SeasonStyle.zinc500)
                Text("\(count) \(what)\(n == 1 ? "" : "s") can still win · \(left) pts left \(which)")
                    .font(.system(size: 11.5))
                    .foregroundStyle(SeasonStyle.zinc300)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .frame(height: 28)
        .background(SeasonStyle.zinc900.opacity(0.5))
    }
}

// pos · number · code · name · team · wins · points, in fixed columns so every row lines up
private enum StandingsColumns {
    static let position: CGFloat = 20
    static let number: CGFloat = 24
    static let code: CGFloat = 36
    static let team: CGFloat = 112
    static let wins: CGFloat = 40
    static let points: CGFloat = 46
}

private struct StandingsDriverRow: View {
    let driver: Championship.DriverStanding
    let canWin: Bool
    let open: Bool
    let results: Championship.Results?
    let toggle: () -> Void
    @State private var hover = false

    var body: some View {
        let d = driver
        let color = Color(hex: d.color)
        VStack(spacing: 0) {
            Button(action: toggle) {
                HStack(spacing: 8) {
                    Text("\(d.position)")
                        .font(.timing(12, weight: .bold))
                        .foregroundStyle(SeasonStyle.zinc500)
                        .frame(width: StandingsColumns.position, alignment: .trailing)
                    Text(d.number > 0 ? "\(d.number)" : d.code)
                        .font(.timing(10, weight: .black))
                        .foregroundStyle(Theme.isLight(d.color) ? .black : .white)
                        .frame(width: StandingsColumns.number, height: 20)
                        .background(color, in: RoundedRectangle(cornerRadius: 4))
                        .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(.white.opacity(0.08)))
                    Text(d.code)
                        .font(.system(size: 12.5, weight: .bold))
                        .foregroundStyle(SeasonStyle.zinc100)
                        .frame(width: StandingsColumns.code, alignment: .leading)
                    Text(d.name)
                        .font(.system(size: 12))
                        .foregroundStyle(SeasonStyle.zinc400)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    HStack(spacing: 6) {
                        RoundedRectangle(cornerRadius: 1).fill(color).frame(width: 2, height: 12)
                        Text(d.team).font(.system(size: 11)).foregroundStyle(SeasonStyle.zinc500).lineLimit(1)
                    }
                    .frame(width: StandingsColumns.team, alignment: .leading)
                    Text(d.wins > 0 ? "\(d.wins)W" : "")
                        .font(.timing(10))
                        .foregroundStyle(SeasonStyle.zinc500)
                        .frame(width: StandingsColumns.wins, alignment: .trailing)
                    HStack(spacing: 4) {
                        Text(Championship.points(d.points)).font(.timing(13, weight: .heavy)).foregroundStyle(SeasonStyle.zinc100)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 7, weight: .bold))
                            .foregroundStyle(SeasonStyle.zinc600)
                            .rotationEffect(.degrees(open ? 180 : 0))
                    }
                    .frame(width: StandingsColumns.points, alignment: .trailing)
                }
                .padding(.horizontal, 8)
                .frame(height: 28)
                .background(hover && !open ? SeasonStyle.zinc900 : .clear, in: RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hover = $0 }
            .help(open ? "Hide \(d.name)'s season" : "\(d.name)'s season, race by race")

            if open { SeasonResultChips(results: results) }
        }
        .background(open ? SeasonStyle.zinc900.opacity(0.6) : .clear, in: RoundedRectangle(cornerRadius: 6))
        .opacity(canWin ? 1 : 0.55)
    }
}

/// A chip per round: where they finished, or DNF
private struct SeasonResultChips: View {
    let results: Championship.Results?

    var body: some View {
        Group {
            switch results {
            case .loaded(let rounds) where rounds.isEmpty:
                note("No results yet.", SeasonStyle.zinc500)
            case .loaded(let rounds):
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 40, maximum: 40), spacing: 4)], alignment: .leading, spacing: 4) {
                    ForEach(rounds) { chip($0) }
                }
                .padding(.horizontal, 10)
                .padding(.top, 2)
                .padding(.bottom, 8)
            case .failed:
                note("Couldn't load this driver's results.", SeasonStyle.amber400)
            default:
                note("Loading results…", SeasonStyle.zinc500)
            }
        }
    }

    private func note(_ text: String, _ color: Color) -> some View {
        Text(text)
            .font(.system(size: 11))
            .foregroundStyle(color)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.bottom, 8)
    }

    private func chip(_ r: Championship.RaceResult) -> some View {
        let (border, fill, text): (Color, Color, Color) =
            r.dnf ? (SeasonStyle.red500.opacity(0.3), SeasonStyle.red500.opacity(0.1), SeasonStyle.red300)
            : r.position == 1 ? (SeasonStyle.amber400.opacity(0.4), SeasonStyle.amber400.opacity(0.15), SeasonStyle.amber200)
            : (r.position ?? 99) <= 3 ? (SeasonStyle.zinc400.opacity(0.3), SeasonStyle.zinc400.opacity(0.1), SeasonStyle.zinc100)
            : r.points > 0 ? (SeasonStyle.sky500.opacity(0.3), SeasonStyle.sky500.opacity(0.1), SeasonStyle.sky200)
            : (SeasonStyle.zinc700, SeasonStyle.zinc800.opacity(0.4), SeasonStyle.zinc400)
        let finish = r.dnf ? r.status : "P\(r.position.map(String.init) ?? "–") (from \(r.grid > 0 ? "P\(r.grid)" : "the pit lane"))"
        return VStack(spacing: 0) {
            Text(String(r.name.prefix(3)).uppercased())
                .font(.system(size: 8, weight: .medium))
                .foregroundStyle(SeasonStyle.zinc500)
            Text(r.dnf ? "DNF" : "P\(r.position.map(String.init) ?? "–")")
                .font(.timing(11, weight: .bold))
                .foregroundStyle(text)
        }
        .frame(width: 40, height: 30)
        .background(fill, in: RoundedRectangle(cornerRadius: 4))
        .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(border))
        .help("Round \(r.round) · \(r.name) · \(finish) · \(Championship.points(r.points)) pts")
    }
}

private struct StandingsConstructorRow: View {
    let constructor: Championship.ConstructorStanding
    let canWin: Bool

    var body: some View {
        let c = constructor
        HStack(spacing: 8) {
            Text("\(c.position)")
                .font(.timing(12, weight: .bold))
                .foregroundStyle(SeasonStyle.zinc500)
                .frame(width: StandingsColumns.position, alignment: .trailing)
            RoundedRectangle(cornerRadius: 2).fill(Color(hex: c.color)).frame(width: 4, height: 16)
            Text(c.name)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(SeasonStyle.zinc100)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(c.wins > 0 ? "\(c.wins)W" : "")
                .font(.timing(10))
                .foregroundStyle(SeasonStyle.zinc500)
                .frame(width: StandingsColumns.wins, alignment: .trailing)
            Text(Championship.points(c.points))
                .font(.timing(13, weight: .heavy))
                .foregroundStyle(SeasonStyle.zinc100)
                .frame(width: StandingsColumns.points, alignment: .trailing)
        }
        .padding(.horizontal, 8)
        .frame(height: 28)
        .opacity(canWin ? 1 : 0.55)
    }
}

/// Each team's engine, base and drivers, in championship order
private struct TeamRosterList: View {
    let constructors: [Championship.ConstructorStanding]

    var body: some View {
        let standing = Dictionary(constructors.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
        let order = Championship.teams2026.sorted { (standing[$0.name]?.position ?? 99) < (standing[$1.name]?.position ?? 99) }
        ForEach(order) { t in
            HStack(spacing: 10) {
                RoundedRectangle(cornerRadius: 2).fill(Color(hex: t.color)).frame(width: 4, height: 32)
                    .overlay(RoundedRectangle(cornerRadius: 2).strokeBorder(.white.opacity(0.08)))
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(t.name).font(.system(size: 13, weight: .bold)).foregroundStyle(SeasonStyle.zinc100)
                        Text(t.engine).font(.system(size: 10)).foregroundStyle(SeasonStyle.zinc500)
                    }
                    let base = Text(verbatim: "· \(t.base)").foregroundStyle(SeasonStyle.zinc600)
                    Text("\(t.drivers.joined(separator: " · ")) \(base)")
                        .font(.system(size: 11))
                        .foregroundStyle(SeasonStyle.zinc400)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                if let p = standing[t.name] {
                    VStack(alignment: .trailing, spacing: 1) {
                        Text(Championship.points(p.points)).font(.timing(13, weight: .heavy)).foregroundStyle(SeasonStyle.zinc100)
                        Text("P\(p.position)").font(.system(size: 9, weight: .semibold)).tracking(0.6).foregroundStyle(SeasonStyle.zinc500)
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(SeasonStyle.zinc900.opacity(0.4), in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(SeasonStyle.zinc800.opacity(0.7)))
        }
    }
}
