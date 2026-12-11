import AppKit
import RaymarchCore

/// Lines of text laid out once and kept, so a title scrolling back into view or a kind shown on every
/// row is never shaped twice. A style is a font and a color, registered up front.
final class LineCache {
    struct Line {
        let line: CTLine
        let width: CGFloat
    }

    private struct Key: Hashable {
        let text: String
        let style: Int
        /// 0 for the whole line, otherwise the width it was cut to fit.
        let width: Int
    }

    private var attributes: [CFDictionary] = []
    private var lines: [Key: Line] = [:]

    func addStyle(font: NSFont, color: NSColor) -> Int {
        attributes.append([kCTFontAttributeName as String: font,
                           kCTForegroundColorAttributeName as String: color.cgColor] as CFDictionary)
        return attributes.count - 1
    }

    func line(_ text: String, style: Int) -> Line {
        let key = Key(text: text, style: style, width: 0)
        if let hit = lines[key] { return hit }
        let made = CTLineCreateWithAttributedString(CFAttributedStringCreate(nil, text as CFString, attributes[style]))
        return store(Line(line: made, width: CGFloat(CTLineGetTypographicBounds(made, nil, nil, nil))), for: key)
    }

    /// The line, ending in an ellipsis if it is wider than `width`.
    func line(_ text: String, style: Int, fitting width: CGFloat) -> Line {
        let whole = line(text, style: style)
        guard whole.width > width else { return whole }
        let key = Key(text: text, style: style, width: max(1, Int(width)))
        if let hit = lines[key] { return hit }
        let ellipsis = line("…", style: style).line
        let cut = CTLineCreateTruncatedLine(whole.line, Double(max(0, width)), .end, ellipsis) ?? ellipsis
        return store(Line(line: cut, width: CGFloat(CTLineGetTypographicBounds(cut, nil, nil, nil))), for: key)
    }

    private func store(_ line: Line, for key: Key) -> Line {
        // Clipboard entries and definitions come and go; start over rather than grow without bound.
        if lines.count >= 4096 { lines.removeAll(keepingCapacity: true) }
        lines[key] = line
        return line
    }
}

/// Everything a result row shows. A row draws again only when this changes, so moving the selection
/// or typing a letter that leaves the list as it was redraws nothing.
struct RowContent: Equatable {
    var title = ""
    var sourceLabel = ""
    /// Right-aligned kind, e.g. "Application" or "Command"; empty shows none.
    var kind = ""
    /// Running apps show their kind in the accent color.
    var kindAccent = false
    /// The kind's width: the column shared by the rows showing, or its own for a one-off status.
    var kindWidth: CGFloat = 0
    /// A shortcut that opens the item elsewhere, left of the kind.
    var keys: [String] = []
    /// Aliases of an app or a command, each in a small rounded box after the title.
    var aliases: [String] = []
    /// The icon of the app that defines `keys`, left of them.
    var badge: CGImage?
    /// The icon, as pixels at the size it is shown.
    var image: CGImage?
    /// A spinner stands in for the icon, e.g. while a brew install is in progress.
    var busy = false
    /// Title in the working color after a turning ring.
    var working = false
    /// Title, and ring while working, in the self_modify color.
    var selfModify = false
    /// Title in the finished_agent color.
    var finishedAgent = false
    /// Title in the blocked_agent color.
    var blockedAgent = false

    static func == (a: RowContent, b: RowContent) -> Bool {
        a.image === b.image && a.working == b.working && a.selfModify == b.selfModify && a.finishedAgent == b.finishedAgent && a.blockedAgent == b.blockedAgent && a.badge === b.badge && a.kindWidth == b.kindWidth && a.kindAccent == b.kindAccent && a.busy == b.busy
            && a.sourceLabel == b.sourceLabel && a.title == b.title && a.kind == b.kind && a.keys == b.keys && a.aliases == b.aliases
    }
}

/// Fonts, colors and measurements shared by the result rows, made once per build.
final class RowStyle {
    let rowHeight: CGFloat, pad: CGFloat, iconSize: CGFloat
    let lines = LineCache()
    let title: Int, kind: Int, kindAccent: Int, working: Int, selfModify: Int, finished: Int, blocked: Int, alias: Int
    /// The fill of an alias box, and its height.
    let aliasFill: CGColor, aliasHeight: CGFloat, aliasBaseline: CGFloat
    let workingColor: CGColor, selfModifyColor: CGColor
    /// Side of the working ring, the size Herdr draws it beside its text.
    let ringSize: CGFloat
    /// Where each text's baseline sits below the top of the row.
    let titleBaseline: CGFloat, kindBaseline: CGFloat
    let caps: Keycaps
    let spinnerAppearance: NSAppearance?

    init(_ a: Config.Appearance, font: NSFont, titleHeight: CGFloat) {
        rowHeight = a.rowHeight
        pad = a.padding
        iconSize = LauncherPanel.iconPoints(forRowHeight: a.rowHeight)
        let kindFont = NSFont(descriptor: font.fontDescriptor, size: a.fontSize * 0.94) ?? font
        let keyFont = NSFont(descriptor: font.fontDescriptor, size: a.fontSize * 0.7) ?? font
        title = lines.addStyle(font: font, color: NSColor(a.foreground))
        kind = lines.addStyle(font: kindFont, color: NSColor(a.dimmed))
        kindAccent = lines.addStyle(font: kindFont, color: NSColor(a.accent))
        working = lines.addStyle(font: font, color: NSColor(a.working))
        workingColor = NSColor(a.working).cgColor
        selfModify = lines.addStyle(font: font, color: NSColor(a.selfModify))
        selfModifyColor = NSColor(a.selfModify).cgColor
        finished = lines.addStyle(font: font, color: NSColor(a.finishedAgent))
        blocked = lines.addStyle(font: font, color: NSColor(a.blockedAgent))
        alias = lines.addStyle(font: keyFont, color: NSColor(a.dimmed))
        aliasFill = NSColor(a.dimmed).withAlphaComponent(0.18).cgColor
        aliasHeight = ceil(keyFont.ascender - keyFont.descender) + 4
        // The box is centered on the row; the text on the box, as the key caps place theirs.
        aliasBaseline = ((a.rowHeight - aliasHeight) / 2).rounded() + ((aliasHeight - (keyFont.ascender - keyFont.descender)) / 2).rounded(.down) + keyFont.ascender
        ringSize = (a.fontSize * 0.75).rounded()
        titleBaseline = Self.baseline(font, lineHeight: titleHeight, in: a.rowHeight)
        kindBaseline = Self.baseline(kindFont, lineHeight: LauncherPanel.lineHeight(kindFont), in: a.rowHeight)
        caps = Keycaps(font: keyFont, textColor: NSColor(a.foreground), borderColor: NSColor(a.dimmed))
        let bg = a.background
        spinnerAppearance = NSAppearance(named: 0.299 * bg.r + 0.587 * bg.g + 0.114 * bg.b < 0.5 ? .darkAqua : .aqua)
    }

    /// The baseline of a line `lineHeight` tall centered in the row, as a label lays it out.
    private static func baseline(_ font: NSFont, lineHeight: CGFloat, in rowHeight: CGFloat) -> CGFloat {
        (rowHeight - lineHeight) / 2 + font.ascender
    }

    /// Width of a kind label, with the 2pt a label leaves on each side of its text.
    func kindWidth(_ text: String) -> CGFloat { ceil(lines.line(text, style: kind).width) + 4 }

    /// Space between the title and the first alias box, and between boxes; text inset inside a box.
    let aliasGap: CGFloat = 6, aliasInset: CGFloat = 5

    /// Width of one alias box.
    func aliasWidth(_ text: String) -> CGFloat { ceil(lines.line(text, style: alias).width) + aliasInset * 2 }

    /// Width the alias boxes take after the title, gaps included; 0 for none.
    func aliasesWidth(_ aliases: [String]) -> CGFloat {
        aliases.reduce(0) { $0 + aliasGap + aliasWidth($1) }
    }
}

/// One result row, drawn in a single pass into a single layer: icon, title, key caps and kind.
final class RowView: NSView {
    private let style: RowStyle
    private(set) var content = RowContent()
    /// Whether the layer shows something other than `content`.
    private var stale = true
    /// The key caps and kind, as a layer of their own against the right edge.
    private var right: CALayer?
    private var spinner: NSProgressIndicator?
    /// The working ring, turning while `content.working`.
    private var ring: CALayer?
    /// Whether `ring` is in the self_modify color.
    private var ringSelfModify = false
    /// How many rows have been drawn since launch, for --bench.
    nonisolated(unsafe) static var draws = 0

    init(style: RowStyle) {
        self.style = style
        super.init(frame: .zero)
        wantsLayer = true
        // Drawn only when its content changes; moving or showing it reuses what is already drawn.
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        // The layer's contents are the left patch only: kept at their size against the left edge.
        layerContentsPlacement = .left
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    private var iconFrame: NSRect {
        NSRect(x: style.pad, y: (style.rowHeight - style.iconSize) / 2, width: style.iconSize, height: style.iconSize)
    }

    override func setFrameSize(_ newSize: NSSize) {
        let widthChanged = newSize.width != frame.width
        super.setFrameSize(newSize)
        if widthChanged { stale = true; needsDisplay = true }
    }

    func show(_ new: RowContent) {
        guard new != content else { return }
        let busyChanged = new.busy != content.busy
        content = new
        stale = true
        needsDisplay = true
        if busyChanged { setSpinning(new.busy) }
    }

    private func setSpinning(_ on: Bool) {
        if on, spinner == nil {
            let s = NSProgressIndicator()
            s.style = .spinning
            s.controlSize = .small
            s.isDisplayedWhenStopped = false
            s.appearance = style.spinnerAppearance
            s.frame = iconFrame.insetBy(dx: style.iconSize * 0.15, dy: style.iconSize * 0.15)
            addSubview(s)
            spinner = s
        }
        spinner?.isHidden = !on
        if on { spinner?.startAnimation(nil) } else { spinner?.stopAnimation(nil) }
    }

    override var wantsUpdateLayer: Bool { true }

    /// Where everything in the row goes. The row is two patches of pixels, the icon and title on the
    /// left and the key caps and kind on the right, with nothing drawn (or stored, or sent to the window
    /// server) for the empty stretch between them.
    private struct Layout {
        var titleX: CGFloat = 0
        var title: CTLine?
        var source: CTLine?
        var sourceX: CGFloat = 0
        /// Where the alias boxes start, after the title.
        var aliasX: CGFloat = 0
        var ringX: CGFloat = 0
        /// Width of the left patch: up to the end of the title.
        var leftWidth: CGFloat = 0
        var kind: CTLine?
        var kindX: CGFloat = 0
        var capsX: CGFloat = 0
        var capsY: CGFloat = 0
        var badgeX: CGFloat = 0
        /// Where the right patch starts; the row's width when there is none.
        var rightX: CGFloat = 0
    }

    private func layout(scale: CGFloat) -> Layout {
        let c = content, pad = style.pad, width = bounds.width
        var l = Layout()
        l.titleX = c.image == nil && !c.busy ? pad : pad * 2 + style.iconSize
        if c.working {
            l.ringX = l.titleX + 2
            l.titleX += style.ringSize + pad * 0.75
        }
        var capsRight = width - pad / 2, titleRight = capsRight
        l.rightX = width
        if !c.kind.isEmpty {
            l.kindX = width - pad - c.kindWidth
            l.kind = style.lines.line(c.kind, style: c.kindAccent ? style.kindAccent : style.kind, fitting: c.kindWidth - 4).line
            capsRight = l.kindX - pad * 2
            titleRight = l.kindX - pad
            l.rightX = l.kindX
        }
        if !c.keys.isEmpty {
            let size = style.caps.size(c.keys)
            l.capsX = capsRight - ceil(size.width)
            l.capsY = (style.rowHeight - size.height) / 2
            titleRight = l.capsX - pad
            l.rightX = l.capsX
            if c.badge != nil {
                l.badgeX = l.capsX - pad / 2 - style.caps.capHeight
                titleRight = l.badgeX - pad
                l.rightX = l.badgeX
            }
        }
        // The alias boxes keep their room; the title is cut first, down to a third of its space.
        let room = max(0, titleRight - l.titleX - 4)
        let aliasRoom = c.aliases.isEmpty ? 0 : min(style.aliasesWidth(c.aliases), room * 2 / 3)
        // A label keeps 2pt clear on each side of its text.
        let title = style.lines.line(c.title, style: c.finishedAgent ? style.finished : c.blockedAgent ? style.blocked : c.selfModify ? style.selfModify : c.working ? style.working : style.title, fitting: room - aliasRoom)
        l.title = title.line
        l.aliasX = l.titleX + 2 + title.width
        var leftEnd = l.titleX + title.width + aliasRoom
        if !c.sourceLabel.isEmpty && c.aliases.isEmpty {
            let source = style.lines.line(c.sourceLabel, style: style.kind)
            l.sourceX = leftEnd + pad * 1.5
            if l.sourceX + source.width <= titleRight {
                l.source = source.line
                leftEnd = l.sourceX + source.width
            }
        }
        // Patches start and end on whole pixels, so the same pixels come out wherever a patch is put.
        l.rightX = max(0, (l.rightX * scale).rounded(.down) / scale - 1)
        l.leftWidth = min(l.rightX, ((leftEnd + 6) * scale).rounded(.up) / scale)
        return l
    }

    private func drawLeft(_ l: Layout, in ctx: CGContext, scale: CGFloat, ontoClear: Bool) {
        ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        if let image = content.image, !content.busy {
            drawIcon(image, in: iconFrame, ctx: ctx, scale: scale, ontoClear: ontoClear)
        }
        if let title = l.title {
            ctx.textPosition = CGPoint(x: l.titleX + 2, y: style.titleBaseline)
            CTLineDraw(title, ctx)
        }
        if let source = l.source {
            ctx.textPosition = CGPoint(x: l.sourceX, y: style.kindBaseline)
            CTLineDraw(source, ctx)
        }
        drawAliases(l, in: ctx)
    }

    /// Each alias in a small filled box with rounded corners, after the title; those that don't fit are left out.
    private func drawAliases(_ l: Layout, in ctx: CGContext) {
        guard !content.aliases.isEmpty else { return }
        let h = style.aliasHeight, y = ((style.rowHeight - h) / 2).rounded(), end = l.leftWidth - 2
        var x = l.aliasX
        for alias in content.aliases {
            let w = style.aliasWidth(alias)
            x += style.aliasGap
            guard x + w <= end else { break }
            ctx.setFillColor(style.aliasFill)
            ctx.addPath(CGPath(roundedRect: CGRect(x: x, y: y, width: w, height: h), cornerWidth: 4, cornerHeight: 4, transform: nil))
            ctx.fillPath()
            ctx.textPosition = CGPoint(x: x + style.aliasInset, y: style.aliasBaseline)
            CTLineDraw(style.lines.line(alias, style: style.alias).line, ctx)
            x += w
        }
    }

    /// Centered in the icon's square on whole pixels and at its own size, so it is copied as it is.
    private func drawIcon(_ image: CGImage, in frame: NSRect, ctx: CGContext, scale: CGFloat, ontoClear: Bool) {
        let w = CGFloat(image.width) / scale, h = CGFloat(image.height) / scale
        let x = ((frame.midX - w / 2) * scale).rounded() / scale, y = ((frame.midY - h / 2) * scale).rounded() / scale
        ctx.saveGState()
        ctx.translateBy(x: x, y: y + h)
        ctx.scaleBy(x: 1, y: -1)
        // With nothing under the row yet, the icon's pixels replace what is there instead of blending over it.
        if ontoClear { ctx.setBlendMode(.copy) }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        ctx.restoreGState()
    }

    /// Herdr's working spinner: a faint ring with a bright quarter of it, turning once every 900 ms.
    private func placeRing(_ l: Layout) {
        if ring != nil && (!content.working || ringSelfModify != content.selfModify) {
            ring?.removeFromSuperlayer()
            ring = nil
        }
        guard content.working, let layer else { return }
        let s = style.ringSize
        let frame = CGRect(x: l.ringX, y: ((style.rowHeight - s) / 2).rounded(), width: s, height: s)
        if let ring {
            if ring.frame != frame { CATransaction.begin(); CATransaction.setDisableActions(true); ring.frame = frame; CATransaction.commit() }
            return
        }
        let made = CALayer()
        made.actions = ["position": NSNull(), "bounds": NSNull()]
        made.frame = frame
        ringSelfModify = content.selfModify
        let color = content.selfModify ? style.selfModifyColor : style.workingColor
        // The artwork is Herdr's 24-point spinner.svg, scaled to the ring's size.
        let k = s / 24, center = CGPoint(x: s / 2, y: s / 2), radius = 9.4 * k
        func stroke(_ path: CGPath, alpha: CGFloat) -> CAShapeLayer {
            let shape = CAShapeLayer()
            shape.frame = CGRect(x: 0, y: 0, width: s, height: s)
            shape.path = path
            shape.fillColor = nil
            shape.strokeColor = color.copy(alpha: color.alpha * alpha)
            shape.lineWidth = 3.2 * k
            shape.lineCap = .round
            shape.contentsScale = window?.backingScaleFactor ?? 2
            return shape
        }
        made.addSublayer(stroke(CGPath(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2), transform: nil), alpha: 0.24))
        let arc = CGMutablePath()
        arc.addArc(center: center, radius: radius, startAngle: -.pi / 2, endAngle: 0, clockwise: false)
        made.addSublayer(stroke(arc, alpha: 1))
        layer.addSublayer(made)
        // Clockwise on screen whichever way the layers above run their y axis.
        var flipped = false
        var up: CALayer? = layer
        while let l = up { if l.isGeometryFlipped { flipped.toggle() }; up = l.superlayer }
        let spin = CABasicAnimation(keyPath: "transform.rotation.z")
        spin.byValue = (flipped ? 1 : -1) * 2 * Double.pi
        spin.duration = 0.9
        spin.repeatCount = .infinity
        spin.isRemovedOnCompletion = false
        made.add(spin, forKey: "spin")
        ring = made
    }

    private func drawRight(_ l: Layout, in ctx: CGContext) {
        ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        if let kind = l.kind {
            ctx.textPosition = CGPoint(x: l.kindX + 2, y: style.kindBaseline)
            CTLineDraw(kind, ctx)
        }
        if !content.keys.isEmpty { style.caps.draw(content.keys, at: NSPoint(x: l.capsX, y: l.capsY), in: ctx) }
        if let badge = content.badge, !content.keys.isEmpty {
            let s = style.caps.capHeight
            ctx.saveGState()
            ctx.translateBy(x: l.badgeX, y: l.capsY + s)
            ctx.scaleBy(x: 1, y: -1)
            ctx.interpolationQuality = .high
            ctx.draw(badge, in: CGRect(x: 0, y: 0, width: s, height: s))
            ctx.restoreGState()
        }
    }

    /// The row is drawn here into plain 8-bit pixels in the window's color space, which become the
    /// layers' contents. A view drawing itself the usual way gets a backing store shared with the window
    /// server, in a deep pixel format on a wide-color display: slower to draw into, and each update first
    /// waits for the server to let go of the last one.
    override func updateLayer() {
        guard stale, let layer, let window else { return }
        let scale = window.backingScaleFactor, height = bounds.height
        let space = window.colorSpace?.cgColorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!
        let l = layout(scale: scale)
        Self.draws += 1
        stale = false
        placeRing(l)

        // The left patch is the view's own layer's contents.
        layer.contentsScale = scale
        layer.contents = Self.pixels(width: l.leftWidth, height: height, scale: scale, space: space) { ctx in
            drawLeft(l, in: ctx, scale: scale, ontoClear: true)
        }

        let rightWidth = bounds.width - l.rightX
        guard rightWidth > 0 else {
            right?.isHidden = true
            return
        }
        let right = self.right ?? {
            let made = CALayer()
            // A bare layer animates every change unless told not to.
            made.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull(), "hidden": NSNull()]
            layer.addSublayer(made)
            self.right = made
            return made
        }()
        right.isHidden = false
        right.contentsScale = scale
        right.frame = CGRect(x: l.rightX, y: 0, width: rightWidth, height: height)
        right.contents = Self.pixels(width: rightWidth, height: height, scale: scale, space: space) { ctx in
            ctx.translateBy(x: -l.rightX, y: 0)
            drawRight(l, in: ctx)
        }
    }

    /// A patch of pixels `width` by `height` points drawn by `draw`, with the origin at its top left.
    private static func pixels(width: CGFloat, height: CGFloat, scale: CGFloat, space: CGColorSpace,
                               draw: (CGContext) -> Void) -> CGImage? {
        let w = Int((width * scale).rounded()), h = Int((height * scale).rounded())
        let bytesPerRow = w * 4, size = bytesPerRow * h
        // The pixels are handed to the image as they are, to free when it is done: no copy is made.
        guard size > 0, let pixels = calloc(size, 1) else { return nil }
        guard let ctx = CGContext(data: pixels, width: w, height: h, bitsPerComponent: 8, bytesPerRow: bytesPerRow,
                                  space: space, bitmapInfo: IconCache.bitmapInfo),
              let provider = CGDataProvider(dataInfo: nil, data: pixels, size: size,
                                            releaseData: { _, data, _ in free(UnsafeMutableRawPointer(mutating: data)) })
        else { free(pixels); return nil }
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: scale, y: -scale)
        draw(ctx)
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: bytesPerRow, space: space,
                       bitmapInfo: CGBitmapInfo(rawValue: IconCache.bitmapInfo), provider: provider,
                       decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        stale = true
        needsDisplay = true
    }

    /// Draws the row now if it has changed, even in a hidden window, which is never asked to draw.
    func drawIfStale() { updateLayer() }

    /// Only reached when something draws the view outside its layers, as --snapshot does.
    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let scale = window?.backingScaleFactor ?? 2, l = layout(scale: scale)
        drawLeft(l, in: ctx, scale: scale, ontoClear: false)
        drawRight(l, in: ctx)
    }
}
