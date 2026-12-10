import Foundation

// The bundled circuits (Resources/Circuits, from the extension's src/circuits): an outline and
// facts per circuit, and for 24 of them 3D geometry baked from FastF1 laps. A port of
// src/data/circuits.ts and src/circuits/geometry-schema.ts.

/// Affine transform from raw F1 position coordinates (metres) into the normalised geometry space
struct GpsTransform: Codable, Equatable, Sendable {
    /// Official map rotation, degrees
    var rotationDeg: Double
    /// Centre subtracted after rotation, metres (rotated frame)
    var center: [Double]
    /// Metres per normalised unit (half the larger bbox extent)
    var scale: Double
    /// Pre-rotation bbox of the source telemetry, metres: [minX, maxX, minY, maxY]
    var rawBounds: [Double]
    /// Manual alignment nudge, normalised units
    var offset: [Double]?
    /// Manual scale correction, default 1
    var scaleAdjust: Double?

    var metersPerUnit: Double {
        let adj = scaleAdjust ?? 1
        return scale * (adj == 0 ? 1 : adj)
    }
}

struct GeoCorner: Codable, Equatable, Sendable {
    var label: String
    var frac: Double

    init(label: String, frac: Double) {
        self.label = label
        self.frac = frac
    }

    // Stored as ["1", 0.1532]
    init(from decoder: Decoder) throws {
        var c = try decoder.unkeyedContainer()
        if let s = try? c.decode(String.self) {
            label = s
        } else {
            label = String(try c.decode(Int.self))
        }
        frac = try c.decode(Double.self)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.unkeyedContainer()
        try c.encode(label)
        try c.encode(frac)
    }
}

struct CircuitGeometry: Codable, Equatable, Sendable {
    var id: String
    /// 240 uniform points along the lap: [x, y, z]. x/y in [-1, 1] (y up, official map
    /// orientation); z metres above the track's lowest point.
    var pts: [[Double]]
    /// Lap length, km
    var len: Double
    var elev: Double?
    /// Measured S1/S2 boundaries as lap fractions
    var sectors: [Double]?
    var corners: [GeoCorner]
    /// Major flat-out stretches as [start, end] lap fractions (end may wrap past the line)
    var overtakeZones: [[Double]]?
    var transform: GpsTransform
    var source: String?
}

struct CircuitInfo: Decodable, Sendable {
    struct Corner: Decodable, Sendable {
        var number: Int
        var name: String?
        var position: Double // percent along the lap
    }

    struct Outline: Decodable, Sendable {
        var path: String?
    }

    var id: String
    var name: String
    var shortName: String
    var location: String
    var country: String?
    var length: Double?
    var corners: [Corner]?
    var svg: Outline?
}

enum Circuits {
    /// Where the circuit files are; the app's bundle unless set (the snapshot harness sets it)
    nonisolated(unsafe) static var baseURL: URL? = Bundle.main.url(forResource: "Circuits", withExtension: nil)

    // F1 feed Meeting.Circuit.ShortName -> circuit id
    static let byShortName: [String: String] = [
        "melbourne": "albert-park",
        "sakhir": "bahrain",
        "baku": "baku",
        "catalunya": "barcelona",
        "austin": "cota",
        "hungaroring": "hungaroring",
        "imola": "imola",
        "interlagos": "interlagos",
        "jeddah": "jeddah",
        "las vegas": "las-vegas",
        "lusail": "lusail",
        "singapore": "marina-bay",
        "mexico city": "mexico-city",
        "miami": "miami",
        "monte carlo": "monaco",
        "montreal": "montreal",
        "monza": "monza",
        "spielberg": "red-bull-ring",
        "shanghai": "shanghai",
        "silverstone": "silverstone",
        "spa-francorchamps": "spa",
        "suzuka": "suzuka",
        "yas marina circuit": "yas-marina",
        "yas island": "yas-marina",
        "zandvoort": "zandvoort",
    ]

    static var ids: [String] {
        guard let base = baseURL,
              let files = try? FileManager.default.contentsOfDirectory(atPath: base.path) else { return [] }
        return files.filter { $0.hasSuffix(".json") }.map { String($0.dropLast(5)) }.sorted()
    }

    /// Stored circuit id from F1's circuit short name, else from location / meeting name words.
    /// F1's circuit name is trusted when there is one: an event can move (the 2026 "Bahrain Grand
    /// Prix" ran at Kuala Lumpur), so matching on the meeting name would draw the wrong track.
    static func id(shortName: String?, location: String?, meetingName: String? = nil) -> String? {
        let ids = self.ids
        func named(_ hay: String) -> String? {
            ids.first { hay.contains($0.replacingOccurrences(of: "-", with: " ")) }
        }
        if let short = shortName?.lowercased().trimmingCharacters(in: .whitespaces), !short.isEmpty {
            return byShortName[short] ?? named(short)
        }
        let hay = [location, meetingName].compactMap { $0 }.joined(separator: " ").lowercased()
        return hay.isEmpty ? nil : named(hay)
    }

    static func info(_ id: String) -> CircuitInfo? {
        guard let url = baseURL?.appendingPathComponent("\(id).json"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(CircuitInfo.self, from: data)
    }

    static func geometry(_ id: String) -> CircuitGeometry? {
        guard let url = baseURL?.appendingPathComponent("geometry/\(id).json"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(CircuitGeometry.self, from: data)
    }
}
