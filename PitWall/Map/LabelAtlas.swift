import AppKit
import CoreText
import Metal

/// Text for the map (car numbers, driver codes, corner numbers), rendered once with CoreText into a
/// single-channel texture of equal cells, each string centred in its cell. Rebuilt only when the
/// set of strings changes (a new driver list or circuit).
final class LabelAtlas {
    static let cellWidth = 160
    static let cellHeight = 48
    static let columns = 8
    /// Font size the strings are drawn at; the shaders scale from this
    static let fontPx: CGFloat = 32

    enum Style: Hashable {
        case number // car numbers in the dots
        case label // driver codes and corner numbers
    }

    struct Key: Hashable {
        var text: String
        var style: Style
    }

    private(set) var texture: MTLTexture?
    private(set) var cells: [Key: (index: Int, width: Float)] = [:]
    private var keys: [Key] = []

    var size: SIMD2<Float> {
        guard let t = texture else { return SIMD2(1, 1) }
        return SIMD2(Float(t.width), Float(t.height))
    }

    func cell(_ text: String, _ style: Style) -> (index: Int, width: Float)? {
        cells[Key(text: text, style: style)]
    }

    /// Makes sure every key has a cell; returns true when the texture was rebuilt
    @discardableResult
    func ensure(_ wanted: [Key], device: MTLDevice, queue: MTLCommandQueue) -> Bool {
        let missing = wanted.filter { cells[$0] == nil }
        guard !missing.isEmpty || texture == nil else { return false }
        // Keep what's there and add the new ones (drivers come and go a little between sessions)
        var all = keys
        var seen = Set(all)
        for k in missing where !seen.contains(k) {
            all.append(k)
            seen.insert(k)
        }
        build(all, device: device, queue: queue)
        return true
    }

    private func build(_ all: [Key], device: MTLDevice, queue: MTLCommandQueue) {
        let cw = Self.cellWidth, ch = Self.cellHeight, cols = Self.columns
        let rows = max(1, (all.count + cols - 1) / cols)
        let width = cw * cols, height = ch * rows
        var pixels = [UInt8](repeating: 0, count: width * height)
        var cells: [Key: (Int, Float)] = [:]

        let numberFont = NSFont(name: "TitilliumWeb-Black", size: Self.fontPx) ?? .monospacedDigitSystemFont(ofSize: Self.fontPx, weight: .black)
        let labelFont = NSFont(name: "TitilliumWeb-Bold", size: Self.fontPx) ?? .systemFont(ofSize: Self.fontPx, weight: .bold)

        pixels.withUnsafeMutableBytes { buf in
            guard let ctx = CGContext(data: buf.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return }
            ctx.setShouldAntialias(true)
            ctx.setAllowsFontSmoothing(false)
            ctx.setShouldSmoothFonts(false)
            // Rows from the top, like the texture
            ctx.translateBy(x: 0, y: CGFloat(height))
            ctx.scaleBy(x: 1, y: -1)
            for (i, key) in all.enumerated() {
                let font = key.style == .number ? numberFont : labelFont
                let attr = NSAttributedString(string: key.text, attributes: [
                    .font: font,
                    .foregroundColor: NSColor.white,
                    .kern: key.style == .label ? 0.6 : 0,
                ])
                let line = CTLineCreateWithAttributedString(attr)
                let bounds = CTLineGetBoundsWithOptions(line, [.useGlyphPathBounds])
                let advance = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
                let col = i % cols, row = i / cols
                // Centre the ink box in the cell (caps and digits sit on the cap-height midline)
                let cx = CGFloat(col * cw) + CGFloat(cw) / 2
                let cy = CGFloat(row * ch) + CGFloat(ch) / 2
                let capHeight = font.capHeight
                ctx.saveGState()
                // Text draws y-up: flip back locally around the cell
                ctx.translateBy(x: cx - (bounds.minX + bounds.width / 2), y: cy + capHeight / 2)
                ctx.scaleBy(x: 1, y: -1)
                ctx.textPosition = .zero
                CTLineDraw(line, ctx)
                ctx.restoreGState()
                cells[key] = (i, Float(max(advance, bounds.width)))
            }
        }

        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: width, height: height, mipmapped: true)
        desc.usage = [.shaderRead]
        desc.storageMode = .shared
        guard let tex = device.makeTexture(descriptor: desc) else { return }
        pixels.withUnsafeBytes { buf in
            tex.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: buf.baseAddress!, bytesPerRow: width)
        }
        if let cb = queue.makeCommandBuffer(), let blit = cb.makeBlitCommandEncoder() {
            blit.generateMipmaps(for: tex)
            blit.endEncoding()
            cb.commit()
        }
        texture = tex
        keys = all
        self.cells = cells.mapValues { (index: $0.0, width: $0.1) }
    }
}
