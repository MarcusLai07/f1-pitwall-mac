import Foundation
import simd

// Fits live car positions onto the track shape. The baked GPS transform comes from FastF1 laps
// of an earlier season, and F1 sometimes changes a circuit's coordinate frame (2026 Bahrain is
// turned ~90°), so the map checks the baked transform against where cars actually drive and, if
// it's off, fits a new one (rotation, shift, optional mirror) with trimmed ICP. When nothing
// fits (a different layout) or there's no stored shape, it builds one from a live lap.
// Ports circuit3d/autoAlign.ts and circuit3d/liveTrack.ts.

typealias Pt = SIMD2<Double>

/// x' = a·x − b·y + tx, y' = b·x + a·y + ty, applied after mirroring y when `mirror`.
/// Input in metres, output in normalised geometry units.
struct Similarity: Codable, Equatable, Sendable {
    var a: Double
    var b: Double
    var tx: Double
    var ty: Double
    var mirror: Bool

    func apply(_ x: Double, _ y: Double) -> Pt {
        let yy = mirror ? -y : y
        return Pt(a * x - b * yy + tx, b * x + a * yy + ty)
    }

    /// The raw coordinates that `apply` takes to (x, y)
    func inverse(_ x: Double, _ y: Double) -> Pt {
        let u = x - tx, v = y - ty
        let det = a * a + b * b
        let yy = (-b * u + a * v) / det
        return Pt((a * u + b * v) / det, mirror ? -yy : yy)
    }

    /// The baked transform in Similarity form
    static func baked(_ t: GpsTransform) -> Similarity {
        let r = t.rotationDeg * .pi / 180
        let k = 1 / t.metersPerUnit
        let ox = t.offset?.first ?? 0
        let oy = (t.offset?.count ?? 0) > 1 ? t.offset![1] : 0
        let cx = t.center.first ?? 0
        let cy = t.center.count > 1 ? t.center[1] : 0
        return Similarity(a: cos(r) * k, b: sin(r) * k, tx: -cx * k + ox, ty: -cy * k + oy, mirror: false)
    }
}

/// What the map learned about a circuit's shape, kept per circuit and season
enum TrackFix: Codable, Equatable, Sendable {
    case aligned(Similarity)
    case live(CircuitGeometry)

    private static func key(_ k: String) -> String { "trackfix:\(k)" }

    static func load(_ k: String) -> TrackFix? {
        guard let data = UserDefaults.standard.data(forKey: key(k)) else { return nil }
        return try? JSONDecoder().decode(TrackFix.self, from: data)
    }

    func save(_ k: String) {
        if let data = try? JSONEncoder().encode(self) { UserDefaults.standard.set(data, forKey: Self.key(k)) }
    }
}

enum TrackFit {
    /// Median distance from cars to the track that counts as aligned, metres
    static let goodM = 12.0
    /// Only sample cars that moved this far since their last sample, metres
    static let movedM = 8.0
    static let checkAfter = 150
    static let fitAfter = 600

    /// Closest point on the closed polyline and the distance to it
    static func closest(_ track: [Pt], _ p: Pt) -> (point: Pt, d: Double) {
        var best = Double.infinity
        var bp = Pt.zero
        let n = track.count
        for i in 0..<n {
            let p1 = track[i], p2 = track[(i + 1) % n]
            let d = p2 - p1
            let len = simd_length_squared(d)
            var u = len > 0 ? simd_dot(p - p1, d) / len : 0
            u = min(max(u, 0), 1)
            let q = p1 + d * u
            let dd = simd_distance_squared(p, q)
            if dd < best { best = dd; bp = q }
        }
        return (bp, best.squareRoot())
    }

    private static func median(_ v: [Double]) -> Double {
        guard !v.isEmpty else { return .infinity }
        return v.sorted()[v.count >> 1]
    }

    /// Median distance (normalised units) from the mapped samples to the track
    static func alignmentError(_ sim: Similarity, _ samples: [Pt], _ track: [Pt]) -> Double {
        median(samples.map { closest(track, sim.apply($0.x, $0.y)).d })
    }

    /// Best rotation + shift (at a fixed scale) mapping source points onto matched targets
    private static func procrustes(_ src: [Pt], _ dst: [Pt], mirror: Bool, scale: Double) -> Similarity {
        let n = Double(src.count)
        var s = Pt.zero, t = Pt.zero
        for i in 0..<src.count {
            s += Pt(src[i].x, mirror ? -src[i].y : src[i].y)
            t += dst[i]
        }
        s /= n
        t /= n
        var sxx = 0.0, sxy = 0.0
        for i in 0..<src.count {
            let a = Pt(src[i].x, mirror ? -src[i].y : src[i].y) - s
            let b = dst[i] - t
            sxx += a.x * b.x + a.y * b.y
            sxy += a.x * b.y - a.y * b.x
        }
        var norm = (sxx * sxx + sxy * sxy).squareRoot()
        if norm == 0 { norm = 1 }
        let a = sxx / norm * scale, b = sxy / norm * scale
        return Similarity(a: a, b: b, tx: t.x - (a * s.x - b * s.y), ty: t.y - (b * s.x + a * s.y), mirror: mirror)
    }

    /// Trimmed ICP from a starting guess
    private static func icp(_ start: Similarity, _ samples: [Pt], _ track: [Pt], iterations: Int) -> (sim: Similarity, error: Double) {
        var sim = start
        let scale = (start.a * start.a + start.b * start.b).squareRoot()
        for _ in 0..<iterations {
            let pairs = samples.map { s -> (Pt, Pt, Double) in
                let c = closest(track, sim.apply(s.x, s.y))
                return (s, c.point, c.d)
            }
            let med = median(pairs.map(\.2))
            // Keep the closest ~60%: pit lane, run-offs and stray samples drop out
            let keep = pairs.filter { $0.2 <= max(med * 1.5, 1e-6) }
            if keep.count < 20 { break }
            let next = procrustes(keep.map(\.0), keep.map(\.1), mirror: sim.mirror, scale: scale)
            let moved = abs(next.a - sim.a) + abs(next.b - sim.b) + abs(next.tx - sim.tx) + abs(next.ty - sim.ty)
            sim = next
            if moved < 1e-6 { break }
        }
        return (sim, alignmentError(sim, samples, track))
    }

    private static func bbox(_ pts: [Pt]) -> (c: Pt, diag: Double) {
        var lo = Pt(repeating: .infinity), hi = Pt(repeating: -.infinity)
        for p in pts {
            lo = simd_min(lo, p)
            hi = simd_max(hi, p)
        }
        return ((lo + hi) / 2, simd_distance(lo, hi))
    }

    /// Every n-th of `items`, at most `max` of them, spread evenly
    static func spread<T>(_ items: [T], _ max: Int) -> [T] {
        guard items.count > max else { return items }
        let step = Double(items.count) / Double(max)
        return (0..<max).map { items[Int(Double($0) * step)] }
    }

    /// Fit samples (metres) onto the track (normalised): the baked transform plus every quarter
    /// turn, mirrored and not; keeps the best. Error is in normalised units.
    static func fit(_ samples: [Pt], _ track: [Pt], baked: Similarity) -> (sim: Similarity, error: Double) {
        let step = max(1, samples.count / 400)
        let coarse = stride(from: 0, to: samples.count, by: step).map { samples[$0] }
        let sb = bbox(samples), tb = bbox(track)
        let k = (baked.a * baked.a + baked.b * baked.b).squareRoot()
        var starts = [baked]
        for mirror in [false, true] {
            for q in 0..<4 {
                let r = Double(q) * .pi / 2
                let a = cos(r) * k, b = sin(r) * k
                let cy = mirror ? -sb.c.y : sb.c.y
                starts.append(Similarity(a: a, b: b, tx: tb.c.x - (a * sb.c.x - b * cy), ty: tb.c.y - (b * sb.c.x + a * cy), mirror: mirror))
            }
        }
        var best = (sim: baked, error: Double.infinity)
        for s in starts {
            let r = icp(s, coarse, track, iterations: 25)
            if r.error < best.error { best = r }
        }
        return icp(best.sim, samples, track, iterations: 15)
    }

    // MARK: Building a shape from a live lap

    /// First closed lap in a car's time-ordered trace (metres)
    private static func findLap(_ trace: [SIMD3<Double>]) -> ArraySlice<SIMD3<Double>>? {
        let minLapM = 2500.0, closeM = 20.0
        var i = 0
        while i < min(trace.count, 40) {
            var dist = 0.0
            var j = i + 1
            while j < trace.count {
                let a = trace[j - 1], b = trace[j]
                let step = simd_distance(SIMD2(a.x, a.y), SIMD2(b.x, b.y))
                if step > 150 { break } // a gap in the feed (pit, garage): not a clean lap
                dist += step
                if dist > minLapM && simd_distance(SIMD2(b.x, b.y), SIMD2(trace[i].x, trace[i].y)) < closeM {
                    return trace[i...j]
                }
                j += 1
            }
            i += 4
        }
        return nil
    }

    /// A geometry from one clean lap in `trace` (metres), or nil if there isn't one yet
    static func buildGeometry(id: String, trace: [SIMD3<Double>]) -> CircuitGeometry? {
        guard let lap = findLap(trace).map(Array.init) else { return nil }
        let n = 240
        var cum = [0.0]
        for i in 1..<lap.count {
            cum.append(cum[i - 1] + simd_distance(SIMD2(lap[i].x, lap[i].y), SIMD2(lap[i - 1].x, lap[i - 1].y)))
        }
        let total = cum.last!
        var raw: [SIMD3<Double>] = []
        var j = 1
        for k in 0..<n {
            let d = Double(k) / Double(n) * total
            while j < cum.count - 1 && cum[j] < d { j += 1 }
            let span = cum[j] - cum[j - 1]
            let u = span > 0 ? (d - cum[j - 1]) / span : 0
            raw.append(lap[j - 1] + (lap[j] - lap[j - 1]) * u)
        }
        // Light smoothing (closed loop) to take the jitter out of the feed
        let pts = (0..<n).map { i in (raw[(i - 1 + n) % n] + raw[i] + raw[(i + 1) % n]) / 3 }
        let xs = pts.map(\.x), ys = pts.map(\.y), zs = pts.map(\.z)
        let minX = xs.min()!, maxX = xs.max()!, minY = ys.min()!, maxY = ys.max()!, minZ = zs.min()!
        let center = [(minX + maxX) / 2, (minY + maxY) / 2]
        let scale = max(maxX - minX, maxY - minY) / 2
        guard scale > 0 else { return nil }
        var len = 0.0
        for i in 0..<n { len += simd_distance(SIMD2(pts[i].x, pts[i].y), SIMD2(pts[(i + 1) % n].x, pts[(i + 1) % n].y)) }
        return CircuitGeometry(
            id: id,
            pts: pts.map { [($0.x - center[0]) / scale, ($0.y - center[1]) / scale, $0.z - minZ] },
            len: len / 1000,
            elev: (zs.max()! - minZ).rounded(),
            sectors: nil,
            corners: [],
            overtakeZones: [],
            transform: GpsTransform(rotationDeg: 0, center: center, scale: scale, rawBounds: [minX, maxX, minY, maxY], offset: [0, 0], scaleAdjust: 1),
            source: "live positions"
        )
    }
}
