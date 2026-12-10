import AppKit
import MetalKit
import SwiftUI

/// The track map: the circuit in 3D with every car on it, drawn with Metal. Drag to move,
/// right-drag (or Shift-drag) to rotate and tilt, scroll or pinch to zoom, double-click to fit.
struct TrackMapView: View {
    let store: PitwallStore
    @State private var controller: MapController?

    var body: some View {
        ZStack {
            if let controller {
                MapMetalView(controller: controller)
                MapOverlayView(controller: controller, overlay: controller.overlay, store: store)
            }
        }
        .clipped()
        .onAppear {
            if controller == nil { controller = MapController(store: store) }
        }
    }
}

// MARK: - The Metal view

private struct MapMetalView: NSViewRepresentable {
    let controller: MapController

    func makeNSView(context: Context) -> MapMTKView {
        let view = MapMTKView(frame: .zero, device: controller.renderer?.device)
        view.controller = controller
        view.colorPixelFormat = MapRenderer.colorFormat
        view.depthStencilPixelFormat = MapRenderer.depthFormat
        view.sampleCount = MapRenderer.sampleCount
        view.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        view.layer?.isOpaque = false
        // Drawn on demand by the controller's display link, never on a timer of its own
        view.isPaused = true
        view.enableSetNeedsDisplay = false
        view.autoResizeDrawable = true
        view.framebufferOnly = true
        controller.attach(view)
        return view
    }

    func updateNSView(_ view: MapMTKView, context: Context) {}

    static func dismantleNSView(_ view: MapMTKView, coordinator: ()) {
        MainActor.assumeIsolated {
            view.controller?.detach()
        }
    }
}

final class MapMTKView: MTKView {
    weak var controller: MapController?
    private enum Mode { case pan, rotate }
    private var mode: Mode?
    private var last: NSPoint = .zero

    override var acceptsFirstResponder: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .openHand)
    }

    private func begin(_ event: NSEvent, _ m: Mode) {
        mode = m
        last = event.locationInWindow
        (m == .pan ? NSCursor.closedHand : NSCursor.crosshair).push()
    }

    private func move(_ event: NSEvent) {
        guard let mode else { return }
        let p = event.locationInWindow
        // Points, y down (the browser's convention the controls were tuned with)
        let dx = Double(p.x - last.x), dy = Double(last.y - p.y)
        last = p
        switch mode {
        case .pan: controller?.pan(dx: dx, dy: dy)
        case .rotate: controller?.rotate(dx: dx, dy: dy)
        }
    }

    private func end() {
        if mode != nil { NSCursor.pop() }
        mode = nil
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            controller?.fit()
            return
        }
        let rotate = !event.modifierFlags.intersection([.shift, .option]).isEmpty
        begin(event, rotate ? .rotate : .pan)
    }

    override func mouseDragged(with event: NSEvent) { move(event) }
    override func mouseUp(with event: NSEvent) { end() }
    override func rightMouseDown(with event: NSEvent) { begin(event, .rotate) }
    override func rightMouseDragged(with event: NSEvent) { move(event) }
    override func rightMouseUp(with event: NSEvent) { end() }
    override func otherMouseDown(with event: NSEvent) { begin(event, .rotate) }
    override func otherMouseDragged(with event: NSEvent) { move(event) }
    override func otherMouseUp(with event: NSEvent) { end() }

    override func scrollWheel(with event: NSEvent) {
        // The browser's wheel deltaY: positive scrolls down, which zooms out
        let lines = event.hasPreciseScrollingDeltas ? 1.0 : 16.0
        controller?.wheel(deltaY: -Double(event.scrollingDeltaY) * lines)
    }

    override func magnify(with event: NSEvent) {
        controller?.magnify(Double(event.magnification))
    }

    override func rotate(with event: NSEvent) {
        controller?.turn(-Double(event.rotation) * .pi / 180)
    }
}

// MARK: - Overlay

private struct MapOverlayView: View {
    let controller: MapController
    let overlay: MapOverlay
    let store: PitwallStore

    @Namespace private var presetRing
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let note = self.note
        ZStack {
            if let note {
                MapNote(note: note)
                    .id(note.text)
                    .transition(
                        reduceMotion
                            ? .opacity
                            : .asymmetric(
                                insertion: .scale(scale: 0.94).combined(with: .opacity).combined(with: .offset(y: 6)),
                                removal: .opacity
                            )
                    )
            }

            VStack(spacing: 0) {
                HStack(alignment: .top, spacing: 12) {
                    if let on = overlay.overtakeEnabled {
                        OvertakeChip(on: on).transition(.opacity.combined(with: .scale(scale: 0.95, anchor: .leading)))
                    }
                    Spacer(minLength: 0)
                    Text("drag to move · right-drag to rotate · scroll to zoom")
                        .font(.f1(size: 9, weight: .semibold))
                        .tracking(1.3)
                        .textCase(.uppercase)
                        .foregroundStyle(Self.hint)
                        .lineLimit(1)
                        .allowsHitTesting(false)
                }
                Spacer(minLength: 0)
                HStack(alignment: .bottom, spacing: 12) {
                    legend
                    Spacer(minLength: 0)
                    controls
                }
            }
            .padding(10)
        }
        .animation(Theme.glide, value: note)
        .animation(Theme.fade, value: overlay.overtakeEnabled)
    }

    private static let hint = Color(hex: "52525b")

    /// What the map is waiting for, if anything
    private var note: MapNote.Content? {
        if overlay.unavailable {
            return .init(text: "The map needs Metal, which this Mac doesn't offer", working: false)
        }
        if !overlay.hasShape {
            let building = overlay.status == .building && store.source != .none
            return .init(text: building ? "Building the track map from live positions… (needs one clean lap)" : "Waiting for session", working: building)
        }
        if overlay.status == .building {
            return .init(text: "This layout doesn't match the stored map · building it from live positions…", working: true)
        }
        return nil
    }

    private var legend: some View {
        HStack(spacing: 12) {
            if overlay.hasSectors {
                ForEach(0..<3, id: \.self) { i in
                    HStack(spacing: 5) {
                        RoundedRectangle(cornerRadius: 2, style: .continuous).fill(color(MapConst.sectorColors[i])).frame(width: 8, height: 8)
                        Text("S\(i + 1)")
                    }
                }
            }
            if overlay.hasZones {
                HStack(spacing: 5) {
                    Capsule().fill(color(MapConst.zoneColor)).frame(width: 12, height: 2)
                    Text("OT")
                }
                .help("Overtake zones: the main flat-out stretches (2026 has no DRS)")
            }
            if overlay.isRace && overlay.overtakeEnabled == true {
                HStack(spacing: 5) {
                    Circle().strokeBorder(color(MapConst.zoneColor), lineWidth: 2).frame(width: 10, height: 10)
                    Text("within 1 s").textCase(nil).tracking(0.4)
                }
                .help("Within a second of the car ahead: Overtake Mode is open to them (estimated from the live interval)")
                .transition(.opacity)
            }
            if overlay.hasShape && overlay.source != .stored {
                Text(overlay.source == .live ? "Track from live positions" : "Track auto-aligned")
                    .foregroundStyle(Self.hint)
                    .transition(.opacity)
            }
        }
        .font(.f1(size: 10, weight: .semibold))
        .tracking(1.4)
        .textCase(.uppercase)
        .foregroundStyle(Theme.muted)
        .shadow(color: .black.opacity(0.9), radius: 3)
        .animation(Theme.fade, value: overlay.source)
    }

    private var controls: some View {
        VStack(alignment: .trailing, spacing: 6) {
            HStack(spacing: 6) {
                MapButton("names", active: overlay.names, help: "Show every driver's code beside their number (selected drivers always show theirs)") { controller.toggleNames() }
                MapButton("follow", active: overlay.follow, help: "Follow the selected driver, zoomed in") { controller.toggleFollow() }
                    .disabled(store.selected.isEmpty && !overlay.follow)
                // The active ring slides between the two views
                MapButton("top", active: overlay.preset == .top, ring: presetRing) { controller.setPreset(.top) }
                MapButton("3d", active: overlay.preset == .threeD, ring: presetRing) { controller.setPreset(.threeD) }
            }
            HStack(spacing: 6) {
                MapButton("fit", help: "Fit the whole track (or double-click the map)") { controller.fit() }
                MapButton("+", symbol: "plus", help: "Zoom in") { controller.zoom(by: -0.55) }
                MapButton("−", symbol: "minus", help: "Zoom out") { controller.zoom(by: 0.55) }
            }
        }
        .animation(reduceMotion ? Theme.fade : Theme.snappy, value: overlay.preset)
        .animation(Theme.fade, value: overlay.names)
        .animation(Theme.fade, value: overlay.follow)
    }

    private func color(_ c: SIMD4<Float>) -> Color {
        Color(.sRGB, red: Double(c.x), green: Double(c.y), blue: Double(c.z), opacity: 1)
    }
}

/// A word from the map in the middle of it (waiting, building the track), with a breathing dot
/// while it works on something
private struct MapNote: View {
    struct Content: Equatable {
        var text: String
        var working: Bool
    }

    let note: Content

    var body: some View {
        HStack(spacing: 8) {
            if note.working { PulseDot(color: Theme.amber, size: 6) }
            Text(note.text)
                .font(.f1(size: 11.5, weight: .medium))
                .foregroundStyle(Color(hex: "d4d4d8"))
                .multilineTextAlignment(.center)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.leading, note.working ? 8 : 14)
        .padding(.trailing, 14)
        .padding(.vertical, 7)
        .frame(minHeight: 32)
        .padding(.horizontal, 24)
        .background(Color(hex: "09090b").opacity(0.92), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.faint, lineWidth: 1))
        .shadow(color: .black.opacity(0.5), radius: 14, y: 4)
        .allowsHitTesting(false)
    }
}

/// Race control's word on Overtake Mode, top left: green and breathing while it's on
private struct OvertakeChip: View {
    let on: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        HStack(spacing: 4) {
            if on { PulseDot(color: Theme.green, size: 5) }
            Text("Overtake \(on ? "enabled" : "disabled")")
                .font(.f1(size: 10, weight: .bold))
                .tracking(1.3)
                .textCase(.uppercase)
        }
        .foregroundStyle(on ? Theme.green : Theme.muted)
        .padding(.leading, on ? 3 : 8)
        .padding(.trailing, 8)
        .frame(height: 22)
        .background(on ? Theme.green.opacity(0.13) : Theme.background.opacity(0.75), in: shape)
        .overlay(shape.strokeBorder(on ? Theme.green.opacity(0.55) : Theme.border, lineWidth: 1))
        .allowsHitTesting(false)
    }
}

private struct MapButton: View {
    let title: String
    /// An SF Symbol to show instead of the title (+ and −)
    var symbol: String?
    var active = false
    var help: String?
    /// Buttons that share a ring: it slides to whichever is active
    var ring: Namespace.ID?
    let action: () -> Void

    init(_ title: String, symbol: String? = nil, active: Bool = false, help: String? = nil, ring: Namespace.ID? = nil, action: @escaping () -> Void) {
        self.title = title
        self.symbol = symbol
        self.active = active
        self.help = help
        self.ring = ring
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            if let symbol {
                Image(systemName: symbol)
                    .font(.system(size: 10, weight: .bold))
                    .accessibilityLabel(title)
            } else {
                Text(title)
            }
        }
        .buttonStyle(MapButtonStyle(active: active, ring: ring))
        .help(help ?? "")
    }
}

/// The map's buttons: dark glass over the map, a red ring when on
private struct MapButtonStyle: ButtonStyle {
    let active: Bool
    let ring: Namespace.ID?

    func makeBody(configuration: Configuration) -> some View {
        MapButtonBody(configuration: configuration, active: active, ring: ring)
    }

    private struct MapButtonBody: View {
        let configuration: Configuration
        let active: Bool
        let ring: Namespace.ID?
        @State private var hover = false
        @Environment(\.isEnabled) private var enabled

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
            configuration.label
                .font(.f1(size: 10.5, weight: .bold))
                .tracking(1.1)
                .textCase(.uppercase)
                .foregroundStyle(active ? Color.white : hover && enabled ? Theme.text : Theme.muted)
                .frame(minWidth: 12)
                .padding(.horizontal, 9)
                .frame(height: 28)
                .background {
                    shape.fill(Theme.background.opacity(0.86))
                        .overlay(shape.fill(configuration.isPressed ? Theme.pressed : hover && enabled ? Theme.hover : .clear))
                        .overlay(shape.strokeBorder(hover && enabled ? Color.white.opacity(0.18) : Theme.border, lineWidth: 1))
                        .shadow(color: .black.opacity(0.45), radius: 4, y: 1)
                }
                .overlay {
                    if active { activeRing(shape) }
                }
                .scaleEffect(configuration.isPressed ? 0.94 : 1)
                .opacity(enabled ? 1 : 0.4)
                .contentShape(Rectangle())
                .onHover { hover = $0 }
                .animation(Theme.fade, value: hover)
                .animation(Theme.snappy, value: configuration.isPressed)
        }

        @ViewBuilder
        private func activeRing(_ shape: RoundedRectangle) -> some View {
            let lit = shape.fill(Theme.red.opacity(0.14))
                .overlay(shape.strokeBorder(Theme.red, lineWidth: 1.25))
                .shadow(color: Theme.red.opacity(0.45), radius: 5)
                .allowsHitTesting(false)
            if let ring {
                lit.matchedGeometryEffect(id: "ring", in: ring)
            } else {
                lit.transition(.opacity)
            }
        }
    }
}
