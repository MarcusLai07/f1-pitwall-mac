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
            let d = store.driver(b.num)
            let team = d?.color ?? Color(hex: "808080")
            let accent = b.kind == .leader ? Color(hex: "e10600") : Color(hex: "7c3aed")
            HStack(spacing: 0) {
                HStack(spacing: 8) {
                    Text(b.kind == .leader ? "P1" : "⏱")
                    Text(b.label.uppercased())
                }
                .font(.system(size: 12, weight: .black))
                .tracking(0.8)
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .frame(maxHeight: .infinity)
                .background(accent)

                Rectangle().fill(team).frame(width: 6)

                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 0) {
                        Text((d?.name ?? b.num).uppercased()).font(.system(size: 14, weight: .black)).lineLimit(1)
                        Text((d?.team ?? "").uppercased()).font(.system(size: 10)).tracking(0.6).foregroundStyle(Theme.muted).lineLimit(1)
                    }
                    if let time = b.time {
                        Text(time).font(.timing(16, weight: .black)).foregroundStyle(b.kind == .leader ? .white : Color(hex: "d8b4fe"))
                    }
                    if let lap = b.lap, lap > 0 {
                        Text("LAP \(lap)").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.muted)
                    }
                    DriverBadge(tla: d?.tla ?? b.num, colorHex: d?.colorHex ?? "808080")
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Color(hex: "09090b").opacity(0.95))
            }
            .fixedSize()
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .shadow(color: .black.opacity(0.7), radius: 18, y: 6)
            .padding(.top, 10)
            .transition(.move(edge: .top).combined(with: .opacity))
            .id(b.id)
            .allowsHitTesting(false)
        }
    }
}
