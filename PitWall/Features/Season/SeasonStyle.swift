import SwiftUI

// The pop-ups' shared look: the extension's shades, the title row, step buttons, and the sliding
// segmented pills the championship, the race brief and the session picker switch with.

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

/// A popover's title row: the title in small caps, a detail beside it, controls on the right, and
/// a hairline under it. The championship, the calendar and the session picker all open with one.
struct SeasonPopoverHeader<Trailing: View>: View {
    let title: String
    var detail: String?
    var height: CGFloat = 44
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(spacing: 10) {
            Text(title.uppercased())
                .font(.f1(size: 12.5, weight: .bold))
                .tracking(1.2)
                .foregroundStyle(SeasonStyle.zinc100)
                .fixedSize()
            if let detail {
                Text(detail)
                    .font(.f1(size: 11.5))
                    .foregroundStyle(SeasonStyle.zinc500)
                    .lineLimit(1)
                    .contentTransition(.numericText())
                    .animation(Theme.snappy, value: detail)
            }
            Spacer(minLength: 8)
            trailing()
        }
        .padding(.horizontal, 14)
        .frame(height: height)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 1) }
    }
}

extension SeasonPopoverHeader where Trailing == EmptyView {
    init(title: String, detail: String?) {
        self.init(title: title, detail: detail) { EmptyView() }
    }
}

/// A small chevron button for stepping months and rounds
struct SeasonStepButton: View {
    let symbol: String
    let help: String
    let action: () -> Void
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 10, weight: .bold))
        }
        .buttonStyle(IconButtonStyle(size: 24))
        .opacity(enabled ? 1 : 0.35)
        .animation(Theme.fade, value: enabled)
        .help(help)
    }
}

// MARK: - Segmented pills and row buttons


/// A segmented control in the board's style: the picked segment sits on a pill that slides to the
/// next one picked, like the drawer's tabs. For the championship's tables, the race brief's
/// sections and the session picker's seasons, in place of the system's segmented picker.
struct SegmentPills<Value: Hashable, Label: View>: View {
    @Binding var selection: Value
    let values: [Value]
    var height: CGFloat = 24
    @ViewBuilder var label: (Value) -> Label

    @Namespace private var pill
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 2) {
            ForEach(values, id: \.self) { value in
                Segment(picked: value == selection, height: height, pill: pill) {
                    selection = value
                } label: {
                    label(value)
                }
            }
        }
        .padding(2)
        .background(Color.black.opacity(0.28), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
        .animation(reduceMotion ? nil : Theme.snappy, value: selection)
        .fixedSize()
    }

    private struct Segment<L: View>: View {
        let picked: Bool
        let height: CGFloat
        let pill: Namespace.ID
        let action: () -> Void
        @ViewBuilder var label: () -> L
        @State private var hover = false

        var body: some View {
            Button(action: action) {
                label()
                    .font(.f1(size: 11.5, weight: .bold))
                    .tracking(0.3)
                    .lineLimit(1)
                    .foregroundStyle(picked ? Color.white : hover ? Theme.text : Theme.muted)
                    .padding(.horizontal, 10)
                    .frame(height: height)
                    .background {
                        if picked {
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(Color(hex: "3a3a40"))
                                .overlay(alignment: .top) {
                                    // A lit top edge, like the panels
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .strokeBorder(LinearGradient(colors: [.white.opacity(0.14), .clear], startPoint: .top, endPoint: .bottom), lineWidth: 1)
                                }
                                .shadow(color: .black.opacity(0.35), radius: 2, y: 1)
                                .matchedGeometryEffect(id: "pill", in: pill)
                        } else if hover {
                            RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Theme.hover)
                        }
                    }
                    .contentShape(Rectangle())
            }
            .buttonStyle(SoftPressStyle())
            .onHover { hover = $0 }
            .animation(Theme.fade, value: hover)
        }
    }
}

extension SegmentPills where Label == Text {
    /// Segments labelled with their titles
    init(selection: Binding<Value>, values: [Value], height: CGFloat = 24, title: @escaping (Value) -> String) {
        self.init(selection: selection, values: values, height: height) { Text(title($0)) }
    }
}

/// A plain button that gives a little under the pointer when pressed
struct SoftPressStyle: ButtonStyle {
    var scale: CGFloat = 0.96

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? scale : 1)
            .animation(Theme.snappy, value: configuration.isPressed)
    }
}

/// A row that lights up under the pointer and gives a little when pressed: list rows you can click
struct HoverRowButtonStyle: ButtonStyle {
    var cornerRadius: CGFloat = 6
    var fill: Color = .clear

    func makeBody(configuration: Configuration) -> some View {
        RowBody(configuration: configuration, cornerRadius: cornerRadius, fill: fill)
    }

    private struct RowBody: View {
        let configuration: Configuration
        let cornerRadius: CGFloat
        let fill: Color
        @State private var hover = false
        @Environment(\.isEnabled) private var enabled

        var body: some View {
            configuration.label
                .background(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .fill(configuration.isPressed ? Theme.pressed : hover && enabled ? Theme.hover : fill)
                )
                .contentShape(Rectangle())
                .onHover { hover = $0 }
                .animation(.easeOut(duration: 0.12), value: hover)
                .animation(.easeOut(duration: 0.08), value: configuration.isPressed)
        }
    }
}
