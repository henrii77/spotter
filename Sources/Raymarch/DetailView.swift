import AppKit
import ImageIO
import RaymarchCore

/// The selected item's preview above a table of information, beside the list. Coordinates are flipped.
final class DetailView: FlippedView {
    private let divider = NSView()
    private let text = NSTextField(wrappingLabelWithString: "")
    private let terminal = NSTextField(labelWithString: "")
    private let image = NSImageView()
    private let sectionRule = NSView()
    private let heading = NSTextField(labelWithString: "Information")
    private var rows: [(rule: NSView, label: NSTextField, value: NSTextField, icon: NSImageView)] = []
    private var shown: String?
    private var a: Config.Appearance!
    private var font = NSFont.systemFont(ofSize: 12)
    /// The terminal preview's lines, where they go, and how many lines it is scrolled back from the end.
    /// The scroll is kept while new text of the same `PanelDetail.group` arrives.
    private var termLines: [[TerminalText.Run]] = []
    private var termArea = NSRect.zero
    private var termFont = NSFont.monospacedSystemFont(ofSize: 10, weight: .regular)
    private var termBack = 0
    private var termGroup: String?

    func style(_ a: Config.Appearance, font: NSFont) {
        self.a = a
        self.font = font
        subviews.forEach { $0.removeFromSuperview() }
        rows = []
        shown = nil
        divider.wantsLayer = true
        divider.layer?.backgroundColor = NSColor(a.border).cgColor
        sectionRule.wantsLayer = true
        sectionRule.layer?.backgroundColor = NSColor(a.border).withAlphaComponent(0.35).cgColor
        text.font = NSFont(descriptor: font.fontDescriptor, size: a.fontSize * 0.8) ?? font
        text.textColor = NSColor(a.foreground)
        text.lineBreakMode = .byCharWrapping
        text.cell?.truncatesLastVisibleLine = true
        image.imageScaling = .scaleProportionallyDown
        image.imageAlignment = .alignCenter
        heading.font = text.font
        heading.textColor = NSColor(a.dimmed)
        terminal.font = NSFont.monospacedSystemFont(ofSize: (a.fontSize * 0.7).rounded(), weight: .regular)
        terminal.textColor = NSColor(a.foreground)
        terminal.lineBreakMode = .byClipping
        terminal.cell?.wraps = false
        terminal.maximumNumberOfLines = 0
        [divider, text, terminal, image, sectionRule, heading].forEach(addSubview)
    }

    func show(_ detail: PanelDetail?) {
        guard detail?.id != shown || detail == nil else { return }
        shown = detail?.id
        guard let detail else { isHidden = true; termGroup = nil; return }
        isHidden = false
        let pad = a.padding, width = bounds.width, rowH = (a.rowHeight * 0.76).rounded()
        divider.frame = NSRect(x: 0, y: 0, width: 1, height: bounds.height)
        // No list beside it to divide from when it fills the panel.
        divider.isHidden = frame.minX < 1

        // The information table is anchored below the preview.
        let info = detail.information
        while rows.count < info.count {
            let rule = NSView()
            rule.wantsLayer = true
            rule.layer?.backgroundColor = NSColor(a.border).withAlphaComponent(0.23).cgColor
            let label = NSTextField(labelWithString: ""), value = NSTextField(labelWithString: "")
            label.font = text.font
            label.textColor = NSColor(a.dimmed)
            value.font = text.font
            value.textColor = NSColor(a.foreground)
            value.alignment = .right
            value.lineBreakMode = .byTruncatingHead
            let icon = NSImageView()
            [rule, label, value, icon].forEach(addSubview)
            rows.append((rule, label, value, icon))
        }
        let tableTop = bounds.height - CGFloat(info.count) * rowH - pad
        let labelH = ceil(heading.intrinsicContentSize.height)
        heading.frame = NSRect(x: pad * 2, y: tableTop - labelH - pad / 2, width: width - pad * 3, height: labelH)
        sectionRule.frame = NSRect(x: 1, y: heading.frame.minY - pad, width: max(0, width - 1), height: 1)
        sectionRule.isHidden = info.isEmpty
        heading.isHidden = info.isEmpty
        for (i, r) in rows.enumerated() {
            let on = i < info.count
            [r.rule, r.label, r.value, r.icon].forEach { $0.isHidden = !on }
            guard on else { continue }
            let y = tableTop + CGFloat(i) * rowH, h = ceil(r.label.intrinsicContentSize.height)
            r.rule.frame = NSRect(x: 1, y: y, width: max(0, width - 1), height: 1)
            r.rule.isHidden = i == 0
            r.label.stringValue = info[i].label
            r.label.frame = NSRect(x: pad * 2, y: y + ((rowH - h) / 2).rounded(), width: (width - pad * 4) * 0.4, height: h)
            r.value.stringValue = info[i].value
            // A label clips its last glyph at its exact width, so it gets a little more.
            let valueW = min(ceil(r.value.intrinsicContentSize.width) + 4, (width - pad * 4) * 0.6)
            r.value.frame = NSRect(x: width - pad * 2 - valueW, y: r.label.frame.minY, width: valueW, height: h)
            if let path = info[i].iconPath {
                let s = (rowH * 0.6).rounded()
                r.icon.image = NSWorkspace.shared.icon(forFile: path)
                r.icon.frame = NSRect(x: r.value.frame.minX - s - pad / 2, y: y + (rowH - s) / 2, width: s, height: s)
            } else {
                r.icon.isHidden = true
            }
        }

        // The preview fills what is left above.
        let area = NSRect(x: pad * 2, y: pad, width: width - pad * 3,
                          height: max(0, (info.isEmpty ? bounds.height : heading.frame.minY - pad) - pad * 2))
        switch detail.preview {
        case .terminal(let s):
            image.isHidden = true
            image.image = nil
            text.isHidden = true
            terminal.isHidden = false
            var lines = TerminalText.parse(s)
            while let last = lines.last, last.allSatisfy({ $0.text.allSatisfy(\.isWhitespace) }) { lines.removeLast() }
            // Scrolled back, new lines at the end push the end further away, so the text shown stays put.
            if detail.group == nil || detail.group != termGroup { termBack = 0 }
            else if termBack > 0 { termBack += max(0, lines.count - termLines.count) }
            termGroup = detail.group
            termLines = lines
            termArea = area
            termFont = terminalFont(lines, width: area.width)
            layoutTerminal()
        case .text(let s):
            termGroup = nil
            image.isHidden = true
            image.image = nil
            terminal.isHidden = true
            text.isHidden = false
            text.lineBreakMode = detail.wrapsWords ? .byWordWrapping : .byCharWrapping
            text.cell?.truncatesLastVisibleLine = true
            text.stringValue = String(s.prefix(4000))
            let lineH = ceil((text.font?.ascender ?? 10) - (text.font?.descender ?? 0) + (text.font?.leading ?? 0)) + 1
            text.maximumNumberOfLines = max(1, Int(area.height / lineH))
            let fit = text.sizeThatFits(NSSize(width: area.width, height: .greatestFiniteMagnitude))
            text.frame = NSRect(x: area.minX, y: area.minY, width: area.width, height: min(area.height, ceil(fit.height)))
        case .image(let url, let decrypt):
            termGroup = nil
            text.isHidden = true
            terminal.isHidden = true
            image.isHidden = false
            image.frame = area
            showImage(url, decrypt: decrypt, id: detail.id, in: area.size)
        }
    }

    /// The last image previews, at the size they were shown.
    private static let previews: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 8
        return cache
    }()

    /// Shows the image file, no larger than `area`. Reading a large image takes 100 ms, so it is read off
    /// the main thread, at the size it shows and no larger; the pane is empty until then.
    private func showImage(_ url: URL, decrypt: (@Sendable (Data) -> Data?)?, id: String, in area: NSSize) {
        let scale = window?.backingScaleFactor ?? 2
        let key = "\(url.path) \(Int(area.width))x\(Int(area.height))@\(scale)" as NSString
        if let hit = Self.previews.object(forKey: key) { image.image = hit; return }
        image.image = nil
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let (pixels, size) = DetailView.preview(url, decrypt: decrypt, fitting: area, scale: scale) else { return }
            DispatchQueue.main.async { [weak self] in
                let made = NSImage(cgImage: pixels, size: size)
                DetailView.previews.setObject(made, forKey: key)
                // The selection may have moved on.
                if let self, self.shown == id { self.image.image = made }
            }
        }
    }

    /// The image's pixels for a preview in `area`, and the size in points to show them at: the image's
    /// own size (a Retina screenshot is half its pixels), made smaller to fit, never larger.
    nonisolated private static func preview(_ url: URL, decrypt: (@Sendable (Data) -> Data?)?, fitting area: NSSize, scale: CGFloat) -> (CGImage, NSSize)? {
        guard area.width > 0, area.height > 0 else { return nil }
        let source: CGImageSource?
        if let decrypt {
            guard let raw = try? Data(contentsOf: url), let plain = decrypt(raw) else { return nil }
            source = CGImageSourceCreateWithData(plain as CFData, nil)
        } else {
            source = CGImageSourceCreateWithURL(url as CFURL, nil)
        }
        guard let source,
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              var w = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue,
              var h = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue, w > 0, h > 0 else { return nil }
        var dpiW = (props[kCGImagePropertyDPIWidth] as? NSNumber)?.doubleValue ?? 72
        var dpiH = (props[kCGImagePropertyDPIHeight] as? NSNumber)?.doubleValue ?? 72
        if dpiW <= 0 { dpiW = 72 }
        if dpiH <= 0 { dpiH = 72 }
        // Orientations 5 to 8 turn the image on its side.
        if let o = (props[kCGImagePropertyOrientation] as? NSNumber)?.intValue, o >= 5 { swap(&w, &h); swap(&dpiW, &dpiH) }
        let points = NSSize(width: w * 72 / dpiW, height: h * 72 / dpiH)
        let k = min(1, area.width / points.width, area.height / points.height)
        let shown = NSSize(width: points.width * k, height: points.height * k)
        let edge = min(max(w, h), (max(shown.width, shown.height) * scale).rounded(.up))
        let options = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                       kCGImageSourceShouldCacheImmediately: true,
                       kCGImageSourceThumbnailMaxPixelSize: Int(max(1, edge))] as CFDictionary
        guard let pixels = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else { return nil }
        return (pixels, shown)
    }

    /// The lines that fit, ending `termBack` lines before the last.
    private func layoutTerminal() {
        terminal.font = termFont
        let fit = terminalRows
        termBack = min(termBack, max(0, termLines.count - fit))
        let end = termLines.count - termBack
        terminal.attributedStringValue = styled(termLines[max(0, end - fit)..<end], font: termFont)
        let h = min(termArea.height, ceil(terminal.intrinsicContentSize.height))
        terminal.frame = NSRect(x: termArea.minX, y: termArea.maxY - h, width: termArea.width, height: h)
    }

    /// Height of one terminal line, in points.
    var terminalLineHeight: CGFloat { ceil(termFont.ascender - termFont.descender + termFont.leading) }

    /// How many terminal lines fit.
    var terminalRows: Int { max(1, Int(termArea.height / terminalLineHeight) - 1) }

    /// A terminal preview is showing.
    var showsTerminal: Bool { !isHidden && !terminal.isHidden }

    /// Scrolls the terminal preview back (positive) or toward its end (negative) by whole lines; false
    /// when no terminal preview is showing.
    @discardableResult
    func scrollTerminal(_ lines: Int) -> Bool {
        guard showsTerminal else { return false }
        termBack = max(0, termBack + lines)
        layoutTerminal()
        return true
    }

    /// The terminal font: with terminal_fit, sized so the widest line fills the width, no smaller than
    /// the default and no bigger than font_size.
    private func terminalFont(_ lines: [[TerminalText.Run]], width: CGFloat) -> NSFont {
        let base = (a.fontSize * 0.7).rounded()
        let plain = NSFont.monospacedSystemFont(ofSize: base, weight: .regular)
        guard a.terminalFit else { return plain }
        // The widest line, without the spaces at its end; counted in place, with no copy of the text.
        let cols = lines.map { line in
            var count = 0, trailing = 0
            for run in line {
                for ch in run.text {
                    count += 1
                    trailing = ch.isWhitespace ? trailing + 1 : 0
                }
            }
            return count - trailing
        }.max() ?? 0
        guard cols > 0 else { return plain }
        let advance = ("M" as NSString).size(withAttributes: [.font: plain]).width
        let size = (base * width * 0.98 / (CGFloat(cols) * advance) * 2).rounded(.down) / 2
        return NSFont.monospacedSystemFont(ofSize: min(max(base, size), max(base, a.fontSize)), weight: .regular)
    }

    /// Terminal lines in their colors and styles; the default colors are the panel's.
    private func styled(_ lines: ArraySlice<[TerminalText.Run]>, font: NSFont) -> NSAttributedString {
        let out = NSMutableAttributedString()
        let para = NSMutableParagraphStyle()
        para.lineBreakMode = .byClipping
        let bold = NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask)
        let italic = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask)
        func color(_ c: TerminalText.Color) -> NSColor {
            let v = c.components
            return NSColor(srgbRed: CGFloat(v.r) / 255, green: CGFloat(v.g) / 255, blue: CGFloat(v.b) / 255, alpha: 1)
        }
        for (n, line) in lines.enumerated() {
            if n > 0 { out.append(NSAttributedString(string: "\n", attributes: [.font: font, .paragraphStyle: para])) }
            for run in line {
                let st = run.style
                var fg = st.foreground.map(color) ?? NSColor(a.foreground)
                var bg = st.background.map(color)
                if st.inverse { (fg, bg) = (bg ?? NSColor(a.background), fg) }
                if st.dim { fg = fg.withAlphaComponent(0.55) }
                var attrs: [NSAttributedString.Key: Any] = [
                    .font: st.bold ? bold : st.italic ? italic : font, .foregroundColor: fg, .paragraphStyle: para,
                ]
                if let bg { attrs[.backgroundColor] = bg }
                if st.underline { attrs[.underlineStyle] = NSUnderlineStyle.single.rawValue }
                if st.strike { attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
                out.append(NSAttributedString(string: run.text, attributes: attrs))
            }
        }
        return out
    }
}
