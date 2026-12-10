import Foundation
import simd

// The track's centreline in the map's world space, plus the lookups the map needs along it.
// World space matches the extension's three.js scene: x right, y up (elevation), z = -(plan y),
// so the official map orientation reads correctly from above. Ports circuit3d/geometry.ts.

enum MapConst {
    static let sectorColors: [SIMD4<Float>] = [rgb(0xE10600), rgb(0x4D8BFF), rgb(0xFFD24D)]
    static let zoneColor = rgb(0x22C55E)
    static let asphalt = rgb(0x23262D, 0.92)
    static let wall = rgb(0xE10600, 0.12)
    static let gridMajor = rgb(0x33333F)
    static let gridMinor = rgb(0x1A1A24)
    static let pitLane = rgb(0x9CA3AF, 0.6)

    static let elevExaggeration = 3.0
    static let baseLift = 0.03
    static let wallSegments = 300
    static let fallbackSamples = 240
    static let fallbackMetersPerUnit = 1200.0
    static let trackWidthM = 15.0
    static let roadSegments = 1400
    static let edgePt: Float = 2
    static let zonePt: Float = 2.5

    static func rgb(_ hex: UInt32, _ alpha: Float = 1) -> SIMD4<Float> {
        SIMD4(Float((hex >> 16) & 0xFF) / 255, Float((hex >> 8) & 0xFF) / 255, Float(hex & 0xFF) / 255, alpha)
    }
}

/// A closed Catmull-Rom curve through the control points, resampled evenly by arc length
struct TrackPath {
    /// `MapConst.roadSegments` points, evenly spaced along the lap (closed: the last joins the first)
    let points: [SIMD3<Float>]
    let tangents: [SIMD3<Float>]

    init(controlPoints pts: [SIMD3<Double>], count: Int = MapConst.roadSegments) {
        precondition(pts.count >= 3)
        // three.js CatmullRomCurve3(pts, closed, "catmullrom", 0.08)
        let tension = 0.08
        let n = pts.count
        func point(_ t: Double) -> SIMD3<Double> {
            let p = Double(n) * t
            var i = Int(floor(p))
            let w = p - Double(i)
            i = ((i % n) + n) % n
            let p0 = pts[(i - 1 + n) % n], p1 = pts[i], p2 = pts[(i + 1) % n], p3 = pts[(i + 2) % n]
            let t0 = tension * (p2 - p0)
            let t1 = tension * (p3 - p1)
            let c2 = -3 * p1 + 3 * p2 - 2 * t0 - t1
            let c3 = 2 * p1 - 2 * p2 + t0 + t1
            return p1 + t0 * w + c2 * (w * w) + c3 * (w * w * w)
        }
        // Dense parameter samples and their arc lengths, to resample evenly
        let dense = n * 24
        var samples = [SIMD3<Double>](repeating: .zero, count: dense + 1)
        var cum = [Double](repeating: 0, count: dense + 1)
        for k in 0...dense {
            samples[k] = point(Double(k) / Double(dense))
            if k > 0 { cum[k] = cum[k - 1] + simd_distance(samples[k], samples[k - 1]) }
        }
        let total = cum[dense]
        var out = [SIMD3<Float>]()
        out.reserveCapacity(count)
        var j = 1
        for k in 0..<count {
            let d = Double(k) / Double(count) * total
            while j < dense && cum[j] < d { j += 1 }
            let span = cum[j] - cum[j - 1]
            let u = span > 0 ? (d - cum[j - 1]) / span : 0
            let p = samples[j - 1] + (samples[j] - samples[j - 1]) * u
            out.append(SIMD3<Float>(p))
        }
        points = out
        tangents = (0..<count).map { i in
            let d = out[(i + 1) % count] - out[(i - 1 + count) % count]
            let l = simd_length(d)
            return l > 0 ? d / l : SIMD3(1, 0, 0)
        }
    }

    /// Point at lap fraction u (wraps)
    func point(at u: Double) -> SIMD3<Float> {
        let n = points.count
        let f = (u - floor(u)) * Double(n)
        let i = Int(f) % n
        let w = Float(f - floor(f))
        return points[i] + (points[(i + 1) % n] - points[i]) * w
    }

    func tangent(at u: Double) -> SIMD3<Float> {
        let n = tangents.count
        let i = Int((u - floor(u)) * Double(n)) % n
        return tangents[i]
    }

    /// Geometry-space points: x/y normalised plan coords (y up) → world (x, elevation, -y)
    static func controlPoints(from geo: CircuitGeometry) -> [SIMD3<Double>] {
        let mpu = geo.transform.metersPerUnit
        return geo.pts.compactMap { p in
            guard p.count >= 3 else { return nil }
            return SIMD3(p[0], (p[2] / mpu) * MapConst.elevExaggeration + MapConst.baseLift, -p[1])
        }
    }

    /// Fallback for a circuit without telemetry: the 2D SVG outline, with a gentle made-up
    /// profile for depth. SVG y-down maps straight onto world z.
    static func controlPoints(fromSVG d: String) -> [SIMD3<Double>]? {
        let raw = SVGPath.polyline(d)
        guard raw.count >= 3 else { return nil }
        // Evenly spaced samples along the outline
        var cum = [0.0]
        for i in 1..<raw.count { cum.append(cum[i - 1] + simd_distance(raw[i], raw[i - 1])) }
        let total = cum.last!
        guard total > 0 else { return nil }
        let n = MapConst.fallbackSamples
        var pts: [SIMD2<Double>] = []
        var j = 1
        for k in 0..<n {
            let dist = Double(k) / Double(n) * total
            while j < raw.count - 1 && cum[j] < dist { j += 1 }
            let span = cum[j] - cum[j - 1]
            let u = span > 0 ? (dist - cum[j - 1]) / span : 0
            pts.append(raw[j - 1] + (raw[j] - raw[j - 1]) * u)
        }
        let xs = pts.map(\.x), ys = pts.map(\.y)
        let cx = (xs.min()! + xs.max()!) / 2, cy = (ys.min()! + ys.max()!) / 2
        var scale = max(xs.max()! - xs.min()!, ys.max()! - ys.min()!) / 2
        if scale == 0 { scale = 1 }
        return pts.enumerated().map { i, p in
            let u = Double(i) / Double(n) * .pi * 2
            let z = 8 * (1 + sin(u * 2 + 1) * sin(u + 0.5))
            return SIMD3((p.x - cx) / scale, (z / MapConst.fallbackMetersPerUnit) * MapConst.elevExaggeration + MapConst.baseLift, (p.y - cy) / scale)
        }
    }
}

/// Nearest-sample elevation lookup, for keeping cars on the road surface. Runs per car per frame,
/// so each car keeps a hint (its last sample index); a full scan only happens after a jump.
struct ElevationSampler {
    private let xz: [SIMD2<Float>]
    private let y: [Float]

    init(path: TrackPath, samples: Int = 240) {
        var xz = [SIMD2<Float>](), y = [Float]()
        for i in 0..<samples {
            let p = path.point(at: Double(i) / Double(samples))
            xz.append(SIMD2(p.x, p.z))
            y.append(p.y)
        }
        self.xz = xz
        self.y = y
    }

    func elevation(x: Float, z: Float, hint: inout Int) -> Float {
        let q = SIMD2(x, z)
        let n = xz.count
        var best = -1
        var bestD = Float.infinity
        if hint >= 0 {
            for o in -6...6 {
                let i = (hint + o + n) % n
                let d = simd_distance_squared(xz[i], q)
                if d < bestD { bestD = d; best = i }
            }
        }
        if best < 0 || bestD > 0.05 * 0.05 {
            for i in 0..<n {
                let d = simd_distance_squared(xz[i], q)
                if d < bestD { bestD = d; best = i }
            }
        }
        hint = best
        return y[best]
    }
}

/// Reads the M/L/Z outlines in the circuit files (enough for those; curves are flattened to their end points)
enum SVGPath {
    static func polyline(_ d: String) -> [SIMD2<Double>] {
        var out: [SIMD2<Double>] = []
        var nums: [Double] = []
        var cur = ""
        func flush() {
            if let v = Double(cur) { nums.append(v) }
            cur = ""
        }
        for ch in d {
            if ch.isNumber || ch == "." || (ch == "-" && cur.isEmpty) || (ch == "e" && !cur.isEmpty) {
                cur.append(ch)
            } else if ch == "-" {
                flush()
                cur = "-"
            } else {
                flush()
            }
        }
        flush()
        var i = 0
        while i + 1 < nums.count {
            out.append(SIMD2(nums[i], nums[i + 1]))
            i += 2
        }
        return out
    }
}
