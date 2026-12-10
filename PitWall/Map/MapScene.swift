import Foundation
import simd

// GPU-side records (laid out like the structs in MapShaders.swift: float4s only) and the static
// scene of one circuit, built once when the circuit changes.

struct FlatVertex {
    var pos: SIMD4<Float>
    var color: SIMD4<Float>
}

struct LineSegment {
    var a: SIMD4<Float> // xyz, distance along the line
    var b: SIMD4<Float>
    var ca: SIMD4<Float>
    var cb: SIMD4<Float>
    var style: SIMD4<Float> // width (pt), dash, gap, unused
}

struct CarInstance {
    var pos: SIMD4<Float> // world xyz, dot diameter (pt)
    var color: SIMD4<Float> // team colour, opacity
    var flags: SIMD4<Float> // selected, overtake ring, dark text, number cell
    var text: SIMD4<Float> // number font (pt), tag cell (-1 = none), tag text width (atlas px), tag font (pt)
}

struct LabelInstance {
    var pos: SIMD4<Float> // world xyz, kind (0 = beside a dot, 1 = centred chip)
    var layout: SIMD4<Float> // x offset (pt), font size (pt), cell, text width (atlas px)
    var text: SIMD4<Float>
    var bg: SIMD4<Float>
    var border: SIMD4<Float> // border colour (alpha 0 = none)
    var extra: SIMD4<Float> // overall opacity, lift (pt, up)
}

/// How a car looks this frame (positions already mapped into world space)
struct CarLook {
    var num: String
    var tla: String
    var rgb: SIMD3<Float>
    var world: SIMD3<Float>
    var position: Int // race order: the leader is drawn on top
    var inPit: Bool
    var selected: Bool
    var overtake: Bool
    var named: Bool

    // Dots keep their size on screen, so zooming in shows where across the road each car is
    static let dotPt: Float = 17
    static let dotSelectedPt: Float = 21
    static let dotPitPt: Float = 13

    var isLightColor: Bool {
        (rgb.x * 299 + rgb.y * 587 + rgb.z * 114) * 255 / 1000 > 150
    }
}

/// The static scene of a circuit: road, edges, overtake zones, grid, start line, corner numbers
struct TrackScene {
    var flat: [FlatVertex] = []
    var wall: Range<Int> = 0..<0
    var asphalt: Range<Int> = 0..<0
    var marker: Range<Int> = 0..<0
    /// Grid first (`gridCount` of them), then the track lines
    var lines: [LineSegment] = []
    var gridCount = 0
    var corners: [(label: String, world: SIMD3<Float>)] = []
    /// Track samples for framing the view
    var frameSamples: [SIMD3<Float>] = []

    init() {}

    init(path: TrackPath, metersPerUnit: Double, sectors: [Double]?, zones: [[Double]], corners: [(String, Double)]) {
        let n = path.points.count
        let halfWidth = Float(MapConst.trackWidthM / 2 / metersPerUnit)

        // Grid (GridHelper(3.4, 24))
        let size: Float = 3.4, divisions = 24
        let step = size / Float(divisions)
        for i in 0...divisions {
            let k = -size / 2 + Float(i) * step
            let c = i == divisions / 2 ? MapConst.gridMajor : MapConst.gridMinor
            lines.append(Self.segment(SIMD3(-size / 2, 0, k), SIMD3(size / 2, 0, k), c, c, width: 1))
            lines.append(Self.segment(SIMD3(k, 0, -size / 2), SIMD3(k, 0, size / 2), c, c, width: 1))
        }
        gridCount = lines.count

        // Wall: a translucent ribbon from the track down to the floor, the elevation cue
        let wallStart = flat.count
        let ws = MapConst.wallSegments
        for i in 0..<ws {
            let p0 = path.point(at: Double(i) / Double(ws)), p1 = path.point(at: Double(i + 1) / Double(ws))
            let b0 = SIMD3(p0.x, 0, p0.z), b1 = SIMD3(p1.x, 0, p1.z)
            quad(b0, p0, b1, p1, MapConst.wall)
        }
        wall = wallStart..<flat.count

        // Road: a flat strip at real width; edges as screen-width lines coloured by sector
        let asphaltStart = flat.count
        var left: [SIMD3<Float>] = [], right: [SIMD3<Float>] = [], colors: [SIMD4<Float>] = []
        for i in 0...n {
            let u = Double(i % n) / Double(n)
            let p = path.points[i % n]
            let t = path.tangents[i % n]
            let len = max((t.x * t.x + t.z * t.z).squareRoot(), 1e-6)
            let nrm = SIMD3(-t.z / len, 0, t.x / len) * halfWidth
            left.append(p + nrm)
            right.append(p - nrm)
            if let s = sectors, s.count >= 2 {
                colors.append(MapConst.sectorColors[u < s[0] ? 0 : u < s[1] ? 1 : 2])
            } else {
                colors.append(MapConst.sectorColors[0])
            }
        }
        let drop = SIMD3<Float>(0, -0.001, 0)
        for i in 0..<n {
            quad(left[i] + drop, right[i] + drop, left[i + 1] + drop, right[i + 1] + drop, MapConst.asphalt)
        }
        asphalt = asphaltStart..<flat.count
        for side in [left, right] {
            for i in 0..<n {
                lines.append(Self.segment(side[i], side[i + 1], colors[i], colors[i + 1], width: MapConst.edgePt))
            }
        }

        // Overtake zones: a green line down the middle of the road
        func zone(_ a: Double, _ b: Double) {
            guard b - a >= 0.002 else { return }
            let m = max(8, Int(((b - a) * 600).rounded()))
            var prev = path.point(at: a) + SIMD3(0, 0.0005, 0)
            for i in 1...m {
                let p = path.point(at: a + (b - a) * Double(i) / Double(m)) + SIMD3(0, 0.0005, 0)
                var c = MapConst.zoneColor
                c.w = 0.9
                lines.append(Self.segment(prev, p, c, c, width: MapConst.zonePt))
                prev = p
            }
        }
        for z in zones where z.count >= 2 {
            let a = z[0] - floor(z[0]), b = z[1] - floor(z[1])
            if b >= a { zone(a, b) } else { zone(a, 1); zone(0, b) }
        }

        // Start/finish: a white line painted across the road
        let markerStart = flat.count
        let p0 = path.point(at: 0), t0 = path.tangent(at: 0)
        let along = simd_normalize(SIMD3(t0.x, 0, t0.z)) * Float(1.5 / metersPerUnit)
        let across = SIMD3(-along.z, 0, along.x) / simd_length(along) * Float(MapConst.trackWidthM * 1.3 / 2 / metersPerUnit)
        let lift = SIMD3<Float>(0, 0.0008, 0)
        quad(p0 - along - across + lift, p0 - along + across + lift, p0 + along - across + lift, p0 + along + across + lift, SIMD4(1, 1, 1, 1))
        marker = markerStart..<flat.count

        self.corners = corners.map { label, frac in
            var p = path.point(at: frac)
            p.y += 0.07
            return (label, p)
        }
        frameSamples = (0..<160).map { path.point(at: Double($0) / 160) }
    }

    private mutating func quad(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>, _ d: SIMD3<Float>, _ color: SIMD4<Float>) {
        for p in [a, b, c, b, d, c] { flat.append(FlatVertex(pos: SIMD4(p, 1), color: color)) }
    }

    static func segment(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ ca: SIMD4<Float>, _ cb: SIMD4<Float>, width: Float, dist: (Float, Float) = (0, 0), dash: (Float, Float) = (0, 0)) -> LineSegment {
        LineSegment(a: SIMD4(a, dist.0), b: SIMD4(b, dist.1), ca: ca, cb: cb, style: SIMD4(width, dash.0, dash.1, 0))
    }

    /// The pit lane, dashed, from points in world space
    static func pitLane(_ pts: [SIMD3<Float>]) -> [LineSegment] {
        guard pts.count >= 2 else { return [] }
        var out: [LineSegment] = []
        var d: Float = 0
        for i in 1..<pts.count {
            let step = simd_distance(pts[i - 1], pts[i])
            out.append(segment(pts[i - 1], pts[i], MapConst.pitLane, MapConst.pitLane, width: 2, dist: (d, d + step), dash: (0.02, 0.012)))
            d += step
        }
        return out
    }
}
