import SwiftUI

/// The extension's Tailwind shades used by the calendar, championship and header look-ahead
enum SeasonStyle {
    static let zinc100 = Color(hex: "f4f4f5")
    static let zinc200 = Color(hex: "e4e4e7")
    static let zinc300 = Color(hex: "d4d4d8")
    static let zinc400 = Color(hex: "a1a1aa")
    static let zinc500 = Color(hex: "71717a")
    static let zinc600 = Color(hex: "52525b")
    static let zinc700 = Color(hex: "3f3f46")
    static let zinc800 = Color(hex: "27272a")
    static let zinc900 = Color(hex: "18181b")
    static let sky200 = Color(hex: "bae6fd")
    static let sky300 = Color(hex: "7dd3fc")
    static let sky400 = Color(hex: "38bdf8")
    static let sky500 = Color(hex: "0ea5e9")
    static let amber200 = Color(hex: "fde68a")
    static let amber300 = Color(hex: "fcd34d")
    static let amber400 = Color(hex: "fbbf24")
    static let red200 = Color(hex: "fecaca")
    static let red300 = Color(hex: "fca5a5")
    static let red500 = Color(hex: "ef4444")
    static let orange300 = Color(hex: "fdba74")
    static let orange500 = Color(hex: "f97316")
    static let purple300 = Color(hex: "d8b4fe")
    static let purple400 = Color(hex: "c084fc")
    static let purple500 = Color(hex: "a855f7")
}

/// A popover's title row: the title in small caps, a detail beside it, and controls on the right
struct SeasonPopoverHeader<Trailing: View>: View {
    let title: String
    var detail: String?
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(spacing: 10) {
            Text(title.uppercased())
                .font(.system(size: 12, weight: .bold))
                .tracking(0.8)
                .fixedSize()
            if let detail {
                Text(detail).font(.system(size: 11.5)).foregroundStyle(SeasonStyle.zinc400).lineLimit(1)
            }
            Spacer(minLength: 8)
            trailing()
        }
        .padding(.horizontal, 14)
        .frame(height: 40)
    }
}

extension SeasonPopoverHeader where Trailing == EmptyView {
    init(title: String, detail: String?) {
        self.init(title: title, detail: detail) { EmptyView() }
    }
}
