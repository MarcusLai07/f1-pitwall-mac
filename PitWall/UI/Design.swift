import AppKit
import QuartzCore
import SwiftUI

// The board's look: the extension's font (Titillium Web) and motion, plus the pieces every
// panel shares. Anything that moves all the time is animated by Core Animation, which runs
// outside the app, so it costs the board no CPU; SwiftUI animates only short changes.

/// Titillium Web, bundled in Resources/Fonts (SIL Open Font License, OFL.txt). Its digits are
/// all the same width, so times line up without monospaced digits.
enum F1Font {
    /// Titillium is small for its size next to SF: sizes in the code are SF-like and scaled up
    static let scale: CGFloat = 1.1

    static func name(_ weight: Font.Weight) -> String {
        switch weight {
        case .black, .heavy: "TitilliumWeb-Black"
        case .bold: "TitilliumWeb-Bold"
        case .semibold, .medium: "TitilliumWeb-SemiBold"
        default: "TitilliumWeb-Regular"
        }
    }

    static func ns(_ size: CGFloat, _ weight: Font.Weight = .regular) -> NSFont {
        NSFont(name: name(weight), size: size * scale) ?? .systemFont(ofSize: size)
    }

    /// Call once at launch. `folder` is for tools that run outside the app bundle.
    static func register(folder: URL? = nil) {
        var urls = Bundle.main.urls(forResourcesWithExtension: "ttf", subdirectory: nil) ?? []
        urls += Bundle.main.urls(forResourcesWithExtension: "ttf", subdirectory: "Fonts") ?? []
        if let folder, let more = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) {
            urls += more.filter { $0.pathExtension == "ttf" }
        }
        for url in urls where url.lastPathComponent.hasPrefix("TitilliumWeb") {
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
    }
}

extension Font {
    /// The board's font at an SF-like size
    static func f1(size: CGFloat, weight: Font.Weight = .regular) -> Font {
        .custom(F1Font.name(weight), fixedSize: size * F1Font.scale)
    }

    /// Times and gaps
    static func timing(_ size: CGFloat, weight: Font.Weight = .semibold) -> Font {
        f1(size: size, weight: weight)
    }

    /// Small caps labels over values ("REMAINING", "SPEED")
    static func caps(_ size: CGFloat = 9.5) -> Font {
        f1(size: size, weight: .semibold)
    }
}

extension Theme {
    static let panelTop = Color(hex: "131316")
    static let panelBottom = Color(hex: "0e0e10")
    static let line = Color.white.opacity(0.07)
    static let hover = Color.white.opacity(0.045)
    static let pressed = Color.white.opacity(0.08)
    static let text = Color(hex: "f4f4f5")
    static let blue = Color(hex: "60a5fa")
    static let gold = Color(hex: "fbbf24")
    static let danger = Color(hex: "ef4444")

    /// Changes that settle quickly without bouncing
    static let snappy = Animation.spring(response: 0.32, dampingFraction: 0.9)
    /// Rows changing places, panels opening
    static let glide = Animation.spring(response: 0.48, dampingFraction: 0.86)
    static let fade = Animation.easeOut(duration: 0.2)
    /// Data that changes on its own, many times a minute (a lap time, a position): short and
    /// with a fixed end, since every frame of it redraws the panel. A spring runs on until
    /// it settles, two or three times as long.
    static let roll = Animation.easeOut(duration: 0.28)
    static let reorder = Animation.timingCurve(0.2, 0.8, 0.2, 1, duration: 0.42)
}

/// Small caps label over a value, the header's and telemetry's pattern
struct CapsLabel: View {
    let text: String
    var color: Color = Theme.dim

    init(_ text: String, color: Color = Theme.dim) {
        self.text = text
        self.color = color
    }

    var body: some View {
        Text(text.uppercased()).font(.caps()).tracking(0.9).foregroundStyle(color).lineLimit(1)
    }
}

// MARK: - Buttons

/// The hover and press behaviour the button styles share: `content` draws the button, told
/// whether the pointer is over it (never while it's disabled), and this adds a little press-in
/// and animates both.
struct Hoverable<Content: View>: View {
    let configuration: ButtonStyleConfiguration
    let pressed: CGFloat
    let shape: AnyShape
    let content: (Bool) -> Content
    @State private var hover = false
    @Environment(\.isEnabled) private var enabled

    init(_ configuration: ButtonStyleConfiguration, pressed: CGFloat = 0.96, shape: some Shape = Rectangle(), @ViewBuilder content: @escaping (_ hover: Bool) -> Content) {
        self.configuration = configuration
        self.pressed = pressed
        self.shape = AnyShape(shape)
        self.content = content
    }

    var body: some View {
        content(hover && enabled)
            .scaleEffect(configuration.isPressed ? pressed : 1)
            .contentShape(shape)
            .onHover { hover = $0 }
            .animation(Theme.fade, value: hover)
            .animation(Theme.snappy, value: configuration.isPressed)
    }
}

/// A quiet square icon button that lights up under the pointer
struct IconButtonStyle: ButtonStyle {
    var active = false
    var size: CGFloat = 28

    func makeBody(configuration: Configuration) -> some View {
        Hoverable(configuration, pressed: 0.94) { hover in
            configuration.label
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(active ? Color.white : hover ? Theme.text : Theme.muted)
                .frame(minWidth: size, minHeight: size)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(active ? Theme.red.opacity(0.9) : configuration.isPressed ? Theme.pressed : hover ? Theme.hover : .clear)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(active ? Color.clear : Theme.line, lineWidth: 1)
                )
                .animation(Theme.fade, value: active)
        }
    }
}

/// A text pill button (Go live, Sessions)
struct PillButtonStyle: ButtonStyle {
    var prominent = false
    var height: CGFloat = 28

    func makeBody(configuration: Configuration) -> some View {
        Hoverable(configuration) { hover in
            configuration.label
                .font(.f1(size: height > 30 ? 13.5 : 12, weight: .bold))
                .tracking(0.4)
                .foregroundStyle(prominent ? .white : hover ? Theme.text : Color(hex: "d4d4d8"))
                .padding(.horizontal, height > 30 ? 16 : 11)
                .frame(height: height)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(prominent ? Theme.red.opacity(hover ? 1 : 0.88) : hover ? Theme.secondary : Theme.secondary.opacity(0.6))
                )
                .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
                .shadow(color: prominent ? Theme.red.opacity(hover ? 0.45 : 0.2) : .clear, radius: 10)
        }
    }
}

/// Lights a row up under the pointer
struct HoverHighlight: ViewModifier {
    var cornerRadius: CGFloat = 0
    @State private var hover = false

    func body(content: Content) -> some View {
        content
            .background(RoundedRectangle(cornerRadius: cornerRadius).fill(hover ? Theme.hover : .clear))
            .onHover { hover = $0 }
            .animation(.easeOut(duration: 0.12), value: hover)
    }
}

extension View {
    func hoverHighlight(cornerRadius: CGFloat = 0) -> some View { modifier(HoverHighlight(cornerRadius: cornerRadius)) }
}

// MARK: - Split panes

/// Two panes side by side or one over the other, with a gutter between them that drags to
/// resize (double-click puts it back). Either pane can be hidden: the other grows into its
/// place while it slides away. Pure SwiftUI rather than NSSplitView, so the board is one
/// layout that animates as a whole.
struct BoardSplit<First: View, Second: View>: View {
    enum Direction { case horizontal, vertical }

    let direction: Direction
    @Binding var fraction: Double
    var defaultFraction: Double = 0.5
    var showFirst = true
    var showSecond = true
    var minFirst: CGFloat = 200
    var minSecond: CGFloat = 160
    /// The first pane's largest size, if it has one
    var maxFirst: CGFloat = .infinity
    /// Pins the second pane to this size, with no gutter to drag (a folded drawer)
    var secondFixed: CGFloat? = nil
    var gutter: CGFloat = 8
    @ViewBuilder var first: () -> First
    @ViewBuilder var second: () -> Second

    @State private var dragFrom: CGFloat?
    @State private var hover = false

    var body: some View {
        GeometryReader { geo in
            let horizontal = direction == .horizontal
            let total = horizontal ? geo.size.width : geo.size.height
            let both = showFirst && showSecond
            let available = max(0, total - (both ? gutter : 0))
            let a = both ? (secondFixed.map { max(0, available - $0) } ?? firstLength(available)) : showFirst ? available : 0
            let b = both ? available - a : showSecond ? available : 0
            let layout = horizontal ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
            layout {
                if showFirst {
                    first()
                        .frame(width: horizontal ? a : nil, height: horizontal ? nil : a)
                        .transition(.move(edge: horizontal ? .leading : .top).combined(with: .opacity))
                }
                if both {
                    if secondFixed == nil { handle(available: available, current: a) } else { Color.clear.frame(width: horizontal ? gutter : nil, height: horizontal ? nil : gutter) }
                }
                if showSecond {
                    second()
                        .frame(width: horizontal ? b : nil, height: horizontal ? nil : b)
                        .transition(.move(edge: horizontal ? .trailing : .bottom).combined(with: .opacity))
                }
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
            .clipped()
        }
    }

    private func firstLength(_ available: CGFloat) -> CGFloat {
        let wanted = available * fraction
        guard available >= minFirst + minSecond else { return available * fraction }
        return min(max(wanted, minFirst), min(maxFirst, available - minSecond))
    }

    private func handle(available: CGFloat, current: CGFloat) -> some View {
        let horizontal = direction == .horizontal
        let active = hover || dragFrom != nil
        return ZStack {
            Color.clear
            Capsule()
                .fill(dragFrom != nil ? Theme.red.opacity(0.85) : Color.white.opacity(active ? 0.22 : 0))
                .frame(width: horizontal ? 3 : 34, height: horizontal ? 34 : 3)
                .animation(Theme.fade, value: active)
        }
        .frame(width: horizontal ? gutter : nil, height: horizontal ? nil : gutter)
        .contentShape(Rectangle())
        .pointerStyle(horizontal ? .columnResize : .rowResize)
        .onHover { hover = $0 }
        .gesture(
            DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { drag in
                    let from = dragFrom ?? current
                    if dragFrom == nil { dragFrom = from }
                    let moved = horizontal ? drag.translation.width : drag.translation.height
                    let length = min(max(from + moved, minFirst), min(maxFirst, available - minSecond))
                    fraction = Double(length / max(available, 1))
                }
                .onEnded { _ in dragFrom = nil }
        )
        .onTapGesture(count: 2) {
            withAnimation(Theme.glide) { fraction = defaultFraction }
        }
        .help("Drag to resize · double-click to reset")
    }
}

// MARK: - Core Animation effects

/// A dot that breathes (live, loading). Core Animation runs the pulse, so it costs no CPU.
struct PulseDot: NSViewRepresentable {
    var color: Color
    var size: CGFloat = 7
    var pulsing = true

    func makeNSView(context: Context) -> PulseDotView { PulseDotView() }

    func updateNSView(_ view: PulseDotView, context: Context) {
        view.configure(color: NSColor(color), size: size, pulsing: pulsing)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: PulseDotView, context: Context) -> CGSize? {
        CGSize(width: size * 2.4, height: size * 2.4)
    }
}

final class PulseDotView: NSView {
    private let dot = CALayer()
    private let ring = CALayer()
    private var current: (NSColor, CGFloat, Bool)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.addSublayer(ring)
        layer?.addSublayer(dot)
    }

    required init?(coder: NSCoder) { fatalError() }

    func configure(color: NSColor, size: CGFloat, pulsing: Bool) {
        if let c = current, c.0 == color, c.1 == size, c.2 == pulsing { return }
        current = (color, size, pulsing)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        dot.backgroundColor = color.cgColor
        ring.backgroundColor = color.withAlphaComponent(0.45).cgColor
        layout()
        CATransaction.commit()
        ring.removeAllAnimations()
        guard pulsing else { ring.opacity = 0; return }
        ring.opacity = 1
        let scale = CABasicAnimation(keyPath: "transform.scale")
        scale.fromValue = 1
        scale.toValue = 2.3
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0.9
        fade.toValue = 0
        let group = CAAnimationGroup()
        group.animations = [scale, fade]
        group.duration = 1.6
        group.timingFunction = CAMediaTimingFunction(name: .easeOut)
        group.repeatCount = .infinity
        group.isRemovedOnCompletion = false
        ring.add(group, forKey: "pulse")
    }

    override func layout() {
        super.layout()
        let size = current?.1 ?? 7
        let rect = CGRect(x: bounds.midX - size / 2, y: bounds.midY - size / 2, width: size, height: size)
        for l in [dot, ring] {
            l.bounds = CGRect(origin: .zero, size: rect.size)
            l.position = CGPoint(x: rect.midX, y: rect.midY)
            l.cornerRadius = size / 2
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// A beam of light sweeping across, to draw the eye (the race brief tab). Core Animation runs it.
struct LightSweep: NSViewRepresentable {
    var color: Color
    var period: Double = 2.6

    func makeNSView(context: Context) -> LightSweepView { LightSweepView() }
    func updateNSView(_ view: LightSweepView, context: Context) { view.configure(color: NSColor(color), period: period) }
}

final class LightSweepView: NSView {
    private let beam = CAGradientLayer()
    private var configured: (NSColor, Double)?
    private var laidOut: CGSize = .zero

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        beam.startPoint = CGPoint(x: 0, y: 0.5)
        beam.endPoint = CGPoint(x: 1, y: 0.5)
        layer?.addSublayer(beam)
    }

    required init?(coder: NSCoder) { fatalError() }

    func configure(color: NSColor, period: Double) {
        if let c = configured, c.0 == color, c.1 == period { return }
        configured = (color, period)
        beam.colors = [color.withAlphaComponent(0).cgColor, color.withAlphaComponent(0.32).cgColor, color.withAlphaComponent(0).cgColor]
        laidOut = .zero
        needsLayout = true
    }

    override func layout() {
        super.layout()
        // Start the sweep again only when the size changes, not on every pass
        guard let period = configured?.1, bounds.width > 0, bounds.size != laidOut else { return }
        laidOut = bounds.size
        let width = bounds.width * 0.45
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        beam.frame = CGRect(x: -width, y: 0, width: width, height: bounds.height)
        CATransaction.commit()
        beam.removeAllAnimations()
        let move = CAKeyframeAnimation(keyPath: "position.x")
        move.values = [-width / 2, bounds.width + width / 2, bounds.width + width / 2]
        move.keyTimes = [0, 0.6, 1]
        move.timingFunctions = [CAMediaTimingFunction(name: .easeInEaseOut), CAMediaTimingFunction(name: .linear)]
        move.duration = period
        move.repeatCount = .infinity
        beam.add(move, forKey: "sweep")
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// A wash of colour that lights up and fades each time `count` goes up by one (a lap finished, a
/// faster sector), run by Core Animation so it never redraws the SwiftUI views around it. A jump
/// (a seek, the first value) doesn't flash.
struct Flash: NSViewRepresentable {
    var color: Color
    var count: Int
    var cornerRadius: CGFloat = 0
    var duration: Double = 1.3

    func makeNSView(context: Context) -> FlashView { FlashView() }

    func updateNSView(_ view: FlashView, context: Context) {
        view.update(color: NSColor(color), count: count, cornerRadius: cornerRadius, duration: duration)
    }
}

final class FlashView: NSView {
    private var last: Int?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.opacity = 0
    }

    required init?(coder: NSCoder) { fatalError() }

    func update(color: NSColor, count: Int, cornerRadius: CGFloat, duration: Double) {
        defer { last = count }
        guard let last, count == last + 1, let layer else { return }
        layer.backgroundColor = color.withAlphaComponent(0.3).cgColor
        layer.cornerRadius = cornerRadius
        // Lights up quickly, holds a moment, fades
        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = [0, 1, 1, 0]
        fade.keyTimes = [0, 0.08, 0.22, 1]
        fade.timingFunctions = [CAMediaTimingFunction(name: .easeOut), CAMediaTimingFunction(name: .linear), CAMediaTimingFunction(name: .easeIn)]
        fade.duration = duration
        layer.add(fade, forKey: "flash")
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// Hosts a panel in a SwiftUI host of its own. Then a change or an animation inside the panel
/// lays out and redraws only the panel: in one tree, every frame of a lap time rolling would
/// lay out the whole board. The board's gutters still size and slide it.
struct Isolated<Content: View>: NSViewRepresentable {
    @ViewBuilder var content: () -> Content

    func makeNSView(context: Context) -> NSHostingView<AnyView> {
        let host = NSHostingView(rootView: wrapped())
        host.sizingOptions = []
        return host
    }

    func updateNSView(_ host: NSHostingView<AnyView>, context: Context) {
        host.rootView = wrapped()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSHostingView<AnyView>, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 10, height: proposal.height ?? 10)
    }

    private func wrapped() -> AnyView {
        // A panel's host has the window's title bar safe area of its own (the header sits under
        // the window buttons): the panels lay themselves out, so they ignore it
        AnyView(content().font(.f1(size: 13)).environment(\.colorScheme, .dark).ignoresSafeArea())
    }
}

/// Text whose new value rolls up into place, with Core Animation doing the roll, so it costs
/// no SwiftUI frames. For values that change on their own many times a minute (lap and sector
/// times): a SwiftUI roll redraws the whole panel on every frame of it.
struct RollingText: NSViewRepresentable {
    var text: String
    var size: CGFloat
    var weight: Font.Weight = .semibold
    var color: Color
    var alignment: CATextLayerAlignmentMode = .right

    func makeNSView(context: Context) -> RollingTextView { RollingTextView() }

    func updateNSView(_ view: RollingTextView, context: Context) {
        view.update(text: text, font: F1Font.ns(size, weight), color: NSColor(color), alignment: alignment)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: RollingTextView, context: Context) -> CGSize? {
        let font = F1Font.ns(size, weight)
        let width = ceil((text as NSString).size(withAttributes: [.font: font]).width) + 1
        // Its text's own size, like a label's: a frame around it places it
        return CGSize(width: width, height: ceil(font.ascender - font.descender))
    }
}

final class RollingTextView: NSView {
    private let textLayer = CATextLayer()
    private var shown: String?
    private var style: (NSFont, CGColor, CATextLayerAlignmentMode)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        textLayer.isWrapped = false
        textLayer.truncationMode = .none
        textLayer.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull(), "foregroundColor": NSNull()]
        layer?.addSublayer(textLayer)
    }

    required init?(coder: NSCoder) { fatalError() }

    func update(text: String, font: NSFont, color: NSColor, alignment: CATextLayerAlignmentMode) {
        // By value: a colour from SwiftUI comes as a new object every time
        let ink = color.cgColor
        if style == nil || style!.0 != font || style!.1 != ink || style!.2 != alignment {
            style = (font, ink, alignment)
            textLayer.font = font
            textLayer.fontSize = font.pointSize
            textLayer.foregroundColor = ink
            textLayer.alignmentMode = alignment
            needsLayout = true
        }
        guard text != shown else { return }
        if let shown, !shown.isEmpty, !text.isEmpty, window != nil {
            let roll = CATransition()
            roll.type = .push
            // A number going down (a place gained, a faster lap) comes down from above
            let down = Self.number(text).flatMap { new in Self.number(shown).map { new < $0 } } ?? false
            roll.subtype = down ? .fromTop : .fromBottom
            roll.duration = 0.3
            roll.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.8, 0.2, 1)
            textLayer.add(roll, forKey: "roll")
        }
        textLayer.string = text
        shown = text
    }

    override func layout() {
        super.layout()
        textLayer.frame = bounds
    }

    /// A time or a count as a number ("1:32.418", "+4.2", "12")
    private static func number(_ s: String) -> Double? {
        let parts = s.trimmingCharacters(in: CharacterSet(charactersIn: "+ ")).split(separator: ":")
        guard (1...2).contains(parts.count), let last = Double(parts.last!) else { return nil }
        return parts.count == 2 ? (Double(parts[0]) ?? 0) * 60 + last : last
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        textLayer.contentsScale = window?.backingScaleFactor ?? 2
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        textLayer.contentsScale = window?.backingScaleFactor ?? 2
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// A column of rows that slide to their new places when the order changes, with Core Animation
/// doing the slide on the render server. Each row is a SwiftUI host of its own, so a row's own
/// change redraws just that row. Animated in SwiftUI instead, every frame of a reorder lays out
/// and redraws the whole list's text on the CPU, and timing lists reorder every few seconds.
final class SlidingStack<Row: Equatable>: NSView {
    let rowHeight: CGFloat
    let inset: CGFloat
    private var hosts: [String: NSHostingView<AnyView>] = [:]
    private var shown: [String: Row] = [:]
    private var order: [String] = []
    private var resync: Int?

    /// The slide: the extension's reorder curve
    static var duration: Double { 0.42 }

    init(rowHeight: CGFloat, inset: CGFloat = 0) {
        self.rowHeight = rowHeight
        self.inset = inset
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    static func height(rows: Int, rowHeight: CGFloat, inset: CGFloat = 0) -> CGFloat {
        inset * 2 + CGFloat(rows) * rowHeight
    }

    var contentHeight: CGFloat { Self.height(rows: order.count, rowHeight: rowHeight, inset: inset) }

    /// `resync` goes up on a seek: the rows then jump to their places
    /// `animation` is the change's own (a click), for what changes inside a row
    func update(_ rows: [Row], id: (Row) -> String, resync: Int, animate: Bool, animation: Animation? = nil, wrap: (Row) -> AnyView) {
        let ids = rows.map(id)
        let seek = self.resync.map { $0 != resync } ?? false
        self.resync = resync
        let first = order.isEmpty
        let keep = Set(ids)
        for (key, host) in hosts where !keep.contains(key) {
            host.removeFromSuperview()
            hosts[key] = nil
            shown[key] = nil
        }
        var added = Set<String>()
        for (row, key) in zip(rows, ids) {
            if let host = hosts[key] {
                // Only a row that changed draws again
                if shown[key] != row {
                    if let animation, animate { withAnimation(animation) { host.rootView = wrap(row) } } else { host.rootView = wrap(row) }
                }
            } else {
                let host = NSHostingView(rootView: wrap(row))
                host.sizingOptions = []
                host.wantsLayer = true
                addSubview(host)
                hosts[key] = host
                added.insert(key)
            }
            shown[key] = row
        }
        let moving = animate && !seek && !first
        let reordered = order != ids
        order = ids
        place(slide: moving && reordered, skip: added)
        guard moving else { return }
        // A new row fades in where it lands
        for key in added {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0
            fade.toValue = 1
            fade.duration = 0.25
            hosts[key]?.layer?.add(fade, forKey: "in")
        }
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        place(slide: false, skip: [])
    }

    private func place(slide: Bool, skip: Set<String>) {
        let width = bounds.width
        for (i, key) in order.enumerated() {
            guard let host = hosts[key] else { continue }
            let frame = CGRect(x: 0, y: inset + CGFloat(i) * rowHeight, width: width, height: rowHeight)
            guard host.frame != frame else { continue }
            let from = host.layer?.position
            let sameSize = host.frame.size == frame.size
            host.frame = frame
            guard slide, sameSize, !skip.contains(key), let layer = host.layer, let from else { continue }
            let dy = from.y - layer.position.y
            guard dy != 0 else { continue }
            // Additive, so a reorder in the middle of another carries on from where the row is
            let glide = CABasicAnimation(keyPath: "position.y")
            glide.fromValue = dy
            glide.toValue = 0
            glide.isAdditive = true
            glide.duration = Self.duration
            glide.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.8, 0.2, 1)
            layer.add(glide, forKey: nil)
        }
    }
}

/// A SlidingStack in SwiftUI: `rows` in order, each known by `id`. With `scrolls` it scrolls in
/// the room it's given; without, it's as tall as its rows. `wrap` adds what a row's own host
/// needs (its environment, a tap).
struct SlidingRows<Row: View & Equatable>: NSViewRepresentable {
    let rows: [Row]
    let id: (Row) -> String
    let rowHeight: CGFloat
    var inset: CGFloat = 0
    var scrolls = false
    /// Goes up on a seek: the rows then jump to their places
    let resync: Int
    var wrap: (Row) -> AnyView = { AnyView($0) }

    func makeNSView(context: Context) -> NSView {
        let stack = SlidingStack<Row>(rowHeight: rowHeight, inset: inset)
        return scrolls ? SlidingScroll(stack) : stack
    }

    func updateNSView(_ view: NSView, context: Context) {
        guard let stack = (view as? SlidingScroll)?.documentView as? SlidingStack<Row> ?? view as? SlidingStack<Row> else { return }
        let animate = !context.environment.accessibilityReduceMotion && !context.transaction.disablesAnimations
        stack.update(rows, id: id, resync: resync, animate: animate, animation: context.transaction.animation) { row in
            AnyView(wrap(row).font(.f1(size: 13)).environment(\.colorScheme, .dark).ignoresSafeArea())
        }
        (view as? SlidingScroll)?.fit()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSView, context: Context) -> CGSize? {
        scrolls ? nil : CGSize(width: proposal.width ?? 120, height: SlidingStack<Row>.height(rows: rows.count, rowHeight: rowHeight, inset: inset))
    }
}

/// What SlidingScroll sizes its list by
@MainActor protocol SlidingList: NSView {
    var contentHeight: CGFloat { get }
}

extension SlidingStack: SlidingList {}

/// A plain scroll view around a SlidingStack, the list as wide as the view
final class SlidingScroll: NSScrollView {
    init(_ list: NSView) {
        super.init(frame: .zero)
        drawsBackground = false
        contentView.drawsBackground = false
        hasVerticalScroller = false
        hasHorizontalScroller = false
        horizontalScrollElasticity = .none
        automaticallyAdjustsContentInsets = false
        documentView = list
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        fit()
    }

    func fit() {
        guard let list = documentView as? SlidingList else { return }
        let size = CGSize(width: contentView.bounds.width, height: list.contentHeight)
        if list.frame.size != size { list.setFrameSize(size) }
    }
}
