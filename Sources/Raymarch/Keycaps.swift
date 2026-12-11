import AppKit
import RaymarchCore

/// Draws keys as small outlined caps, e.g. [⌥] [A], measuring each key once. Coordinates are flipped.
final class Keycaps {
    let font: NSFont
    let textColor: NSColor
    let borderColor: NSColor
    let fillColor: NSColor?
    let capHeight: CGFloat

    private let gap: CGFloat = 4, inset: CGFloat = 5, minWidth: CGFloat = 18
    private let attributes: CFDictionary

    private struct Cap {
        let width: CGFloat
        /// Size of what is drawn inside: the text's line, or the symbol.
        let size: NSSize
        let line: CTLine?
        let ascent: CGFloat
        let image: NSImage?
        /// Where the symbol's drawn ink sits inside `size`, flipped (y down): symbols carry uneven padding.
        var ink = NSRect.zero
    }
    private var caps: [String: Cap] = [:]

    init(font: NSFont, textColor: NSColor, borderColor: NSColor, fillColor: NSColor? = nil) {
        self.fillColor = fillColor
        self.font = font
        self.textColor = textColor
        self.borderColor = borderColor
        capHeight = ceil(font.ascender - font.descender) + 4
        attributes = [kCTFontAttributeName as String: font,
                      kCTForegroundColorAttributeName as String: textColor.cgColor] as CFDictionary
    }

    /// Keys drawn as an SF Symbol instead of text: Hyper (⌃⌥⇧⌘) is a small outlined diamond, and shift uses
    /// the SF shift arrow, since the font's ⇧ glyph is hard to read; it is scaled down to sit beside letters.
    private func symbol(for key: String) -> NSImage? {
        let name: String, scale: CGFloat, weight: NSFont.Weight, color: NSColor
        switch key.lowercased() {
        case "hyper": (name, scale, weight, color) = ("diamond", 0.72, .semibold, textColor)
        case "⇧": (name, scale, weight, color) = ("shift", 0.7, .medium, textColor)
        default: return nil
        }
        return NSImage(systemSymbolName: name, accessibilityDescription: key)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: font.pointSize * scale, weight: weight)
                .applying(NSImage.SymbolConfiguration(paletteColors: [color])))
    }

    /// The bounds of the image's visible pixels, in its own points (y up); the whole image if it has none.
    private static func inkBounds(_ image: NSImage) -> NSRect {
        let scale: CGFloat = 4, w = Int(ceil(image.size.width * scale)), h = Int(ceil(image.size.height * scale))
        guard w > 0, h > 0, let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue),
              let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
        else { return NSRect(origin: .zero, size: image.size) }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let data = ctx.data?.assumingMemoryBound(to: UInt8.self) else { return NSRect(origin: .zero, size: image.size) }
        var minX = w, maxX = -1, minRow = h, maxRow = -1
        for row in 0..<h { for x in 0..<w where data[row * w + x] > 40 {
            minX = min(minX, x); maxX = max(maxX, x); minRow = min(minRow, row); maxRow = max(maxRow, row)
        } }
        guard maxX >= 0 else { return NSRect(origin: .zero, size: image.size) }
        // Bitmap rows run top down in memory.
        return NSRect(x: CGFloat(minX) / scale, y: CGFloat(h - 1 - maxRow) / scale,
                      width: CGFloat(maxX - minX + 1) / scale, height: CGFloat(maxRow - minRow + 1) / scale)
    }

    private func cap(_ key: String) -> Cap {
        if let hit = caps[key] { return hit }
        let cap: Cap
        if let image = symbol(for: key) {
            // The symbol's size, shrunk if needed to leave a 3pt margin inside its cap.
            let room = capHeight - 6, s = image.size
            let size = s.height > room ? NSSize(width: s.width * room / s.height, height: room) : s
            let k = size.width / s.width, b = Self.inkBounds(image)
            let ink = NSRect(x: b.minX * k, y: (s.height - b.maxY) * k, width: b.width * k, height: b.height * k)
            cap = Cap(width: max(minWidth, ceil(size.width) + inset * 2), size: size, line: nil, ascent: 0, image: image, ink: ink)
        } else {
            let line = CTLineCreateWithAttributedString(CFAttributedStringCreate(nil, key as CFString, attributes))
            var ascent: CGFloat = 0, descent: CGFloat = 0, leading: CGFloat = 0
            let width = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))
            cap = Cap(width: max(minWidth, ceil(width) + inset * 2),
                      size: NSSize(width: width, height: ascent + descent + leading), line: line, ascent: ascent, image: nil)
        }
        caps[key] = cap
        return cap
    }

    func size(_ keys: [String]) -> NSSize {
        guard !keys.isEmpty else { return .zero }
        var width = gap * CGFloat(keys.count - 1)
        for k in keys { width += cap(k).width }
        return NSSize(width: width, height: capHeight)
    }

    /// Draws the caps with their top left corner at `origin`. The context's text matrix must be flipped.
    func draw(_ keys: [String], at origin: NSPoint, in ctx: CGContext) {
        var x = origin.x
        ctx.setStrokeColor(borderColor.cgColor)
        ctx.setLineWidth(1)
        for k in keys {
            let c = cap(k)
            let box = NSRect(x: x, y: origin.y, width: c.width, height: capHeight).insetBy(dx: 0.5, dy: 0.5)
            ctx.addPath(CGPath(roundedRect: box, cornerWidth: 4, cornerHeight: 4, transform: nil))
            if let fillColor {
                ctx.setFillColor(fillColor.cgColor)
                ctx.fillPath()
            } else {
                ctx.strokePath()
            }
            if let image = c.image {
                // Symbols are drawn by AppKit, which needs its own context around ours when a row is drawing.
                let current = NSGraphicsContext.current
                let wrap = current?.cgContext !== ctx
                if wrap { NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true) }
                // Centre the ink, not the image's padded frame.
                image.draw(in: NSRect(x: box.midX - c.ink.midX, y: box.midY - c.ink.midY,
                                      width: c.size.width, height: c.size.height),
                           from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
                if wrap { NSGraphicsContext.current = current }
            } else if let line = c.line {
                // The line's top sits on a whole point, as drawing a string at a point puts it.
                ctx.textPosition = CGPoint(x: box.midX - c.size.width / 2, y: (box.midY - c.size.height / 2).rounded(.down) + c.ascent)
                CTLineDraw(line, ctx)
            }
            x += c.width + gap
        }
    }
}

/// Key caps as a view of their own, for the footer and the actions menu.
final class KeycapsView: NSView {
    var keys: [String] = [] {
        didSet { if keys != oldValue { invalidateIntrinsicContentSize(); needsDisplay = true } }
    }
    var font = NSFont.systemFont(ofSize: 11) { didSet { restyle() } }
    var textColor = NSColor.labelColor { didSet { restyle() } }
    var borderColor = NSColor.separatorColor { didSet { restyle() } }

    var fillColor: NSColor? { didSet { restyle() } }

    private var made: Keycaps?
    private var caps: Keycaps {
        if let made { return made }
        let caps = Keycaps(font: font, textColor: textColor, borderColor: borderColor, fillColor: fillColor)
        made = caps
        return caps
    }

    private func restyle() {
        made = nil
        invalidateIntrinsicContentSize()
        needsDisplay = true
    }

    override var isFlipped: Bool { true }

    override var intrinsicContentSize: NSSize { caps.size(keys) }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        caps.draw(keys, at: NSPoint(x: 0, y: (bounds.height - caps.capHeight) / 2), in: ctx)
    }
}
