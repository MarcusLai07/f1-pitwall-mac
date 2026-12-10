import SwiftUI

/// Every driver's best sector times, ranked per sector. A port of src/widgets/InfoWidgets.tsx.
/// Each sector is its own column of rows keyed by driver, so a row glides to its new place when
/// the ranking changes, and a time that improves flashes (purple for the session best).
struct SectorLeaderboard: View {
    let store: PitwallStore

    /// The sectors' colours on the track map (MapConst.sectorColors)
    static let sectorColors = [Color(hex: "e10600"), Color(hex: "4d8bff"), Color(hex: "ffd24d")]

    var body: some View {
        let sectors = store.sectorBests
        let rows = sectors.map(\.count).max() ?? 0
        Panel {
            if rows == 0 {
                Text(store.source == .none ? "No session" : "No sector times yet")
                    .font(.f1(size: 13))
                    .foregroundStyle(Theme.muted)
                    .transition(.opacity)
            } else {
                GeometryReader { geo in
                    let fit = SectorFit(width: geo.size.width)
                    VStack(spacing: 0) {
                        header(fit)
                        ScrollView {
                            HStack(alignment: .top, spacing: 0) {
                                ForEach(0..<3, id: \.self) { i in
                                    SectorColumn(store: store, bests: sectors[i], resync: store.resync, fit: fit)
                                        .frame(width: fit.column)
                                }
                                Spacer(minLength: 0)
                            }
                        }
                        .scrollIndicators(.never)
                    }
                    // Lines between the columns, the panel's full height
                    .overlay(alignment: .leading) {
                        HStack(spacing: 0) {
                            ForEach(0..<2, id: \.self) { _ in
                                Color.clear.frame(width: fit.column - 1)
                                Theme.line.frame(width: 1)
                            }
                        }
                        .allowsHitTesting(false)
                    }
                }
                .transition(.opacity)
            }
        }
    }

    private func header(_ fit: SectorFit) -> some View {
        HStack(spacing: 0) {
            ForEach(0..<3, id: \.self) { i in
                HStack(spacing: 6) {
                    Capsule().fill(Self.sectorColors[i]).frame(width: 3, height: 11)
                    Text("SECTOR \(i + 1)")
                        .font(.f1(size: 10.5, weight: .bold))
                        .tracking(1.1)
                        .foregroundStyle(Theme.muted)
                        .lineLimit(1)
                }
                .padding(.horizontal, fit.padding)
                .frame(width: fit.column, alignment: .leading)
            }
            Spacer(minLength: 0)
        }
        .frame(height: 30)
        .overlay(alignment: .bottom) { Theme.line.frame(height: 1) }
    }
}

/// How much a column has room for: a row is padding, the rank (16 + 6), the badge, 6 and the time
/// (about 44 at 13 pt)
private struct SectorFit: Equatable {
    var column: CGFloat
    var rank: Bool
    var padding: CGFloat
    var badge: CGFloat
    var time: CGFloat

    init(width: CGFloat) {
        column = floor(width / 3)
        rank = column >= 136
        padding = column >= 136 ? 10 : column >= 110 ? 9 : 6
        badge = column >= 110 ? 40 : 34
        time = column >= 110 ? 13 : 12
    }
}

private struct SectorColumn: View {
    let store: PitwallStore
    let bests: [SectorBest]
    let resync: Int
    let fit: SectorFit

    var body: some View {
        SectorStack(rows: bests.map { SectorRow(best: $0, driver: store.driver($0.num), resync: resync, fit: fit) }, resync: resync)
            .frame(maxWidth: .infinity, alignment: .top)
    }
}

/// A sector's rows, gliding to their new places through Core Animation (see SlidingStack)
private struct SectorStack: NSViewRepresentable {
    let rows: [SectorRow]
    let resync: Int

    func makeNSView(context: Context) -> SlidingStack<SectorRow> { SlidingStack(rowHeight: SectorRow.height) }

    func updateNSView(_ view: SlidingStack<SectorRow>, context: Context) {
        let animate = !context.environment.accessibilityReduceMotion && !context.transaction.disablesAnimations
        view.update(rows, id: \.best.num, resync: resync, animate: animate) { row in
            AnyView(row.font(.f1(size: 13)).environment(\.colorScheme, .dark).ignoresSafeArea())
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: SlidingStack<SectorRow>, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 120, height: SlidingStack<SectorRow>.height(rows: rows.count, rowHeight: SectorRow.height))
    }
}

private struct SectorRow: View, Equatable {
    static let height: CGFloat = 30

    let best: SectorBest
    let driver: Driver?
    let resync: Int
    let fit: SectorFit

    static func == (a: Self, b: Self) -> Bool {
        a.best == b.best && a.driver == b.driver && a.resync == b.resync && a.fit == b.fit
    }

    @State private var flashes = 0
    @State private var flashBest = false

    /// What a flash is decided on: the time, and whether a seek came in between
    private struct Watch: Equatable {
        var value: String
        var resync: Int
    }

    var body: some View {
        let isBest = best.position == 1
        HStack(spacing: 6) {
            if fit.rank {
                RollingText(text: "\(best.position)", size: 11, weight: .bold, color: Theme.dim, alignment: .left)
                    .frame(width: 16, alignment: .leading)
            }
            ListBadge(tla: driver?.tla ?? best.num, colorHex: driver?.colorHex ?? "808080", width: fit.badge, size: fit.badge < 40 ? 10.5 : 11.5)
            Spacer(minLength: 0)
            // Rolls through Core Animation: sector bests change many times a session
            RollingText(text: best.value, size: fit.time, weight: .bold, color: isBest ? Color(hex: "c084fc") : Theme.text)
                .fixedSize()
        }
        .padding(.horizontal, fit.padding)
        .frame(height: Self.height)
        .background {
            if flashes > 0 { FlashBackground(trigger: flashes, color: flashBest ? Theme.purple : Theme.green) }
        }
        .overlay(alignment: .bottom) { Theme.line.frame(height: 1) }
        .onChange(of: Watch(value: best.value, resync: resync)) { old, new in
            // A faster time while watching; not a seek, and not a deleted lap making it slower
            guard old.resync == new.resync,
                  let was = F1Time.lapSeconds(old.value), let now = F1Time.lapSeconds(new.value), now < was
            else { return }
            flashBest = isBest
            flashes += 1
        }
    }
}
