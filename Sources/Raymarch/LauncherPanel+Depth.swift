import AppKit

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
