import SwiftUI

/// The season at a glance: a month grid with the race weekends marked, in your time zone, beside
/// the picked round's sessions and a countdown. Opens from the calendar button in the header. A port
/// of src/sessions/CalendarPanel.tsx.
struct CalendarPanel: View {
    static let width: CGFloat = 660

    let account: F1Account
    var schedule = SeasonSchedule.shared
    /// The picked round (meeting key); until one's picked, the next round
    @State private var selected: Int?
    /// The month shown (its first day); until one's picked, the next round's
    @State private var month: Date?

    init(account: F1Account) {
        self.account = account
    }

    var body: some View {
        let now = schedule.now()
        let year = SeasonSchedule.year(of: now)
        VStack(spacing: 0) {
            SeasonPopoverHeader(title: "Calendar", detail: "\(String(year)) season · your time")
            Divider().overlay(Theme.border)
            switch schedule.seasons[year] {
            case .loaded(let season):
                content(season.meetings, now: now)
            case .failed(let error):
                note("Couldn't load the \(String(year)) calendar. \(error.hasSuffix(".") ? error : error + ".")")
            default:
                note("Loading the \(String(year)) calendar…")
            }
        }
        .frame(width: Self.width)
        .background(Theme.panel)
        .task {
            schedule.start(account: account)
            schedule.ensure(year)
        }
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12))
            .foregroundStyle(SeasonStyle.zinc500)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(24)
    }

    @ViewBuilder private func content(_ meetings: [Meeting], now: Date) -> some View {
        // Open on the round that's next (or on now), in its month
        let next = SeasonSchedule.nextSession(meetings, now: now)
        let focus = next?.meeting ?? meetings.first { ($0.lastEnd ?? .distantPast) > now } ?? meetings.last
        let picked = selected ?? focus?.key
        let shown = month ?? CalendarMath.firstOfMonth(next?.session.start ?? focus?.start ?? now)
        HStack(alignment: .top, spacing: 0) {
            CalendarMonthGrid(meetings: meetings, month: shown, selected: picked, today: now, setMonth: { month = $0 }, pick: { selected = $0 })
                .padding(12)
                .frame(width: 272)
            Divider().overlay(Theme.border)
            CalendarRoundDetail(meetings: meetings, key: picked, schedule: schedule) { m in
                selected = m.key
                month = CalendarMath.firstOfMonth(m.sessions.first?.start ?? now)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// Local calendar days, weeks starting on Monday
private enum CalendarMath {
    static var calendar: Calendar {
        var c = Calendar.current
        c.firstWeekday = 2
        return c
    }

    /// A sortable local day: yyyymmdd
    static func dayKey(_ date: Date) -> Int {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return (c.year ?? 0) * 10_000 + (c.month ?? 0) * 100 + (c.day ?? 0)
    }

    static func firstOfMonth(_ date: Date) -> Date {
        calendar.date(from: calendar.dateComponents([.year, .month], from: date)) ?? date
    }

    /// The month's days, led by blanks back to Monday
    static func cells(_ first: Date) -> [Date?] {
        let cal = calendar
        let lead = (cal.component(.weekday, from: first) + 5) % 7
        let days = cal.range(of: .day, in: .month, for: first)?.count ?? 30
        return Array(repeating: nil, count: lead) + (0..<days).map { cal.date(byAdding: .day, value: $0, to: first) }
    }

    static let weekdays: [String] = {
        let s = Calendar.current.shortWeekdaySymbols // Sunday first
        return Array(s[1...] + s[..<1])
    }()
}

private extension Meeting {
    var lastEnd: Date? { sessions.compactMap { $0.end ?? $0.start }.max() }
    var isSprint: Bool { sessions.contains { $0.name == "Sprint" } }
}

private struct CalendarMonthGrid: View {
    let meetings: [Meeting]
    let month: Date
    let selected: Int?
    let today: Date
    let setMonth: (Date) -> Void
    let pick: (Int) -> Void

    var body: some View {
        // Which race weekend each local day belongs to, from its first session's day to its last's
        var byDay: [Int: Meeting] = [:]
        for m in meetings {
            guard let first = m.sessions.first?.start, let last = m.sessions.last?.start else { continue }
            var t = first
            let end = CalendarMath.dayKey(last)
            while CalendarMath.dayKey(t) <= end {
                byDay[CalendarMath.dayKey(t)] = m
                t = t.addingTimeInterval(86_400)
            }
        }
        let todayKey = CalendarMath.dayKey(today)
        return VStack(spacing: 0) {
            HStack {
                Button { shift(-1) } label: { Image(systemName: "chevron.left") }
                    .buttonStyle(.borderless).help("Previous month")
                Text(month.formatted(.dateTime.month(.wide).year()))
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(SeasonStyle.zinc200)
                    .frame(maxWidth: .infinity)
                Button { shift(1) } label: { Image(systemName: "chevron.right") }
                    .buttonStyle(.borderless).help("Next month")
            }
            .foregroundStyle(SeasonStyle.zinc400)
            .padding(.bottom, 8)

            HStack(spacing: 3) {
                ForEach(CalendarMath.weekdays, id: \.self) { d in
                    Text(d.uppercased())
                        .font(.system(size: 9, weight: .bold))
                        .tracking(0.6)
                        .foregroundStyle(SeasonStyle.zinc500)
                        .frame(maxWidth: .infinity)
                }
            }
            .padding(.bottom, 4)

            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 3), count: 7), spacing: 3) {
                ForEach(Array(CalendarMath.cells(month).enumerated()), id: \.offset) { _, day in
                    if let day {
                        let key = CalendarMath.dayKey(day)
                        CalendarDayCell(day: day, meeting: byDay[key], picked: byDay[key]?.key == selected, today: key == todayKey, pick: pick)
                    } else {
                        Color.clear.frame(height: 30)
                    }
                }
            }

            HStack(spacing: 12) {
                legend(Circle().fill(Theme.red).frame(width: 5, height: 5), "Race")
                legend(Circle().fill(SeasonStyle.purple400).frame(width: 5, height: 5), "Sprint weekend")
                legend(RoundedRectangle(cornerRadius: 3).strokeBorder(SeasonStyle.sky400).frame(width: 10, height: 10), "Today")
                Spacer(minLength: 0)
            }
            .padding(.top, 10)
        }
    }

    private func legend(_ mark: some View, _ text: String) -> some View {
        HStack(spacing: 4) {
            mark
            Text(text).font(.system(size: 10)).foregroundStyle(SeasonStyle.zinc500)
        }
    }

    private func shift(_ by: Int) {
        if let d = CalendarMath.calendar.date(byAdding: .month, value: by, to: month) { setMonth(d) }
    }
}

private struct CalendarDayCell: View {
    let day: Date
    let meeting: Meeting?
    let picked: Bool
    let today: Bool
    let pick: (Int) -> Void

    var body: some View {
        let isRace = meeting.map { m in
            m.sessions.contains { $0.name == "Race" && $0.start.map(CalendarMath.dayKey) == CalendarMath.dayKey(day) }
        } ?? false
        Button {
            if let meeting { pick(meeting.key) }
        } label: {
            Text("\(Calendar.current.component(.day, from: day))")
                .font(.timing(11.5, weight: picked ? .bold : .regular))
                .foregroundStyle(picked ? .white : meeting != nil ? SeasonStyle.zinc100 : SeasonStyle.zinc500)
                .frame(maxWidth: .infinity)
                .frame(height: 30)
                .background(picked ? Theme.red.opacity(0.8) : meeting != nil ? SeasonStyle.zinc800.opacity(0.8) : .clear,
                            in: RoundedRectangle(cornerRadius: 6))
                .overlay(alignment: .bottom) {
                    if isRace, let meeting {
                        Circle()
                            .fill(picked ? .white : meeting.isSprint ? SeasonStyle.purple400 : Theme.red)
                            .frame(width: 4, height: 4)
                            .padding(.bottom, 3)
                    }
                }
                .overlay {
                    if today { RoundedRectangle(cornerRadius: 6).strokeBorder(SeasonStyle.sky400) }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(meeting == nil)
        .help(meeting?.name ?? "")
    }
}

/// The picked round: its sessions in your time, each with how long until it starts
private struct CalendarRoundDetail: View {
    let meetings: [Meeting]
    let key: Int?
    let schedule: SeasonSchedule
    let pick: (Meeting) -> Void

    var body: some View {
        if let i = meetings.firstIndex(where: { $0.key == key }) {
            let meeting = meetings[i]
            // The countdowns move in minutes, so a tick every 20 s is plenty
            TimelineView(.periodic(from: .now, by: 20)) { _ in
                let now = schedule.now()
                let next = SeasonSchedule.nextSession(meetings, now: now)
                let isNext = next?.meeting.key == meeting.key
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 6) {
                        Button { pick(meetings[i - 1]) } label: { Image(systemName: "chevron.left") }
                            .buttonStyle(.borderless).disabled(i == 0).help("Previous round")
                        Text("ROUND \(i + 1)")
                            .font(.system(size: 10, weight: .bold))
                            .tracking(0.8)
                            .foregroundStyle(SeasonStyle.zinc500)
                        Button { pick(meetings[i + 1]) } label: { Image(systemName: "chevron.right") }
                            .buttonStyle(.borderless).disabled(i == meetings.count - 1).help("Next round")
                        Spacer(minLength: 8)
                        CalendarRoundState(meeting: meeting, now: now, isNext: isNext)
                    }
                    .foregroundStyle(SeasonStyle.zinc400)

                    Text(meeting.name)
                        .font(.system(size: 15, weight: .black))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .padding(.top, 8)
                    Text(subtitle(meeting))
                        .font(.system(size: 11))
                        .foregroundStyle(SeasonStyle.zinc400)
                        .lineLimit(1)
                        .padding(.top, 1)

                    if let next, isNext, !next.live, let start = next.session.start {
                        Text("\(next.session.name) \(Self.until(start.timeIntervalSince(now)))")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(SeasonStyle.amber300)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(SeasonStyle.amber400.opacity(0.1), in: RoundedRectangle(cornerRadius: 6))
                            .padding(.top, 8)
                    }

                    VStack(spacing: 4) {
                        ForEach(meeting.sessions) { CalendarSessionRow(session: $0, now: now) }
                        if meeting.sessions.isEmpty {
                            Text("No sessions listed yet.").font(.system(size: 11)).foregroundStyle(SeasonStyle.zinc500)
                        }
                    }
                    .padding(.top, 8)
                }
            }
        } else {
            Text("Pick a race weekend.")
                .font(.system(size: 12))
                .foregroundStyle(SeasonStyle.zinc500)
                .frame(maxWidth: .infinity)
                .padding(.top, 24)
        }
    }

    /// "Yas Marina Circuit · Yas Marina · 4 Dec – 6 Dec"
    private func subtitle(_ m: Meeting) -> String {
        var parts = [m.circuitShortName, m.location].compactMap { $0 }.filter { !$0.isEmpty }
        if let first = m.sessions.first?.start, let last = m.sessions.last?.start {
            parts.append("\(first.formatted(.dateTime.day().month(.abbreviated))) – \(last.formatted(.dateTime.day().month(.abbreviated)))")
        }
        return parts.joined(separator: " · ")
    }

    /// "in 12 min", "in 5 h", "in 9 days"
    static func until(_ seconds: TimeInterval) -> String {
        let m = Int((seconds / 60).rounded())
        if m < 60 { return "in \(m) min" }
        if m < 48 * 60 { return "in \(Int((Double(m) / 60).rounded())) h" }
        return "in \(Int((Double(m) / 1440).rounded())) days"
    }
}

/// Next, on now, done or upcoming
private struct CalendarRoundState: View {
    let meeting: Meeting
    let now: Date
    let isNext: Bool

    var body: some View {
        let phases = meeting.sessions.map { $0.phase(now: now) }
        let (label, fill, text): (String, Color, Color) =
            phases.contains(.live) ? ("On now", Theme.red, .white)
            : !phases.isEmpty && phases.allSatisfy({ $0 == .past }) ? ("Done", SeasonStyle.zinc800, SeasonStyle.zinc400)
            : isNext ? ("Next", SeasonStyle.sky500.opacity(0.2), SeasonStyle.sky300)
            : ("Upcoming", SeasonStyle.zinc800, SeasonStyle.zinc300)
        Text(label.uppercased())
            .font(.system(size: 9.5, weight: .black))
            .tracking(0.6)
            .foregroundStyle(text)
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(fill, in: RoundedRectangle(cornerRadius: 4))
    }
}

private struct CalendarSessionRow: View {
    let session: SessionRef
    let now: Date

    private static let clock: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()

    var body: some View {
        let phase = session.phase(now: now)
        HStack(spacing: 6) {
            badge
            Text(session.name)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(SeasonStyle.zinc200)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let start = session.start {
                Text(start.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated)))
                    .font(.timing(11))
                    .foregroundStyle(SeasonStyle.zinc400)
                    .frame(width: 80, alignment: .trailing)
                Text(Self.clock.string(from: start))
                    .font(.timing(12, weight: .bold))
                    .foregroundStyle(SeasonStyle.zinc100)
                    .frame(width: 38, alignment: .trailing)
                Group {
                    switch phase {
                    case .live: Text("LIVE").font(.system(size: 10.5, weight: .bold)).foregroundStyle(Theme.red)
                    case .past: Text("✓ done")
                    case .upcoming: Text(CalendarRoundDetail.until(start.timeIntervalSince(now)))
                    }
                }
                .font(.system(size: 10.5))
                .foregroundStyle(SeasonStyle.zinc500)
                .frame(width: 58, alignment: .trailing)
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 28)
        .background(phase == .live ? Theme.red.opacity(0.15) : SeasonStyle.zinc900.opacity(0.7), in: RoundedRectangle(cornerRadius: 6))
        .opacity(phase == .past ? 0.55 : 1)
    }

    /// FP1, SQ, Sprint, Quali, Race in their colours
    private var badge: some View {
        let name = session.name
        let (label, color, text): (String, Color, Color) =
            name.hasPrefix("Practice") ? (SeasonSchedule.shortName(name), SeasonStyle.sky500, SeasonStyle.sky300)
            : name.hasPrefix("Sprint Qualifying") || name.hasPrefix("Sprint Shootout") ? ("SQ", SeasonStyle.orange500, SeasonStyle.orange300)
            : name == "Sprint" ? ("Sprint", SeasonStyle.orange500, SeasonStyle.orange300)
            : name.hasPrefix("Qualifying") ? ("Quali", SeasonStyle.purple500, SeasonStyle.purple300)
            : name.hasPrefix("Race") ? ("Race", Theme.red, SeasonStyle.red200)
            : (SeasonSchedule.shortName(name), SeasonStyle.zinc700, SeasonStyle.zinc300)
        return Text(label.uppercased())
            .font(.system(size: 9.5, weight: .black))
            .tracking(0.6)
            .foregroundStyle(text)
            .frame(width: 54, height: 17)
            .background(color.opacity(0.15), in: RoundedRectangle(cornerRadius: 4))
            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(color.opacity(0.4)))
    }
}
