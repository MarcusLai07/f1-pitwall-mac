import Observation
import SwiftUI

// F1 TV-style banners at the top of the track map: a new fastest lap (provisional pole in Q3)
// and, in races, a new leader. They only fire for changes seen while watching, not on load,
// a new session or a replay seek, and a fastest lap only when the session best actually
// improves (a deleted lap makes it slower and stays quiet). A port of src/widgets/MapBanners.tsx.

struct Banner: Equatable, Identifiable {
    enum Kind { case fastest, pole, leader }
    var id: Int
    var kind: Kind
    var num: String
    var time: String?
    var lap: Int?

    var label: String {
        switch kind {
        case .fastest: "Fastest lap"
        case .pole: "Provisional pole"
        case .leader: "New leader"
        }
    }
}

/// Watches the timing for banners and shows them one at a time
@MainActor
@Observable
final class BannerFeed {
    static let showSeconds = 4.5

    /// The banner on screen
    private(set) var current: Banner?

    @ObservationIgnored private var queue: [Banner] = []
    @ObservationIgnored private var nextId = 1
    @ObservationIgnored private var prev: (session: String?, best: Double?, leader: String?)?
    @ObservationIgnored private var timer: Task<Void, Never>?

    func update(_ store: PitwallStore, jump: Bool) {
        let state = store.state
        let kind = store.timing.kind
        let session = state["SessionInfo"]?["Path"]?.string ?? state["SessionInfo"]?["Key"]?.int.map(String.init)
        var fastest: Banner?
        for (num, line) in state["TimingStats"]?["Lines"]?.object ?? [:] {
            let pb = line["PersonalBestLapTime"]
            if pb?["Position"]?.int == 1, let value = pb?["Value"]?.string, !value.isEmpty {
                fastest = Banner(id: 0, kind: .fastest, num: num, time: value, lap: pb?["Lap"]?.int)
            }
        }
        let leader = kind == .race ? store.timing.rows.first(where: { $0.position == 1 })?.num : nil
        let best = F1Time.lapSeconds(fastest?.time)

        // Only changes between two states of the same session, with no seek in between
        if !jump, let p = prev, p.session == session {
            var add: [Banner] = []
            if var f = fastest, let best, let was = p.best, best < was - 0.0005 {
                f.id = takeId()
                if kind == .qualifying && store.timing.part == 3 { f.kind = .pole }
                add.append(f)
            }
            if let leader, let was = p.leader, leader != was {
                add.append(Banner(id: takeId(), kind: .leader, num: leader))
            }
            if !add.isEmpty {
                queue = Array((queue + add).suffix(3))
                if current == nil { showNext() }
            }
        }
        if jump {
            queue.removeAll()
            timer?.cancel()
            if current != nil { current = nil }
        }
        prev = (session, best, leader)
    }

    private func takeId() -> Int {
        defer { nextId += 1 }
        return nextId
    }

    private func showNext() {
        current = queue.isEmpty ? nil : queue.removeFirst()
        guard current != nil else { return }
        timer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.showSeconds))
            guard !Task.isCancelled else { return }
            self?.showNext()
        }
    }
}

/// The banner over the top of the map
struct MapBannerView: View {
    let store: PitwallStore

    var body: some View {
        if let b = store.banners.current {
            BannerCard(banner: b, driver: store.driver(b.num))
                .id(b.id)
                // The card drops in and back out by itself (see BannerCard), so it has no transition of its own
                .transition(.identity)
                .allowsHitTesting(false)
        }
    }
}

/// One banner. Like the extension's (src/styles.css, map-banner), it drops in from above the map,
/// stays, and rises back out just before the next one, over `BannerFeed.showSeconds`.
struct BannerCard: View {
    let banner: Banner
    let driver: Driver?

    @State private var shown = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    // The extension's cubic-bezier(0.2, 0.8, 0.2, 1): 8% of 4.5 s in, the last 10% out
    private static let dropIn = Animation.timingCurve(0.2, 0.8, 0.2, 1, duration: BannerFeed.showSeconds * 0.08)
    private static let riseOut = Animation.timingCurve(0.2, 0.8, 0.2, 1, duration: BannerFeed.showSeconds * 0.1)

    var body: some View {
        card
            .padding(.top, 12)
            .offset(y: shown || reduceMotion ? 0 : -72)
            .opacity(shown ? 1 : 0)
            .task(id: banner.id) {
                withAnimation(Self.dropIn) { shown = true }
                try? await Task.sleep(for: .seconds(BannerFeed.showSeconds * 0.9))
                guard !Task.isCancelled else { return }
                withAnimation(Self.riseOut) { shown = false }
            }
    }

    private var card: some View {
        let team = driver?.color ?? Color(hex: "808080")
        let leader = banner.kind == .leader
        let accent = leader ? Theme.red : Color(hex: "7c3aed")
        return HStack(spacing: 0) {
            HStack(spacing: 8) {
                if leader {
                    Text("P1").font(.f1(size: 13, weight: .black))
                } else {
                    Image(systemName: "stopwatch.fill").font(.system(size: 12, weight: .bold))
                }
                Text(banner.label.uppercased())
                    .font(.f1(size: 12, weight: .black))
                    .tracking(0.9)
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 12)
            .frame(maxHeight: .infinity)
            .background {
                LinearGradient(colors: [accent, accent.opacity(0.82)], startPoint: .top, endPoint: .bottom)
                    .overlay { LightSweep(color: .white, period: 2.2) }
            }

            Rectangle().fill(team).frame(width: 6)

            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 0) {
                    Text((driver?.name ?? banner.num).uppercased())
                        .font(.f1(size: 14, weight: .black))
                        .tracking(0.4)
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text((driver?.team ?? "").uppercased())
                        .font(.f1(size: 10, weight: .semibold))
                        .tracking(0.8)
                        .foregroundStyle(Theme.muted)
                        .lineLimit(1)
                }
                if let time = banner.time {
                    Text(time)
                        .font(.timing(16, weight: .black))
                        .foregroundStyle(leader ? .white : Color(hex: "d8b4fe"))
                }
                if let lap = banner.lap, lap > 0 {
                    Text("LAP \(lap)")
                        .font(.f1(size: 11, weight: .bold))
                        .tracking(0.6)
                        .foregroundStyle(Theme.muted)
                }
                DriverBadge(tla: driver?.tla ?? banner.num, colorHex: driver?.colorHex ?? "808080")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(Color(hex: "09090b").opacity(0.95))
        }
        .fixedSize()
        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Color.white.opacity(0.08), lineWidth: 1))
        .shadow(color: .black.opacity(0.7), radius: 18, y: 6)
    }
}
