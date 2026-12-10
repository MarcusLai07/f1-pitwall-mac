import SwiftUI

/// Every driver's best sector times, ranked per sector. A port of src/widgets/InfoWidgets.tsx.
struct SectorLeaderboard: View {
    let store: PitwallStore

    var body: some View {
        let sectors = store.sectorBests
        let rows = sectors.map(\.count).max() ?? 0
        Panel("Sector leaderboard") {
            if rows == 0 {
                Text(store.source == .none ? "No session" : "No sector times yet")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.muted)
            } else {
                GeometryReader { geo in
                    let narrow = geo.size.width < 460
                    VStack(spacing: 0) {
                        HStack(spacing: 0) {
                            ForEach(1...3, id: \.self) { n in
                                Text("SECTOR \(n)")
                                    .font(.system(size: 10.5, weight: .semibold)).tracking(0.5)
                                    .foregroundStyle(Theme.muted)
                                    .padding(.horizontal, narrow ? 6 : 10)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                        .frame(height: 22)
                        .overlay(alignment: .bottom) { Rectangle().fill(Theme.border).frame(height: 1) }
                        ScrollView {
                            LazyVStack(spacing: 0) {
                                ForEach(0..<rows, id: \.self) { r in
                                    HStack(spacing: 0) {
                                        ForEach(0..<3, id: \.self) { i in
                                            let best: SectorBest? = r < sectors[i].count ? sectors[i][r] : nil
                                            SectorBestCell(best: best, driver: best.flatMap { store.driver($0.num) }, narrow: narrow)
                                        }
                                    }
                                    .frame(height: 28)
                                    .overlay(alignment: .bottom) { Rectangle().fill(Theme.border.opacity(0.5)).frame(height: 1) }
                                }
                            }
                        }
                        .scrollIndicators(.never)
                    }
                }
            }
        }
    }
}

private struct SectorBestCell: View, Equatable {
    let best: SectorBest?
    let driver: Driver?
    let narrow: Bool

    var body: some View {
        HStack(spacing: narrow ? 5 : 8) {
            if let best {
                if !narrow {
                    Text("\(best.position)").font(.timing(11, weight: .bold)).foregroundStyle(Theme.dim).frame(width: 16, alignment: .leading)
                }
                DriverBadge(tla: driver?.tla ?? best.num, colorHex: driver?.colorHex ?? "808080")
                Spacer(minLength: 2)
                Text(best.value)
                    .font(.timing(narrow ? 12 : 13, weight: .bold))
                    .fixedSize()
                    .foregroundStyle(best.position == 1 ? Color(hex: "c084fc") : .white)
            }
        }
        .padding(.horizontal, narrow ? 6 : 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }
}
