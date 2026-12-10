import SwiftUI

/// The extension's palette (src/styles.css, lib/format.ts)
enum Theme {
    static let background = Color(hex: "0a0a0b")
    static let panel = Color(hex: "111113")
    static let secondary = Color(hex: "1c1c1f")
    static let border = Color(hex: "27272a")
    static let muted = Color(hex: "a1a1aa")
    static let dim = Color(hex: "71717a")
    static let faint = Color(hex: "3f3f46")
    static let red = Color(hex: "e10600")

    static let purple = Color(hex: "a855f7") // session best
    static let green = Color(hex: "22c55e") // personal best
    static let yellow = Color(hex: "eab308")
    static let amber = Color(hex: "f59e0b")

    static func tyre(_ compound: String) -> Color {
        switch compound {
        case "SOFT": Color(hex: "ff0000")
        case "MEDIUM": Color(hex: "ffd700")
        case "HARD": .white
        case "INTERMEDIATE": Color(hex: "43b02a")
        case "WET": Color(hex: "0067ad")
        default: dim
        }
    }

    static func tyreShort(_ compound: String) -> String {
        switch compound {
        case "SOFT": "S"
        case "MEDIUM": "M"
        case "HARD": "H"
        case "INTERMEDIATE": "I"
        case "WET": "W"
        default: "?"
        }
    }

    /// Mini-sector segment status codes from the feed
    static func segment(_ status: Int) -> Color {
        switch status {
        case 2048: yellow
        case 2049: green
        case 2051: purple
        case 2064: Color(hex: "6b7280") // pit lane
        default: faint
        }
    }

    static func trackStatus(_ code: String?) -> (label: String, color: Color)? {
        switch code {
        case "1": ("Track Clear", green)
        case "2": ("Yellow Flag", yellow)
        case "3": ("Flag", yellow)
        case "4": ("Safety Car", amber)
        case "5": ("Red Flag", Color(hex: "ef4444"))
        case "6": ("VSC Deployed", amber)
        case "7": ("VSC Ending", amber)
        default: nil
        }
    }

    static func isLight(_ hex: String) -> Bool {
        let v = UInt32(hex.trimmingCharacters(in: CharacterSet(charactersIn: "#")), radix: 16) ?? 0
        let r = Double((v >> 16) & 0xff), g = Double((v >> 8) & 0xff), b = Double(v & 0xff)
        return (r * 299 + g * 587 + b * 114) / 1000 > 150
    }
}

enum Format {
    /// ms → "1:02:03" / "02:03"
    static func duration(_ ms: Double?) -> String {
        guard let ms, ms.isFinite else { return "--:--" }
        let total = max(0, Int(ms / 1000))
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%02d:%02d", m, s)
    }

    static func lap(_ seconds: Double?) -> String {
        guard let seconds else { return "" }
        let mins = Int(seconds / 60)
        let secs = seconds - Double(mins * 60)
        return mins > 0 ? String(format: "%d:%06.3f", mins, secs) : String(format: "%.3f", secs)
    }

    /// "-05:00:00" → seconds
    static func gmtOffset(_ s: String?) -> Double {
        guard let s, !s.isEmpty else { return 0 }
        let negative = s.hasPrefix("-")
        let parts = s.trimmingCharacters(in: CharacterSet(charactersIn: "+-")).split(separator: ":").compactMap { Double($0) }
        guard parts.count >= 2 else { return 0 }
        let secs = parts[0] * 3600 + parts[1] * 60 + (parts.count > 2 ? parts[2] : 0)
        return negative ? -secs : secs
    }

    private static let hms: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        f.timeZone = TimeZone(identifier: "UTC")
        return f
    }()

    /// Wall-clock time at the track
    static func trackClock(_ epochMs: Double, offset: Double) -> String {
        guard epochMs.isFinite else { return "--:--:--" }
        return hms.string(from: Date(timeIntervalSince1970: epochMs / 1000 + offset))
    }

    static func localClock(_ epochMs: Double) -> String {
        Date(timeIntervalSince1970: epochMs / 1000).formatted(date: .omitted, time: .standard)
    }
}

/// A rounded dark panel. Most panels have no title: their own column headers say what they are.
struct Panel<Content: View, Accessory: View>: View {
    let title: String?
    @ViewBuilder var accessory: () -> Accessory
    @ViewBuilder var content: () -> Content

    init(_ title: String? = nil, @ViewBuilder accessory: @escaping () -> Accessory = { EmptyView() }, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.accessory = accessory
        self.content = content
    }

    var body: some View {
        VStack(spacing: 0) {
            if let title {
                HStack(spacing: 8) {
                    Text(title.uppercased())
                        .font(.f1(size: 10.5, weight: .bold))
                        .tracking(1.1)
                        .foregroundStyle(Theme.muted)
                    Spacer(minLength: 0)
                    accessory()
                }
                .padding(.horizontal, 12)
                .frame(height: 30)
                Rectangle().fill(Theme.line).frame(height: 1)
            }
            content()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(PanelBackground())
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.border.opacity(0.9), lineWidth: 1))
    }
}

/// A panel's fill: a faint fall from top to bottom and a lit top edge
struct PanelBackground: View {
    var body: some View {
        LinearGradient(colors: [Theme.panelTop, Theme.panelBottom], startPoint: .top, endPoint: .bottom)
            .overlay(alignment: .top) {
                LinearGradient(colors: [Color.white.opacity(0.05), .clear], startPoint: .top, endPoint: .bottom).frame(height: 1)
            }
    }
}

/// Team-coloured TLA badge
struct DriverBadge: View {
    let tla: String
    let colorHex: String
    var size: CGFloat = 12

    var body: some View {
        Text(tla)
            .font(.f1(size: size, weight: .bold))
            .tracking(0.3)
            .foregroundStyle(Theme.isLight(colorHex) ? .black : .white)
            .padding(.horizontal, 5)
            .padding(.vertical, 0.5)
            .background(Color(hex: colorHex).gradient, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
    }
}
