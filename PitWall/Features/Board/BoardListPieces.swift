import AppKit
import QuartzCore
import SwiftUI

// Pieces the lists under the track map share (the sector leaderboard, team radio)

/// A solid team badge of one width, so the names in a list line up (the extension's lists)
struct ListBadge: View {
    let tla: String
    let colorHex: String
    var width: CGFloat = 40
    var size: CGFloat = 11.5

    var body: some View {
        Text(tla)
            .font(.f1(size: size, weight: .bold))
            .tracking(0.3)
            .lineLimit(1)
            .foregroundStyle(Theme.isLight(colorHex) ? .black : .white)
            .frame(width: width, height: 19)
            .background(Color(hex: colorHex).gradient, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
    }
}

/// A colour that lights up and fades away each time `trigger` changes, to mark something new.
/// Core Animation runs the fade, so it costs SwiftUI nothing. Add it only once there's something
/// to flash: it flashes when it first appears with a trigger above zero.
struct FlashBackground: NSViewRepresentable {
    var trigger: Int
    var color: Color
    var duration: Double = 1.3

    func makeNSView(context: Context) -> FlashView { FlashView() }

    func updateNSView(_ view: FlashView, context: Context) {
        view.flash(trigger, color: NSColor(color), duration: duration)
    }
}

final class FlashView: NSView {
    private var flashed = 0

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.opacity = 0
    }

    required init?(coder: NSCoder) { nil }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func flash(_ trigger: Int, color: NSColor, duration: Double) {
        guard trigger != flashed, trigger > 0, let layer else { return }
        flashed = trigger
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.backgroundColor = color.withAlphaComponent(0.3).cgColor
        layer.opacity = 0
        CATransaction.commit()
        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = [0, 1, 1, 0]
        fade.keyTimes = [0, 0.08, 0.22, 1]
        fade.timingFunctions = [
            CAMediaTimingFunction(name: .easeOut), CAMediaTimingFunction(name: .linear), CAMediaTimingFunction(name: .easeIn),
        ]
        fade.duration = duration
        layer.add(fade, forKey: "flash")
    }
}
