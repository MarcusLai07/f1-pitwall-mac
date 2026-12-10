import Foundation
import simd

/// The orbit camera: drag pans, right-drag (or Shift/Option + drag) rotates and tilts, scroll and
/// pinch zoom, double-click re-frames. Values ease toward their targets, and `step` reports
/// whether anything is still moving, so the map only redraws while it is. Ports circuit3d/controls.ts.
struct MapCamera {
    static let fovY: Float = 38 * .pi / 180
    static let zoomMin = 0.22
    static let zoomMax = 4.4
    static let phiMin = 0.06
    static let phiMax = 1.35
    static let targetY: Float = 0.14
    /// Camera distance when following a car: a few hundred metres of track in view
    static let followZoom = 0.34

    enum Preset { case top, threeD
        var phi: Double { self == .top ? 1.32 : 0.5 }
        var r: Double { self == .top ? 2.9 : 2.65 }
    }

    /// An eased value: moves toward `target` with time constant `tau`
    struct Eased {
        var value: Double
        var target: Double
        var tau: Double

        init(_ v: Double, tau: Double) {
            value = v
            target = v
            self.tau = tau
        }

        mutating func set(_ t: Double, tau: Double? = nil) {
            target = t
            if let tau { self.tau = tau }
        }

        mutating func jump(_ v: Double) {
            value = v
            target = v
        }

        /// True while still moving
        mutating func step(_ dt: Double, epsilon: Double) -> Bool {
            let d = target - value
            if abs(d) <= epsilon {
                value = target
                return false
            }
            value += d * (1 - exp(-dt / max(tau, 1e-3)))
            return true
        }
    }

    // Drag animations are quick; preset and fit transitions slower
    private static let quick = 0.06, zoomTau = 0.11, targetTau = 0.12, slow = 0.16

    var yaw = Eased(-0.55, tau: quick)
    var phi = Eased(Preset.top.phi, tau: quick)
    var r = Eased(Preset.top.r, tau: zoomTau)
    var tx = Eased(0, tau: targetTau)
    var tz = Eased(0, tau: targetTau)

    /// Camera distance multiplier and target that frame the track (set by `frame`)
    private(set) var fit = 1.0
    private(set) var home = SIMD2<Double>(0, 0)
    private(set) var aspect = 1.0
    var following = false

    /// Steps the easing; true while anything is still moving
    mutating func step(_ dt: Double) -> Bool {
        var moving = false
        moving = yaw.step(dt, epsilon: 1e-4) || moving
        moving = phi.step(dt, epsilon: 1e-4) || moving
        moving = r.step(dt, epsilon: 1e-4) || moving
        let e = 1e-5 * max(fit, 0.1)
        moving = tx.step(dt, epsilon: e) || moving
        moving = tz.step(dt, epsilon: e) || moving
        return moving
    }

    var clampedPhi: Double { min(max(phi.value, Self.phiMin), Self.phiMax) }
    var distance: Double { min(max(r.value, Self.zoomMin), Self.zoomMax) * fit }

    var model: float4x4 { MapMath.rotationY(Float(yaw.value)) }

    func viewProjection(aspect: Float) -> float4x4 {
        let ph = clampedPhi, d = distance
        let eye = SIMD3<Float>(Float(tx.value), Float(sin(ph) * d) + Self.targetY, Float(tz.value + cos(ph) * d))
        let center = SIMD3<Float>(Float(tx.value), Self.targetY, Float(tz.value))
        let view = MapMath.lookAt(eye: eye, center: center, up: SIMD3(0, 1, 0))
        let near: Float = 0.005, far: Float = 50
        return MapMath.perspective(fovY: Self.fovY, aspect: aspect, near: near, far: far) * view
    }

    // MARK: Gestures (deltas in points, y down like the browser)

    mutating func pan(dx: Double, dy: Double, viewHeight: Double) {
        let perPx = 2 * distance * tan(Double(Self.fovY) / 2) / max(1, viewHeight)
        tx.jump(tx.value - dx * perPx)
        tz.jump(tz.value - dy * perPx / max(0.3, sin(clampedPhi)))
    }

    mutating func rotate(dx: Double, dy: Double) {
        yaw.set(yaw.target + dx * 0.011, tau: Self.quick)
        phi.set(min(max(phi.target + dy * 0.008, Self.phiMin), Self.phiMax), tau: Self.quick)
    }

    /// Wheel: positive deltaY zooms out (browser convention)
    mutating func wheel(deltaY: Double) {
        r.set(min(max(r.target * (1 + deltaY * 0.0012), Self.zoomMin), Self.zoomMax), tau: Self.zoomTau)
    }

    mutating func magnify(_ m: Double) {
        r.set(min(max(r.target / max(0.2, 1 + m), Self.zoomMin), Self.zoomMax), tau: Self.zoomTau)
    }

    mutating func turn(_ radians: Double) {
        yaw.set(yaw.target + radians, tau: Self.quick)
    }

    mutating func zoomBy(_ delta: Double) {
        r.set(min(max(r.target + delta, Self.zoomMin), Self.zoomMax), tau: Self.zoomTau)
    }

    mutating func zoomTo(_ v: Double) {
        r.set(min(max(v, Self.zoomMin), Self.zoomMax), tau: Self.slow)
    }

    mutating func setPreset(_ p: Preset) {
        phi.set(p.phi, tau: Self.slow)
        r.set(p.r, tau: Self.slow)
        if p == .top && !following {
            tx.set(home.x, tau: Self.slow)
            tz.set(home.y, tau: Self.slow)
        }
    }

    /// Follow a world point (x, z), smoothly
    mutating func track(_ p: SIMD2<Double>) {
        tx.set(p.x, tau: Self.targetTau)
        tz.set(p.y, tau: Self.targetTau)
    }

    mutating func stopFollowing() {
        following = false
        tx.set(home.x, tau: Self.slow)
        tz.set(home.y, tau: Self.slow)
    }

    // MARK: Framing

    /// Frame the whole track for this aspect (bounding box of the track as the current yaw turns it)
    mutating func frame(_ samples: [SIMD3<Float>], aspect: Double) {
        guard aspect > 0, !samples.isEmpty else { return }
        self.aspect = aspect
        let c = cos(yaw.value), s = sin(yaw.value)
        var minX = Double.infinity, maxX = -Double.infinity, minZ = Double.infinity, maxZ = -Double.infinity
        for p in samples {
            let x = Double(p.x) * c + Double(p.z) * s
            let z = -Double(p.x) * s + Double(p.z) * c
            minX = min(minX, x); maxX = max(maxX, x)
            minZ = min(minZ, z); maxZ = max(maxZ, z)
        }
        home = SIMD2((minX + maxX) / 2, (minZ + maxZ) / 2)
        let tanHalf = tan(Double(Self.fovY) / 2)
        let ex = (maxX - minX) / 2
        // The top view is tilted slightly, which foreshortens depth a little
        let ez = (maxZ - minZ) / 2 * sin(Preset.top.phi)
        let need = max(ex / (tanHalf * aspect), ez / tanHalf) * 1.1
        fit = need / Preset.top.r
    }

    /// Re-frame on resize: recentre unless following a car
    mutating func setAspect(_ samples: [SIMD3<Float>], aspect: Double) {
        frame(samples, aspect: aspect)
        if !following {
            tx.jump(home.x)
            tz.jump(home.y)
        }
    }

    /// Back to the framed top view (the fit button, double-click)
    mutating func reset(_ samples: [SIMD3<Float>]) {
        frame(samples, aspect: aspect)
        phi.set(Preset.top.phi, tau: Self.slow)
        r.set(Preset.top.r, tau: Self.slow)
        tx.set(home.x, tau: Self.slow)
        tz.set(home.y, tau: Self.slow)
    }
}
