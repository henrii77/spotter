import AppKit
import RaymarchCore

extension LauncherPanel {
    // MARK: Building

    func apply(config: Config) {
        baseConfig = config
        build(Self.zoomed(config, by: zoom))
        if isVisible { refocusAfterBuild() }
    }

    /// Rebuilding swaps the content view, which drops keyboard focus from the search field.
    private func refocusAfterBuild() {
        if mode.gridCellSize == nil, selected >= offset + listCapacity { offset = selected - listCapacity + 1; refresh() }
        makeFirstResponder(input)
        if let editor = input.currentEditor() as? NSTextView {
            editor.insertionPointColor = NSColor(config.appearance.foreground)
            editor.selectedRange = NSRange(location: (input.stringValue as NSString).length, length: 0)
        }
        if overlay == .actions { focusMenu(clear: false) }
    }

    /// The actions menu opened: its search field takes the typing.
    func focusMenu(clear: Bool) {
        if clear {
            menuField.stringValue = ""
            menuQuery = ""
            menuSelected = 0
        }
        guard config.appearance.actionsSearch else { return }
        // A hidden field does not take focus; layoutMenu gives the menu its place.
        actionsMenuView.isHidden = false
        makeFirstResponder(menuField)
        if let editor = menuField.currentEditor() as? NSTextView {
            editor.insertionPointColor = NSColor(config.appearance.foreground)
            editor.selectedRange = NSRange(location: (menuField.stringValue as NSString).length, length: 0)
        }
    }

    /// The actions menu closed: typing goes to the search bar again, the cursor after its text.
    func leaveMenu() {
        menuQuery = ""
        guard menuField.currentEditor() != nil else { return }
        makeFirstResponder(input)
        if let editor = input.currentEditor() as? NSTextView {
            editor.insertionPointColor = NSColor(config.appearance.foreground)
            editor.selectedRange = NSRange(location: (input.stringValue as NSString).length, length: 0)
        }
    }

    /// Sizes scaled by the zoom; the window keeps its configured width and height, so more or fewer rows fit.
    private static func zoomed(_ config: Config, by zoom: Double) -> Config {
        var c = config
        c.appearance.fontSize = (c.appearance.fontSize * zoom).rounded()
        c.appearance.rowHeight = (c.appearance.rowHeight * zoom).rounded()
        c.appearance.padding = (c.appearance.padding * zoom).rounded()
        return c
    }

    /// Changes the zoom by steps of 10% (0 resets it), rebuilding the panel in place.
    func setZoom(_ step: Int) {
        let z = step == 0 ? 1 : min(2.5, max(0.5, ((zoom + Double(step) * 0.1) * 10).rounded() / 10))
        guard z != zoom else { return }
        zoom = z
        UserDefaults.standard.set(z, forKey: "zoom")
        build(Self.zoomed(baseConfig, by: zoom))
        refocusAfterBuild()
        showStatus("Zoom \(Int((z * 100).rounded()))%")
    }

    private func build(_ config: Config) {
        self.config = config
        symbolCache = [:]
        readyImages = [:]
        let a = config.appearance
        font = a.font.isEmpty ? NSFont.systemFont(ofSize: a.fontSize)
            : NSFont(name: a.font, size: a.fontSize) ?? NSFont.systemFont(ofSize: a.fontSize)

        let root = FlippedView()
        root.wantsLayer = true
        root.layer?.backgroundColor = NSColor(a.background).cgColor
        root.layer?.cornerRadius = a.cornerRadius
        root.layer?.masksToBounds = true
        if a.glass {
            addGlass(to: root, a)
        } else if a.background.a < 1 {
            let backdrop = NSVisualEffectView()
            backdrop.material = .popover
            backdrop.blendingMode = .behindWindow
            backdrop.state = .active
            let bg = a.background
            backdrop.appearance = NSAppearance(named: 0.299 * bg.r + 0.587 * bg.g + 0.114 * bg.b < 0.5 ? .darkAqua : .aqua)
            backdrop.frame = root.bounds
            backdrop.autoresizingMask = [.width, .height]
            root.layer?.backgroundColor = NSColor.clear.cgColor
            root.addSubview(backdrop)
            let tint = NSView(frame: root.bounds)
            tint.autoresizingMask = [.width, .height]
            tint.wantsLayer = true
            // The material already darkens the wallpaper beneath the configured tint.
            tint.layer?.backgroundColor = NSColor(bg).withAlphaComponent(bg.a * 0.65).cgColor
            root.addSubview(tint)
        }

        field.removeFromSuperview()
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.isAutomaticTextCompletionEnabled = false
        field.contentType = nil
        if #available(macOS 15.2, *) { field.allowsWritingTools = false }
        let searchFont = NSFont(descriptor: font.fontDescriptor, size: (a.fontSize * 1.3).rounded()) ?? font
        field.font = searchFont
        placeholder.removeFromSuperview()
        placeholder.font = searchFont
        placeholder.textColor = NSColor(a.dimmed)
        placeholder.lineBreakMode = .byTruncatingTail
        root.addSubview(placeholder)
        field.textColor = NSColor(a.foreground)
        field.cell?.usesSingleLineMode = true
        field.cell?.wraps = false
        field.cell?.isScrollable = true
        fieldHeight = ceil(field.intrinsicContentSize.height)
        rowLabelHeight = Self.lineHeight(font)
        setPlaceholder()
        root.addSubview(field)
        secretField.removeFromSuperview()
        secretField.isBordered = false
        secretField.drawsBackground = false
        secretField.focusRingType = .none
        secretField.font = searchFont
        secretField.textColor = NSColor(a.foreground)
        secretField.isHidden = !mode.secret
        field.isHidden = mode.secret
        root.addSubview(secretField)
        let divider = NSView(frame: NSRect(x: 1, y: searchHeight - 1, width: a.width - 2, height: 1))
        divider.wantsLayer = true
        divider.layer?.backgroundColor = NSColor(a.border).withAlphaComponent(0.32).cgColor
        root.addSubview(divider)
        let pad = a.padding
        let contentInset = pad * 2
        groupLabels.removeAll()
        sectionLabel.removeFromSuperview()
        if config.search.expanded {
            sectionLabel.font = smallFont(0.94)
            sectionLabel.textColor = NSColor(a.dimmed)
            let labelHeight = ceil(sectionLabel.intrinsicContentSize.height)
            sectionLabel.frame = NSRect(x: contentInset, y: searchHeight + (sectionHeight - labelHeight) / 2,
                                        width: a.width - 2 * contentInset, height: labelHeight)
            root.addSubview(sectionLabel)
        }
        var fieldWidth = a.width - 2 * contentInset
        eye.removeFromSuperview()
        if a.eye {
            let eh = (fieldHeight * 0.9).rounded(), ew = (eh * EyeView.aspect).rounded()
            // In line with the text: the eye's middle is at the middle of the lowercase letters.
            let mid = headerInset + searchFont.ascender - searchFont.xHeight / 2
            eye.frame = NSRect(x: a.width - pad * 2 - ew, y: (mid - eh / 2).rounded(), width: ew, height: eh)
            eye.style(color: NSColor(a.dimmed), hole: NSColor(a.background).withAlphaComponent(1),
                      recording: a.eyeRecording.map { NSColor($0) }, sending: a.eyeSending.map { NSColor($0) })
            root.addSubview(eye)
            fieldWidth -= ew + pad
        }
        eye.setActive(a.eye && isVisible)
        field.frame = NSRect(x: contentInset, y: headerInset, width: fieldWidth, height: fieldHeight)
        secretField.frame = field.frame
        placeholder.frame = field.frame

        // The footer's height decides how many rows fit, so it is measured first.
        buildFooter(in: root, font: font)

        selectionView.removeFromSuperview()
        selectionView.wantsLayer = true
        selectionView.layer?.backgroundColor = NSColor(a.selection).cgColor
        selectionView.layer?.cornerRadius = min(8, a.cornerRadius)
        selectionView.isHidden = true
        root.addSubview(selectionView)

        // One view per row that fits. They are shuffled between these slots as the list changes (see place).
        let style = RowStyle(a, font: font, titleHeight: rowLabelHeight)
        self.style = style
        rows = (0..<rowCapacity).map { i in
            let row = RowView(style: style)
            row.frame = NSRect(x: pad, y: headerHeight + Double(i) * a.rowHeight, width: a.width - pad * 2, height: a.rowHeight)
            row.isHidden = true
            root.addSubview(row)
            return row
        }
        detailView.removeFromSuperview()
        detailView.style(a, font: font)
        detailView.isHidden = true
        root.addSubview(detailView)
        gridView.removeFromSuperview()
        gridView.style(a, font: smallFont(0.8))
        gridView.isHidden = true
        root.addSubview(gridView)
        buildMenu(in: root, font: font)
        let rim = PanelRim(color: NSColor(a.border), width: a.borderWidth, radius: a.cornerRadius)
        rim.frame = root.bounds
        root.addSubview(rim)
        contentView = root
        if launcherShadow.parent != nil { launcherShadow.fit(self) }
        invalidateShadow()
        refresh()
    }

    /// Puts liquid glass (an NSVisualEffectView blur before macOS 26) behind every other view of `root`,
    /// tinted with background at half its alpha, in place of the flat background.
    private func addGlass(to root: NSView, _ a: Config.Appearance) {
        let bg = a.background
        root.layer?.backgroundColor = NSColor.clear.cgColor
        root.appearance = NSAppearance(named: 0.299 * bg.r + 0.587 * bg.g + 0.114 * bg.b < 0.5 ? .darkAqua : .aqua)
        let glass: NSView
        if #available(macOS 26, *) {
            let g = NSGlassEffectView()
            g.cornerRadius = a.cornerRadius
            g.tintColor = NSColor(bg).withAlphaComponent(bg.a * 0.5)
            glass = g
        } else {
            let v = NSVisualEffectView()
            v.material = .hudWindow
            v.blendingMode = .behindWindow
            v.state = .active
            glass = v
        }
        glass.frame = root.bounds
        glass.autoresizingMask = [.width, .height]
        root.addSubview(glass, positioned: .below, relativeTo: nil)
    }

    /// Height of one line of text in `font`, as a label lays it out.
    static func lineHeight(_ font: NSFont) -> CGFloat {
        let probe = NSTextField(labelWithString: "Ag")
        probe.font = font
        return ceil(probe.intrinsicContentSize.height)
    }

    private func smallFont(_ scale: CGFloat) -> NSFont {
        NSFont(descriptor: font.fontDescriptor, size: config.appearance.fontSize * scale) ?? font
    }

    private func buildFooter(in root: NSView, font: NSFont) {
        let a = config.appearance
        footer.subviews.forEach { $0.removeFromSuperview() }
        cancelFooterPress()
        footerPressHighlight.wantsLayer = true
        footerPressHighlight.layer?.cornerRadius = min(5, a.cornerRadius)
        footerPressHighlight.layer?.backgroundColor = NSColor(a.foreground).withAlphaComponent(0.17).cgColor
        footer.addSubview(footerPressHighlight)
        footerHints = []
        hintViews = [:]
        footerState = nil
        footerLine.wantsLayer = true
        footerLine.layer?.backgroundColor = NSColor(a.border).cgColor
        status.font = smallFont(0.95)
        status.textColor = NSColor(a.dimmed)
        status.lineBreakMode = .byTruncatingTail
        actionsLabel.font = font
        actionsLabel.textColor = NSColor(a.dimmed)
        actionsKeys.font = smallFont(0.96)
        actionsKeys.textColor = NSColor(a.foreground)
        actionsKeys.borderColor = NSColor(a.dimmed)
        actionsKeys.keys = config.keybinds.actions.first?.symbols ?? []
        backLabel.font = actionsLabel.font
        backLabel.textColor = NSColor(a.dimmed)
        backKeys.font = actionsKeys.font
        backKeys.textColor = NSColor(a.dimmed)
        backKeys.borderColor = NSColor(a.dimmed)
        actionsKeys.fillColor = NSColor(a.foreground).withAlphaComponent(0.13)
        backKeys.fillColor = actionsKeys.fillColor
        footerActionDivider.wantsLayer = true
        footerActionDivider.layer?.backgroundColor = NSColor(a.dimmed).withAlphaComponent(0.32).cgColor
        backKeys.keys = config.keybinds.close.first?.symbols ?? ["esc"]
        for v in [footerLine, footerActionDivider, status, actionsLabel, actionsKeys, backKeys, backLabel] { footer.addSubview(v) }
        footer.isHidden = !a.footer
        root.addSubview(footer)
        footerHeight = !a.footer ? 0
            : max(ceil(actionsKeys.intrinsicContentSize.height), ceil(actionsLabel.intrinsicContentSize.height)) + a.padding * 3.25
    }

    private func buildMenu(in root: NSView, font: NSFont) {
        let a = config.appearance
        actionsMenuView.subviews.forEach { $0.removeFromSuperview() }
        actionsMenuView.wantsLayer = true
        actionsMenuView.layer?.backgroundColor = (NSColor(a.background).withAlphaComponent(1).blended(withFraction: 0.07, of: NSColor(a.foreground)) ?? NSColor(a.background)).cgColor
        actionsMenuView.layer?.borderColor = NSColor(a.border).cgColor
        actionsMenuView.layer?.borderWidth = max(1, a.borderWidth)
        actionsMenuView.layer?.cornerRadius = a.cornerRadius
        menuHeading.font = smallFont(0.90)
        menuHeading.textColor = NSColor(a.dimmed)
        menuHeading.lineBreakMode = .byTruncatingTail
        actionsMenuView.addSubview(menuHeading)
        menuRows = (0..<7).map { _ in
            let row = MenuRow()
            row.wantsLayer = true
            row.layer?.cornerRadius = min(6, a.cornerRadius)
            row.label.font = font
            row.label.lineBreakMode = .byTruncatingTail
            row.label.textColor = NSColor(a.foreground)
            row.shortcut.font = actionsKeys.font
            row.shortcut.fillColor = actionsKeys.fillColor
            row.shortcut.textColor = NSColor(a.foreground)
            row.shortcut.borderColor = NSColor(a.dimmed)
            row.addSubview(row.label)
            row.addSubview(row.shortcut)
            actionsMenuView.addSubview(row)
            return row
        }
        menuField.isBordered = false
        menuField.drawsBackground = false
        menuField.focusRingType = .none
        menuField.isAutomaticTextCompletionEnabled = false
        menuField.contentType = nil
        if #available(macOS 15.2, *) { menuField.allowsWritingTools = false }
        menuField.font = font
        menuField.textColor = NSColor(a.foreground)
        menuField.cell?.usesSingleLineMode = true
        menuField.cell?.wraps = false
        menuField.cell?.isScrollable = true
        menuField.placeholderAttributedString = NSAttributedString(string: "Search actions", attributes: [
            .font: font, .foregroundColor: NSColor(a.dimmed)])
        menuFieldHeight = ceil(menuField.intrinsicContentSize.height)
        menuFieldLine.wantsLayer = true
        menuFieldLine.layer?.backgroundColor = NSColor(a.border).cgColor
        actionsMenuView.addSubview(menuFieldLine)
        actionsMenuView.addSubview(menuField)
        actionsMenuView.isHidden = true
        root.addSubview(actionsMenuView)
    }

    private var sectionHeight: CGFloat { config.search.expanded ? rowLabelHeight + config.appearance.padding * 2 : 0 }

    var headerHeight: CGFloat { searchHeight + sectionHeight }

    /// Space above and below the search field.
    private var headerInset: CGFloat {
        ((searchHeight - fieldHeight) / 2).rounded()
    }

    /// The search band scales with row height and padding, while centering the actual field.
    var searchHeight: CGFloat {
        let a = config.appearance
        return max(a.rowHeight + a.padding * 3.25, fieldHeight + a.padding * 2)
    }
}
