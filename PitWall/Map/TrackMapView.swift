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

    var body: some View {
        ZStack {
            if overlay.unavailable {
                note("The map needs Metal, which this Mac doesn't offer")
            } else if !overlay.hasShape {
                note(overlay.status == .building && store.source != .none
                    ? "Building the track map from live positions… (needs one clean lap)"
                    : "Waiting for session")
            } else if overlay.status == .building {
                note("This layout doesn't match the stored map · building it from live positions…")
            }

            VStack {
                HStack(alignment: .top) {
                    if let on = overlay.overtakeEnabled {
                        Text("Overtake \(on ? "enabled" : "disabled")")
                            .font(.system(size: 10, weight: .bold)).tracking(1.2)
                            .textCase(.uppercase)
                            .foregroundStyle(on ? Color(hex: "22C55E") : Color.secondary)
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .background(on ? Color(hex: "22C55E").opacity(0.15) : Color.black.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
                            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(on ? Color(hex: "22C55E").opacity(0.6) : Color.white.opacity(0.12)))
                    }
                    Spacer()
                    Text("drag to move · right-drag to rotate · scroll to zoom")
                        .font(.system(size: 9, weight: .medium)).tracking(1.1).textCase(.uppercase)
                        .foregroundStyle(Color.white.opacity(0.3))
                }
                Spacer()
                HStack(alignment: .bottom) {
                    legend
                    Spacer()
                    controls
                }
            }
            .padding(8)
        }
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11))
            .foregroundStyle(Color.white.opacity(0.75))
            .padding(.horizontal, 12).padding(.vertical, 6)
            .background(Color.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.white.opacity(0.12)))
            .allowsHitTesting(false)
    }

    private var legend: some View {
        HStack(spacing: 10) {
            if overlay.hasSectors {
                ForEach(0..<3, id: \.self) { i in
                    HStack(spacing: 4) {
                        RoundedRectangle(cornerRadius: 1.5).fill(color(MapConst.sectorColors[i])).frame(width: 8, height: 8)
                        Text("S\(i + 1)")
                    }
                }
            }
            if overlay.hasZones {
                HStack(spacing: 4) {
                    RoundedRectangle(cornerRadius: 1).fill(color(MapConst.zoneColor)).frame(width: 12, height: 2)
                    Text("OT")
                }
                .help("Overtake zones: the main flat-out stretches (2026 has no DRS)")
            }
            if overlay.isRace && overlay.overtakeEnabled == true {
                HStack(spacing: 4) {
                    Circle().strokeBorder(color(MapConst.zoneColor), lineWidth: 2).frame(width: 10, height: 10)
                    Text("within 1 s").textCase(nil)
                }
                .help("Within a second of the car ahead: Overtake Mode is open to them (estimated from the live interval)")
            }
            if overlay.hasShape && overlay.source != .stored {
                Text(overlay.source == .live ? "Track from live positions" : "Track auto-aligned")
                    .foregroundStyle(Color.white.opacity(0.3))
            }
        }
        .font(.system(size: 10, weight: .medium)).tracking(1.2).textCase(.uppercase)
        .foregroundStyle(Color.white.opacity(0.55))
    }

    private var controls: some View {
        VStack(alignment: .trailing, spacing: 6) {
            HStack(spacing: 6) {
                MapButton("names", active: overlay.names, help: "Show every driver's code beside their number (selected drivers always show theirs)") { controller.toggleNames() }
                MapButton("follow", active: overlay.follow, help: "Follow the selected driver, zoomed in") { controller.toggleFollow() }
                    .disabled(store.selected.isEmpty && !overlay.follow)
                MapButton("top", active: overlay.preset == .top) { controller.setPreset(.top) }
                MapButton("3d", active: overlay.preset == .threeD) { controller.setPreset(.threeD) }
            }
            HStack(spacing: 6) {
                MapButton("fit", help: "Fit the whole track (or double-click the map)") { controller.fit() }
                MapButton("+", help: "Zoom in") { controller.zoom(by: -0.55) }
                MapButton("−", help: "Zoom out") { controller.zoom(by: 0.55) }
            }
        }
    }

    private func color(_ c: SIMD4<Float>) -> Color {
        Color(.sRGB, red: Double(c.x), green: Double(c.y), blue: Double(c.z), opacity: 1)
    }
}

private struct MapButton: View {
    let title: String
    var active = false
    var help: String?
    let action: () -> Void

    init(_ title: String, active: Bool = false, help: String? = nil, action: @escaping () -> Void) {
        self.title = title
        self.active = active
        self.help = help
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 10, weight: .bold)).tracking(1).textCase(.uppercase)
                .foregroundStyle(active ? Color.white : Color.white.opacity(0.6))
                .frame(minWidth: 16)
                .padding(.horizontal, 8)
                .frame(height: 26)
                .background(Color(red: 0.05, green: 0.05, blue: 0.07).opacity(0.85), in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(active ? Color(hex: "E10600") : Color.white.opacity(0.14)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help ?? "")
    }
}
