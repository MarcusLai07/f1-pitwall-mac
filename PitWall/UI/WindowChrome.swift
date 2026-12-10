import AppKit
import SwiftUI

/// Centres the window's close, minimise and zoom buttons in the header, which is taller than
/// a plain title bar. AppKit puts them back on some window changes, so this places them again
/// after each one. In full screen AppKit's own title bar takes over and they're left alone.
struct TrafficLights: NSViewRepresentable {
    var barHeight: CGFloat

    func makeNSView(context: Context) -> TrafficLightsView { TrafficLightsView() }

    func updateNSView(_ view: TrafficLightsView, context: Context) {
        view.barHeight = barHeight
        view.place()
    }
}

final class TrafficLightsView: NSView {
    var barHeight: CGFloat = 44
    private var observers: [NSObjectProtocol] = []

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        guard let window else { return }
        let names: [Notification.Name] = [
            NSWindow.didResizeNotification, NSWindow.didEndLiveResizeNotification,
            NSWindow.didExitFullScreenNotification, NSWindow.didBecomeKeyNotification,
            NSWindow.didResignKeyNotification, NSWindow.didChangeScreenNotification,
            NSWindow.didDeminiaturizeNotification,
        ]
        for name in names {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.place() }
            })
        }
        place()
        DispatchQueue.main.async { [weak self] in self?.place() }
    }

    deinit {
        observers.forEach(NotificationCenter.default.removeObserver)
    }

    func place() {
        guard let window, !window.styleMask.contains(.fullScreen),
              let close = window.standardWindowButton(.closeButton),
              let titlebar = close.superview, let container = titlebar.superview
        else { return }
        let height = barHeight
        if container.frame.height != height {
            var frame = container.frame
            frame.size.height = height
            frame.origin.y = window.frame.height - height
            container.frame = frame
            titlebar.frame = container.bounds
        }
        let kinds: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]
        let spacing: CGFloat = 20
        for (i, kind) in kinds.enumerated() {
            guard let button = window.standardWindowButton(kind) else { continue }
            let origin = NSPoint(x: 16 + CGFloat(i) * spacing, y: ((height - button.frame.height) / 2).rounded())
            if button.frame.origin != origin { button.setFrameOrigin(origin) }
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
