import AppKit
import RaymarchCore

extension LauncherPanel {
    /// Places everything that moves when the results change: the footer, the menu and the window's height.
    private func layoutContents(resultsHeight: CGFloat) {
        let a = config.appearance
        let typed = !query.isEmpty
        let defaultHeading = mode.name == "apps" ? (typed ? "Search results" : "Suggestions") : (SearchScope.allCases.first { $0.modeName == mode.name }?.title ?? "Spotter")
        let heading = results.groups.last { $0.start <= offset }?.title ?? defaultHeading
        if sectionLabel.stringValue != heading { sectionLabel.stringValue = heading }
        if placeholder.isHidden != typed { placeholder.isHidden = typed }
        // An expanded launcher keeps its full height so it doesn't jump while typing.
        let height = overlay != .none || config.search.expanded || (mode.showsDetail && mode.gridCellSize == nil) ? a.height
            : headerHeight + resultsHeight + footerHeight
        layoutFooter(height: height)
        layoutMenu(height: height)

        // Keep the top edge fixed while the panel grows and shrinks.
        let top = frame.maxY
        let target = NSRect(x: frame.minX, y: top - height, width: a.width, height: height)
        if target != frame {
            setFrame(target, display: true)
            invalidateShadow()
        }
    }

    func refresh() {
        let a = config.appearance
        groupLabels.forEach { $0.isHidden = true }
        if let grid = gridLayout {
            refreshGrid(grid)
            return
        }
        gridView.isHidden = true
        let shown = mode.showsDetail && mode.detailOnly ? 0 : visibleCount
        let scale = backingScaleFactor, points = Self.iconPoints(config), space = pixelSpace
        // One column for the kind labels, as wide as the widest one showing, so key caps line up.
        var kindColumn: CGFloat = 0
        for i in 0..<shown {
            if let kind = results[offset + i].kind, !kind.standalone { kindColumn = max(kindColumn, style.kindWidth(kind.label)) }
        }
        var wanted: [RowContent] = []
        wanted.reserveCapacity(shown)
        let ownKindLimit = ((a.width - a.padding * 2) * 0.55).rounded()
        // A long folder of an agent does not take the row from the titles.
        kindColumn = min(kindColumn, ownKindLimit)
        for i in 0..<shown {
            let item = results[offset + i]
            var content = RowContent(title: item.title, sourceLabel: item.sourceLabel, keys: item.shortcut ?? [], aliases: item.aliases, busy: item.busy)
            content.working = item.working
            content.selfModify = item.selfModify
            content.finishedAgent = item.finishedAgent
            content.blockedAgent = item.blockedAgent
            if a.showIcons, let badge = item.shortcutBadge, content.keys.count > 0 {
                content.badge = IconCache.shared.icon(for: badge, points: style.caps.capHeight, scale: scale, space: space)
            }
            if let kind = item.kind {
                content.kind = kind.label
                content.kindAccent = item.quit != nil && item.isRunning()
                content.kindWidth = kind.standalone ? min(style.kindWidth(kind.label), ownKindLimit) : kindColumn
            }
            if !a.showIcons {
                content.image = nil
            } else if let path = item.iconPath {
                content.image = IconCache.shared.icon(for: path, points: points, scale: scale, space: space)
            } else if let ready = item.image {
                content.image = pixels(of: ready)
            } else {
                content.image = item.symbol.flatMap(symbolImage(_:))
            }
            wanted.append(content)
        }
        if (0..<shown).contains(where: { rows[$0].content != wanted[$0] || rows[$0].frame.width != listWidth }) { place(wanted) }
        for (i, row) in rows.enumerated() where row.isHidden != (i >= shown) { row.isHidden = i >= shown }
        var extraHeight: CGFloat = 0
        var labelsUsed = 0
        for i in 0..<shown {
            let index = offset + i
            let group = i == 0 ? results.groups.last { $0.start <= index } : results.groups.first { $0.start == index }
            let top = headerHeight + CGFloat(i) * a.rowHeight + extraHeight
            if let group, i > 0 || !config.search.expanded {
                if labelsUsed == groupLabels.count {
                    let label = NSTextField(labelWithString: "")
                    label.font = sectionLabel.font ?? font
                    label.textColor = NSColor(a.dimmed)
                    contentView?.addSubview(label, positioned: .below, relativeTo: actionsMenuView)
                    groupLabels.append(label)
                }
                let label = groupLabels[labelsUsed]
                label.stringValue = group.title
                label.frame = NSRect(x: a.padding * 2, y: top + a.padding, width: listWidth - a.padding * 2,
                                     height: ceil(label.intrinsicContentSize.height))
                label.isHidden = false
                labelsUsed += 1
                extraHeight += a.rowHeight
            }
            let y = headerHeight + CGFloat(i) * a.rowHeight + extraHeight
            if rows[i].frame.minY != y { rows[i].setFrameOrigin(NSPoint(x: a.padding, y: y)) }
        }
        let selectedRow = selected - offset
        if selectedRow >= 0 && selectedRow < shown {
            let frame = rows[selectedRow].frame
            if selectionView.frame != frame { selectionView.frame = frame }
            if selectionView.isHidden { selectionView.isHidden = false }
        } else if !selectionView.isHidden {
            selectionView.isHidden = true
        }
        layoutContents(resultsHeight: shown > 0 ? Double(shown) * a.rowHeight + extraHeight + a.padding : 0)
        layoutDetail()
    }

    /// Puts the wanted contents on screen drawing as little as possible. A row already showing what a
    /// slot wants is moved there as it is, so scrolling by a row, or typing a letter that keeps most of
    /// the list, slides drawn rows about and draws only the new ones.
    private func place(_ wanted: [RowContent]) {
        var slots = [RowView?](repeating: nil, count: rows.count)
        var taken = [Bool](repeating: false, count: rows.count)
        for i in wanted.indices where rows[i].content == wanted[i] {
            slots[i] = rows[i]
            taken[i] = true
        }
        for i in wanted.indices where slots[i] == nil {
            guard let j = rows.indices.first(where: { !taken[$0] && rows[$0].content == wanted[i] }) else { continue }
            slots[i] = rows[j]
            taken[j] = true
        }
        // Whatever is left is drawn afresh, on the rows nothing claimed.
        var spare = rows.indices.lazy.filter { !taken[$0] }.makeIterator()
        for i in slots.indices where slots[i] == nil {
            guard let j = spare.next() else { break }
            slots[i] = rows[j]
            taken[j] = true
        }
        rows = slots.compactMap { $0 }
        let a = config.appearance
        for (i, row) in rows.enumerated() {
            let y = headerHeight + Double(i) * a.rowHeight
            if row.frame.minY != y { row.setFrameOrigin(NSPoint(x: a.padding, y: y)) }
            if row.frame.width != listWidth { row.setFrameSize(NSSize(width: listWidth, height: a.rowHeight)) }
            if i < wanted.count { row.show(wanted[i]) }
        }
    }

    var listCapacity: Int {
        let headings = max(0, results.groups.count - (config.search.expanded ? 1 : 0))
        return max(1, rows.count - headings)
    }

    var visibleCount: Int { min(gridLayout?.capacity ?? listCapacity, max(0, results.count - offset)) }

    var gridLayout: PanelGrid? {
        guard let cellSize = mode.gridCellSize?() else { return nil }
        let a = config.appearance
        return PanelGrid(width: max(1, a.width - 2 * a.padding),
                         height: a.height - headerHeight - footerHeight - gridView.detailHeight,
                         cellSize: cellSize * zoom)
    }

    private func refreshGrid(_ grid: PanelGrid) {
        for row in rows where !row.isHidden { row.isHidden = true }
        selectionView.isHidden = true
        detailView.show(nil)

        offset = grid.reveal(selected, offset: offset, count: results.count)
        let shown = min(grid.capacity, max(0, results.count - offset))
        let cells = (offset..<(offset + shown)).map { index in
            let item = results[index]
            return item.gridText ?? item.title
        }
        let item = selected < results.count ? results[selected] : nil
        let height = Double(grid.rowCount(for: shown)) * grid.cellHeight + gridView.detailHeight
        gridView.frame = NSRect(x: config.appearance.padding, y: headerHeight,
                                width: grid.cellWidth * Double(grid.columns), height: height)
        gridView.isHidden = false
        gridView.show(cells, selected: item == nil ? nil : selected - offset,
                      title: item?.title ?? "No results", detail: item?.gridDetail ?? "", layout: grid)
        layoutContents(resultsHeight: height)
    }

    /// Width of the result rows: the whole panel, or the left part beside a detail pane.
    private var listWidth: CGFloat {
        let a = config.appearance
        return mode.showsDetail ? (a.width * 0.4).rounded() : a.width - a.padding * 2
    }

    /// Shows the selected item's detail beside the list, in modes that have one.
    private func layoutDetail() {
        guard mode.showsDetail, overlay == .none || overlay == .actions else { detailView.show(nil); return }
        let a = config.appearance
        let x = mode.detailOnly ? 0 : a.padding * 1.5 + listWidth
        let top = mode.detailOnly ? headerHeight : searchHeight
        let frame = NSRect(x: x, y: top, width: a.width - x, height: a.height - top - footerHeight)
        if detailView.frame != frame { detailView.frame = frame; detailView.show(nil) }
        detailView.show(selected < results.count ? results[selected].detail?() : nil)
    }

    /// How many rows fit below the search field within the configured height.
    var rowCapacity: Int {
        let a = config.appearance
        return max(1, Int((a.height - headerHeight - footerHeight) / a.rowHeight))
    }

    /// Icon edge length in points, shared with the app delegate's preloading.
    static func iconPoints(forRowHeight height: CGFloat) -> CGFloat { (height * 0.62).rounded() }

    static func iconPoints(_ config: Config) -> CGFloat { iconPoints(forRowHeight: config.appearance.rowHeight) }

    /// The color space rows are drawn in: the window's, so what they draw reaches the screen unconverted.
    var pixelSpace: CGColorSpace { colorSpace?.cgColorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)! }

    /// Spotter's own logo (`[icon]`) for "raymarch", an SF Symbol if the text names one, otherwise the
    /// text itself drawn centered. Either is drawn once
    /// into pixels at the icon's size, so a row showing it copies them instead of filling the symbol's
    /// outline again.
    private func symbolImage(_ symbol: String) -> CGImage? {
        if let cached = symbolCache[symbol] { return cached }
        let size = Self.iconPoints(config)
        let color = NSColor(config.appearance.symbols)
        let source: NSImage
        if symbol == "raymarch" {
            source = NSImage(cgImage: AppIcon.image(config.icon, pixels: 256), size: NSSize(width: size, height: size))
        } else if let sf = NSImage(systemSymbolName: symbol, accessibilityDescription: symbol)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: size * 0.7, weight: .regular)
                .applying(NSImage.SymbolConfiguration(paletteColors: [color]))) {
            source = sf
        } else {
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont(descriptor: font.fontDescriptor, size: size * 0.75) ?? font, .foregroundColor: color,
            ]
            let text = NSAttributedString(string: symbol, attributes: attrs)
            source = NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
                let t = text.size()
                text.draw(at: NSPoint(x: rect.midX - t.width / 2, y: rect.midY - t.height / 2))
                return true
            }
        }
        let image = rasterized(source, points: size)
        symbolCache[symbol] = image
        return image
    }

    /// A ready-made image as pixels; the image is kept with them so the same one is found again.
    private func pixels(of image: NSImage) -> CGImage? {
        if let hit = readyImages[ObjectIdentifier(image)] { return hit.pixels }
        guard let made = rasterized(image, points: Self.iconPoints(config)) else { return nil }
        if readyImages.count >= 256 { readyImages = [:] }
        readyImages[ObjectIdentifier(image)] = (image, made)
        return made
    }

    /// The image fitted to a square of `points`, keeping its proportions, as pixels for this window.
    private func rasterized(_ source: NSImage, points: CGFloat) -> CGImage? {
        let scale = backingScaleFactor, s = source.size
        guard s.width > 0, s.height > 0 else { return nil }
        return IconCache.bitmap(px: Int((points * scale).rounded()), space: pixelSpace) { ctx in
            ctx.scaleBy(x: scale, y: scale)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
            let k = min(points / s.width, points / s.height)
            source.draw(in: NSRect(x: (points - s.width * k) / 2, y: (points - s.height * k) / 2, width: s.width * k, height: s.height * k))
            NSGraphicsContext.restoreGraphicsState()
        }
    }

    /// Another screen has another scale and color space: what was drawn for the last one is made again.
    func windowDidChangeBackingProperties(_ notification: Notification) {
        symbolCache = [:]
        readyImages = [:]
        if contentView != nil { refresh() }
    }

    func setPlaceholder() {
        let text = mode.placeholder.isEmpty ? config.appearance.placeholder : mode.placeholder
        if placeholder.stringValue != text { placeholder.stringValue = text }
    }
}
