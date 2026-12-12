import AppKit

/// The shadow window contains only the pixels outside the launcher's rounded outline.
private final class ShadowView: NSView {
    static let margin: CGFloat = 44
    var radius: CGFloat = 0 { didSet { needsDisplay = true } }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.clear.setFill()
        dirtyRect.fill(using: .copy)
        let body = bounds.insetBy(dx: Self.margin, dy: Self.margin)
        let shape = NSBezierPath(roundedRect: body, xRadius: radius, yRadius: radius)
        let outside = NSBezierPath(rect: bounds)
        outside.append(shape)
        outside.windingRule = .evenOdd
        outside.addClip()
        NSColor.black.setFill()
        for (blur, drop, opacity): (CGFloat, CGFloat, CGFloat) in [(18, 7, 0.30), (3, 1, 0.33)] {
            NSGraphicsContext.saveGraphicsState()
            let shadow = NSShadow()
            shadow.shadowColor = NSColor.black.withAlphaComponent(opacity)
            shadow.shadowBlurRadius = blur
            shadow.shadowOffset = NSSize(width: 0, height: -drop)
            shadow.set()
            shape.fill()
            NSGraphicsContext.restoreGraphicsState()
        }
    }
}

final class LauncherShadow: NSPanel {
    private let artwork = ShadowView()

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        backgroundColor = .clear
        isOpaque = false
        hasShadow = false
        ignoresMouseEvents = true
        hidesOnDeactivate = false
        isExcludedFromWindowsMenu = true
        artwork.wantsLayer = true
        artwork.layer?.backgroundColor = NSColor.clear.cgColor
        contentView = artwork
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    func fit(_ panel: LauncherPanel) {
        let target = panel.frame.insetBy(dx: -ShadowView.margin, dy: -ShadowView.margin)
        if frame != target { setFrame(target, display: true) }
        if artwork.radius != panel.config.appearance.cornerRadius {
            artwork.radius = panel.config.appearance.cornerRadius
        }
    }

    func attach(to panel: LauncherPanel) {
        fit(panel)
        guard parent == nil else { return }
        level = panel.level
        collectionBehavior = panel.collectionBehavior
        panel.addChildWindow(self, ordered: .below)
    }
}

final class PanelRim: FlippedView {
    let color: NSColor
    let width: CGFloat
    let radius: CGFloat

    init(color: NSColor, width: CGFloat, radius: CGFloat) {
        self.color = color
        self.width = width
        self.radius = radius
        super.init(frame: .zero)
        autoresizingMask = [.width, .height]
    }

    required init?(coder: NSCoder) { nil }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard width > 0, !bounds.isEmpty else { return }
        let rim = NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius)
        let innerRadius = max(0, radius - width)
        rim.append(NSBezierPath(roundedRect: bounds.insetBy(dx: width, dy: width),
                                xRadius: innerRadius, yRadius: innerRadius))
        rim.windingRule = .evenOdd
        rim.addClip()
        let top = color.blended(withFraction: 0.22, of: .white) ?? color
        let bottom = color.blended(withFraction: 0.50, of: .black) ?? color
        NSGradient(starting: top, ending: bottom)?.draw(from: .zero, to: NSPoint(x: 0, y: bounds.height), options: [])
    }
}
