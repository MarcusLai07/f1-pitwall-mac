import Foundation

// Shared decoding for F1's feed and archive: the compressed .z topics (base64 raw deflate),
// the archive's line format, fast UTC timestamps, and Position / CarData frames.

enum Decode {
    // MARK: .z payloads

    /// Base64 raw-deflate → the JSON bytes inside. NSData's `.zlib` is raw DEFLATE (RFC 1951), which
    /// is what F1 sends.
    static func inflate(base64 b64: String) -> Data? {
        var s = b64
        let rem = s.utf8.count % 4
        if rem == 2 { s += "==" } else if rem == 3 { s += "=" }
        guard let packed = Data(base64Encoded: s, options: .ignoreUnknownCharacters) else { return nil }
        return try? (packed as NSData).decompressed(using: .zlib) as Data
    }

    // MARK: Times

    /// "2024-10-27T19:03:12.0581234Z" (or without the Z, or with fewer fractional digits) → epoch ms.
    /// Hand-parsed: the archive has tens of thousands of these per session.
    static func utc(_ s: String) -> Double? {
        var u = s.utf8.makeIterator()
        func digits(_ n: Int) -> Int? {
            var v = 0
            for _ in 0..<n {
                guard let c = u.next(), c >= 48, c <= 57 else { return nil }
                v = v * 10 + Int(c - 48)
            }
            return v
        }
        func expect(_ ch: UInt8) -> Bool { u.next() == ch }
        guard let y = digits(4), expect(45), let mo = digits(2), expect(45), let d = digits(2) else { return nil }
        guard let t = u.next(), t == 84 || t == 32 else { return F1Time.parseUtc(s) }
        guard let h = digits(2), expect(58), let mi = digits(2), expect(58), let sec = digits(2) else { return F1Time.parseUtc(s) }
        var ms = 0.0
        if let next = u.next() {
            if next == 46 { // '.'
                var scale = 100.0
                while let c = u.next() {
                    if c >= 48 && c <= 57 {
                        ms += Double(c - 48) * scale
                        scale /= 10
                    } else if c == 90 || c == 122 { // Z
                        break
                    } else {
                        return F1Time.parseUtc(s) // an offset: leave it to the formatter
                    }
                }
            } else if next != 90 && next != 122 {
                return F1Time.parseUtc(s)
            }
        }
        let days = daysFromCivil(y, mo, d)
        return Double(((days * 24 + h) * 60 + mi) * 60 + sec) * 1000 + ms
    }

    /// Days since 1970-01-01 (Howard Hinnant's algorithm)
    private static func daysFromCivil(_ y0: Int, _ m: Int, _ d: Int) -> Int {
        let y = m <= 2 ? y0 - 1 : y0
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let doy = (153 * (m + (m > 2 ? -3 : 9)) + 2) / 5 + d - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        return era * 146097 + doe - 719468
    }

    /// "-05:00:00" → -18_000_000 ms
    static func gmtOffset(_ s: String?) -> Double {
        guard var s, !s.isEmpty else { return 0 }
        var sign = 1.0
        if s.hasPrefix("-") { sign = -1; s.removeFirst() } else if s.hasPrefix("+") { s.removeFirst() }
        let parts = s.split(separator: ":").compactMap { Double($0) }
        guard parts.count >= 2 else { return 0 }
        return sign * (parts[0] * 3600 + parts[1] * 60 + (parts.count > 2 ? parts[2] : 0)) * 1000
    }

    // MARK: Archive lines

    /// One line of a .jsonStream file: the time since the archive started ("HH:MM:SS.mmm"), then a
    /// JSON patch. Calls `body` with (ms offset, byte range of the JSON).
    static func streamLines(_ data: Data, _ body: (Double, Range<Int>) -> Void) {
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            let p = raw.bindMemory(to: UInt8.self)
            let n = p.count
            var pos = 0
            // UTF-8 byte order mark
            if n >= 3 && p[0] == 0xEF && p[1] == 0xBB && p[2] == 0xBF { pos = 3 }
            while pos < n {
                var nl = pos
                while nl < n && p[nl] != 10 { nl += 1 }
                var end = nl
                while end > pos && (p[end - 1] == 13 || p[end - 1] == 32) { end -= 1 }
                var i = pos
                while i < end && p[i] == 32 { i += 1 }
                pos = nl + 1
                // H+:MM:SS.fff
                var h = 0, hd = 0
                while i < end, p[i] >= 48, p[i] <= 57 { h = h * 10 + Int(p[i] - 48); i += 1; hd += 1 }
                guard hd > 0, i + 6 < end, p[i] == 58 else { continue }
                func two(_ at: Int) -> Int? {
                    let a = p[at], b = p[at + 1]
                    guard a >= 48, a <= 57, b >= 48, b <= 57 else { return nil }
                    return Int(a - 48) * 10 + Int(b - 48)
                }
                guard let m = two(i + 1), p[i + 3] == 58, let s = two(i + 4), p[i + 6] == 46 else { continue }
                i += 7
                var frac = 0, fd = 0
                while i < end, p[i] >= 48, p[i] <= 57 {
                    if fd < 3 { frac = frac * 10 + Int(p[i] - 48) }
                    fd += 1
                    i += 1
                }
                guard fd > 0 else { continue }
                while fd < 3 { frac *= 10; fd += 1 }
                let at = Double(((h * 60 + m) * 60 + s) * 1000 + frac)
                if i < end { body(at, i..<end) }
            }
        }
    }

    // MARK: Position / CarData

    /// The body of a .z line or feed message is a JSON string holding the base64 payload
    static func zPayload(_ json: Data) -> String? {
        guard json.count >= 2, json.first == 34, json.last == 34 else {
            return (try? JSONSerialization.jsonObject(with: json, options: [.fragmentsAllowed])) as? String
        }
        // Base64 has nothing to escape, so the quotes can simply go
        return String(decoding: json.dropFirst().dropLast(), as: UTF8.self)
    }

    /// Calls `body` for each frame in an inflated Position.z payload: time, then each car's entry
    static func positionFrames(_ inflated: Data, _ body: (Double, [String: Any]) -> Void) {
        guard let root = try? JSONSerialization.jsonObject(with: inflated) as? [String: Any],
              let frames = root["Position"] as? [[String: Any]] else { return }
        for f in frames {
            guard let ts = f["Timestamp"] as? String, let t = utc(ts), let entries = f["Entries"] as? [String: Any] else { continue }
            body(t, entries)
        }
    }

    static func carFrames(_ inflated: Data, _ body: (Double, [String: Any]) -> Void) {
        guard let root = try? JSONSerialization.jsonObject(with: inflated) as? [String: Any],
              let frames = root["Entries"] as? [[String: Any]] else { return }
        for f in frames {
            guard let ts = f["Utc"] as? String, let t = utc(ts), let cars = f["Cars"] as? [String: Any] else { continue }
            body(t, cars)
        }
    }

    /// (status 1 on track / 2 off, X, Y, Z) from one Position entry, F1's raw units
    static func positionEntry(_ any: Any) -> (status: Int32, x: Int32, y: Int32, z: Int32)? {
        guard let e = any as? [String: Any] else { return nil }
        let status: Int32 = (e["Status"] as? String) == "OnTrack" ? 1 : 2
        return (status, int32(e["X"]), int32(e["Y"]), int32(e["Z"]))
    }

    /// (rpm, speed, gear, throttle, brake) from one CarData entry's channels, raw
    static func carEntry(_ any: Any) -> (rpm: Int32, speed: Int32, gear: Int32, throttle: Int32, brake: Int32)? {
        guard let c = any as? [String: Any], let ch = c["Channels"] as? [String: Any] else { return nil }
        return (int32(ch["0"]), int32(ch["2"]), int32(ch["3"]), int32(ch["4"]), int32(ch["5"]))
    }

    private static func int32(_ any: Any?) -> Int32 {
        if let n = any as? NSNumber { return Int32(truncatingIfNeeded: n.int64Value) }
        if let s = any as? String, let v = Double(s) { return Int32(v) }
        return 0
    }

    /// Raw channel values → a buffer sample, with the extension's rules: 104 on a pedal means no
    /// reading (car in the garage), not full throttle or brake; the brake is otherwise on/off.
    static func carSample(rpm: Int32, speed: Int32, gear: Int32, throttle: Int32, brake: Int32)
        -> (rpm: Float, speed: Float, gear: Int8, throttle: Float, brake: Float) {
        let thr: Float = throttle > 100 ? 0 : Float(throttle)
        let brk: Float = brake > 100 ? 0 : (brake != 0 ? 100 : 0)
        return (Float(rpm), Float(speed), Int8(clamping: gear), thr, brk)
    }

    /// One Position frame for the buffers, from parsed entries
    static func positionFrame(_ t: Double, _ entries: [String: Any]) -> PositionFrame {
        var out: [(num: String, x: Float, y: Float, z: Float, onTrack: Bool)] = []
        out.reserveCapacity(entries.count)
        for (num, any) in entries {
            guard let e = positionEntry(any) else { continue }
            out.append((num, Float(e.x), Float(e.y), Float(e.z), e.status == 1))
        }
        return PositionFrame(t: t, entries: out)
    }

    static func carDataFrame(_ t: Double, _ cars: [String: Any]) -> CarDataFrame {
        var out: [(num: String, rpm: Float, speed: Float, gear: Int8, throttle: Float, brake: Float)] = []
        out.reserveCapacity(cars.count)
        for (num, any) in cars {
            guard let c = carEntry(any) else { continue }
            let s = carSample(rpm: c.rpm, speed: c.speed, gear: c.gear, throttle: c.throttle, brake: c.brake)
            out.append((num, s.rpm, s.speed, s.gear, s.throttle, s.brake))
        }
        return CarDataFrame(t: t, cars: out)
    }
}
