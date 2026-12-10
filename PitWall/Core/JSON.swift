import Foundation

/// F1's live-timing topics are loose JSON that arrives as a snapshot and then as patches.
/// They're kept as this tree and merged the way the feed means them (see `merge`).
enum JSON: Equatable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSON])
    case object([String: JSON])

    // MARK: Parsing

    /// Parses JSON text. JSONSerialization does the parsing (it's fast); this only converts.
    static func parse(_ data: Data) throws -> JSON {
        let any = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        return JSON(any: any)
    }

    static func parse(_ text: String) throws -> JSON {
        try parse(Data(text.utf8))
    }

    init(any: Any) {
        switch any {
        case let n as NSNumber:
            if CFGetTypeID(n) == CFBooleanGetTypeID() {
                self = .bool(n.boolValue)
            } else {
                self = .number(n.doubleValue)
            }
        case let s as String:
            self = .string(s)
        case let a as [Any]:
            self = .array(a.map(JSON.init(any:)))
        case let d as [String: Any]:
            var out = [String: JSON](minimumCapacity: d.count)
            for (k, v) in d { out[k] = JSON(any: v) }
            self = .object(out)
        default:
            self = .null
        }
    }

    // MARK: Reading

    subscript(key: String) -> JSON? {
        if case .object(let o) = self { return o[key] }
        // F1 sometimes sends lists as objects keyed by index, and the other way round
        if case .array(let a) = self, let i = Int(key), a.indices.contains(i) { return a[i] }
        return nil
    }

    subscript(index: Int) -> JSON? {
        if case .array(let a) = self { return a.indices.contains(index) ? a[index] : nil }
        if case .object(let o) = self { return o[String(index)] }
        return nil
    }

    var string: String? {
        switch self {
        case .string(let s): return s
        case .number(let n): return n == n.rounded() ? String(Int(n)) : String(n)
        case .bool(let b): return b ? "true" : "false"
        default: return nil
        }
    }

    /// A number, also from numeric strings ("12.5")
    var double: Double? {
        switch self {
        case .number(let n): return n
        case .string(let s): return Double(s)
        case .bool(let b): return b ? 1 : 0
        default: return nil
        }
    }

    var int: Int? { double.map { Int($0) } }

    var bool: Bool? {
        switch self {
        case .bool(let b): return b
        case .number(let n): return n != 0
        case .string(let s): return s == "true" ? true : s == "false" ? false : nil
        default: return nil
        }
    }

    var object: [String: JSON]? {
        if case .object(let o) = self { return o }
        return nil
    }

    /// Elements in order, whether F1 sent a list or an object keyed "0", "1", ...
    var list: [JSON] {
        switch self {
        case .array(let a): return a
        case .object(let o):
            return o.compactMap { k, v in Int(k).map { ($0, v) } }.sorted { $0.0 < $1.0 }.map(\.1)
        default: return []
        }
    }

    var isNull: Bool { self == .null }

    // MARK: Merging F1's patches

    /// Keys whose lists the feed patches by index ({"3": {...}}) rather than replacing whole
    static let arrayKeys: Set<String> = ["Sectors", "Segments", "BestLapTimes", "Stats", "Stints", "Messages", "Captures", "Series", "BestSectors"]

    /// Applies one patch. A port of the extension's `merge` (src/data/archive.ts).
    static func merge(_ base: JSON?, _ patch: JSON, key: String? = nil) -> JSON {
        guard case .object(let p) = patch else { return patch }

        var baseIsArray = false
        if case .array = base { baseIsArray = true }
        let startsArray = base == nil && key.map { arrayKeys.contains($0) } == true && p.keys.allSatisfy { Int($0) != nil }
        if baseIsArray || startsArray {
            var out: [JSON] = []
            if case .array(let a) = base { out = a }
            for (k, v) in p {
                guard let i = Int(k), i >= 0 else { continue }
                if i >= out.count { out.append(contentsOf: repeatElement(.null, count: i - out.count + 1)) }
                let prev = out[i]
                out[i] = merge(prev == .null ? nil : prev, v)
            }
            return .array(out)
        }

        var out: [String: JSON] = [:]
        if case .object(let o) = base { out = o }
        for (k, v) in p where k != "_deleted" {
            out[k] = merge(out[k], v, key: k)
        }
        if case .array(let deleted) = p["_deleted"] {
            for d in deleted {
                if let k = d.string { out.removeValue(forKey: k) }
            }
        }
        return .object(out)
    }
}

/// The topics, as merged so far. Position and CarData aren't kept here (see `TelemetryBuffers`).
typealias LiveState = [String: JSON]

// MARK: - Times

enum F1Time {
    private static let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private static let isoNoFraction: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    /// F1's UTC timestamps, as epoch milliseconds. They come with or without a "Z" and with up to
    /// seven fractional digits ("2024-10-27T19:03:12.0581234Z").
    static func parseUtc(_ s: String?) -> Double? {
        guard var s, !s.isEmpty else { return nil }
        if !s.hasSuffix("Z") && !s.contains("+") { s += "Z" }
        // ISO8601DateFormatter only reads up to three fractional digits
        if let dot = s.firstIndex(of: "."), let end = s[dot...].firstIndex(where: { !$0.isNumber && $0 != "." }) {
            let digits = s[s.index(after: dot)..<end]
            if digits.count > 3 { s = String(s[..<s.index(dot, offsetBy: 4)]) + String(s[end...]) }
        }
        if let d = iso.date(from: s) ?? isoNoFraction.date(from: s) {
            return d.timeIntervalSince1970 * 1000
        }
        return nil
    }

    /// "1:23.456" / "23.456" / "+1.234" → seconds
    static func lapSeconds(_ s: String?) -> Double? {
        guard let s = s?.trimmingCharacters(in: CharacterSet(charactersIn: "+ ")), !s.isEmpty else { return nil }
        let parts = s.split(separator: ":")
        var total = 0.0
        for p in parts {
            guard let v = Double(p) else { return nil }
            total = total * 60 + v
        }
        return total
    }

    /// "01:23:45" → seconds
    static func hms(_ s: String?) -> Double? {
        guard let s else { return nil }
        let parts = s.split(separator: ":").compactMap { Double($0) }
        guard !parts.isEmpty else { return nil }
        return parts.reduce(0) { $0 * 60 + $1 }
    }

    static func nowMs() -> Double { Date().timeIntervalSince1970 * 1000 }
}
