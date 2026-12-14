import AppKit
import RaymarchCore

extension LauncherPanel {
    static let copyPathKey = KeyCombo(keyCode: KeyCombo.keyCodes["c"]!, modifiers: [.command, .control])

    // MARK: Input

    func handle(_ event: NSEvent) -> NSEvent? {
        guard isKeyWindow else { return event }
        let combo = KeyCombo(keyCode: event.keyCode, modifiers: Modifiers(event.modifierFlags))
        let k = config.keybinds
        if !isRecordingHotkey, combo == Self.copyPathKey, selected < results.count,
           let copyPath = results[selected].copyPath {
            if !event.isARepeat {
                dismiss()
                copyPath()
            }
            return nil
        }
        if !isRecordingHotkey, combo == Self.openWithKey, selected < results.count,
           let file = results[selected].openWithURL {
            if !event.isARepeat { chooseApplication(for: file) }
            return nil
        }
        switch overlay {
        case .actions:
            let entries = shownEntries
            let search = config.appearance.actionsSearch
            // The actions key closes the menu before anything else, clear with the same key or not.
            if k.actions.contains(combo) { overlay = .none; refresh() }
            else if k.next.contains(combo) { menuSelected = (menuSelected + 1) % max(1, entries.count); refresh() }
            else if k.previous.contains(combo) { menuSelected = (menuSelected - 1 + entries.count) % max(1, entries.count); refresh() }
            else if k.launch.contains(combo), menuSelected < entries.count {
                if mode.allowsLaunchRepeat || !event.isARepeat { entries[menuSelected].run() }
            }
            else if k.setHotkey.contains(combo) { recordSelected() }
            else if k.disableCommand.contains(combo), selected < results.count, results[selected].disable != nil { disableSelected() }
            else if k.bury.contains(combo), selected < results.count, results[selected].bury != nil { burySelected() }
            else if k.saveLink.contains(combo) { saveLinkSelected() }
            else if k.setAlias.contains(combo), selected < results.count, let alias = results[selected].setAlias { overlay = .none; alias() }
            else if k.copy.contains(combo), selected < results.count, results[selected].copy != nil,
                    (menuField.currentEditor()?.selectedRange.length ?? 0) == 0 { copySelected() }
            else if k.uninstall.contains(combo), selected < results.count, let uninstall = results[selected].uninstall { overlay = .none; uninstall() }
            else if k.forceQuit.contains(combo), selected < results.count, let forceKill = results[selected].forceKill {
                overlay = .none
                forceKill()
            }
            else if let how = appControl(for: combo) { control(how) }
            else if k.clear.contains(combo), !menuQuery.isEmpty { menuField.stringValue = ""; menuQuery = ""; menuSelected = 0; refresh() }
            else if k.close.contains(combo) { overlay = .none; refresh() }
            // Other keys are typing for the menu's search field.
            else if search { return event }
            return nil
        case .recording(let target, let title):
            if k.close.contains(combo) { finishRecording("Cancelled") }
            else if combo.modifiers.isEmpty && !combo.isFunctionKey { recordingHint = "Add a modifier: ⌃ ⌥ ⇧ ⌘"; _ = title; refresh() }
            else if combo.configString == nil { recordingHint = "That key can't be used"; refresh() }
            else { finishRecording(onSetHotkey(target, combo)) }
            return nil
        case .none:
            break
        }
        if onLauncherHotkey(combo) { return nil }
        if combo.modifiers == .command, let digit = Self.digits[combo.keyCode],
           let scope = SearchScope(rawValue: digit), SearchScope.allCases.contains(where: { $0.modeName == mode.name }) {
            if !event.isARepeat { onSearchScope(scope) }
            return nil
        }
        if k.back.contains(combo), let back = mode.onClose { back() }
        else if k.clear.contains(combo), !query.isEmpty { setQuery("") }
        else if k.actions.contains(combo) {
            guard !results.isEmpty else { return nil }
            overlay = .actions
            menuSelected = 0
            refresh()
        }
        else if k.setHotkey.contains(combo) { recordSelected() }
        else if k.forceQuit.contains(combo), selected < results.count, let forceKill = results[selected].forceKill { forceKill() }
        else if let how = appControl(for: combo), selected < results.count, results[selected].quit != nil {
            control(how)
        }
        else if k.zoomIn.contains(combo) { setZoom(1) }
        else if k.zoomOut.contains(combo) { setZoom(-1) }
        else if k.zoomReset.contains(combo) { setZoom(0) }
        else if k.toggleAgents.contains(combo) { showStatus(onToggleAgents()) }
        else if k.scrollUp.contains(combo) { if !scrollTerminalPage(1) { scrollThird(-1) } }
        else if k.scrollDown.contains(combo) { if !scrollTerminalPage(-1) { scrollThird(1) } }
        else if handleGridKey(combo) {}
        else if k.next.contains(combo) { move(1) }
        else if k.previous.contains(combo) { move(-1) }
        else if k.disableCommand.contains(combo), selected < results.count, results[selected].disable != nil { disableSelected() }
        else if k.bury.contains(combo), selected < results.count, results[selected].bury != nil { burySelected() }
        else if k.saveLink.contains(combo), selected < results.count, results[selected].saveLink != nil { saveLinkSelected() }
        else if k.setAlias.contains(combo), selected < results.count, let alias = results[selected].setAlias { alias() }
        else if k.copy.contains(combo), copiesItem { copySelected() }
        else if k.uninstall.contains(combo), selected < results.count, let uninstall = results[selected].uninstall { uninstall() }
        else if k.closeAgent.contains(combo), selected < results.count, let close = results[selected].closeAgent {
            close.run()
        }
        else if k.openInApp.contains(combo), selected < results.count, results[selected].openInApp != nil {
            openInApp(results[selected])
        }
        else if mode.toggles, k.toggle.contains(combo) { if !event.isARepeat { launchSelected() } }
        else if k.launch.contains(combo) { if mode.allowsLaunchRepeat || !event.isARepeat { launchSelected() } }
        else if k.close.contains(combo) { if let back = mode.onClose { back() } else { dismiss() } }
        else if let n = Self.digits[combo.keyCode], combo.modifiers == .command {
            if mode.allowsLaunchRepeat || !event.isARepeat { launchRow(n - 1) }
        }
        else { return event }
        return nil
    }

    private static let gridArrows: [UInt16: PanelGrid.Direction] = [
        KeyCombo.keyCodes["left"]!: .left, KeyCombo.keyCodes["right"]!: .right,
        KeyCombo.keyCodes["up"]!: .up, KeyCombo.keyCodes["down"]!: .down,
    ]

    private func handleGridKey(_ combo: KeyCombo) -> Bool {
        guard combo.modifiers.isEmpty, let grid = gridLayout else { return false }
        if let direction = Self.gridArrows[combo.keyCode] {
            selected = grid.move(from: selected, toward: direction, count: results.count)
            refresh()
        } else if combo.keyCode == KeyCombo.keyCodes["pageup"] {
            scrollGrid(grid, by: -grid.rows, moveSelection: true)
        } else if combo.keyCode == KeyCombo.keyCodes["pagedown"] {
            scrollGrid(grid, by: grid.rows, moveSelection: true)
        } else {
            return false
        }
        return true
    }

    /// Key codes of the digits 1 to 9, to the digit.
    private static let digits: [UInt16: Int] = Swift.Dictionary(uniqueKeysWithValues: (1...9).map { (KeyCombo.keyCodes["\($0)"]!, $0) })

    /// Opens the row at `index` among those on screen, as ⌘1 to ⌘9 do.
    private func launchRow(_ index: Int) {
        guard index < visibleCount else { return }
        selected = offset + index
        launchSelected()
    }

    /// Moves the selection as the next and previous keybinds do.
    func moveSelection(_ delta: Int) { move(delta) }

    private func move(_ delta: Int) {
        let selection = PanelSelection(selected: selected, offset: offset)
        guard let next = selection.moving(by: delta, resultCount: results.count, visibleRows: gridLayout?.capacity ?? listCapacity) else { return }
        selected = next.selected
        offset = next.offset
        refresh()
    }

    /// Moves the list and the selection together by a third of the rows on screen, like vim's ctrl-u and
    /// ctrl-d; stops at the first and last entries instead of wrapping.
    private func scrollThird(_ direction: Int) {
        if let grid = gridLayout {
            scrollGrid(grid, by: max(1, grid.rows / 3) * direction, moveSelection: true)
            return
        }
        let selection = PanelSelection(selected: selected, offset: offset)
        guard let next = selection.paging(direction: direction, resultCount: results.count, visibleRows: listCapacity) else { return }
        selected = next.selected
        offset = next.offset
        refresh()
    }

    private func scrollGrid(_ grid: PanelGrid, by distance: Int, moveSelection: Bool) {
        let selection = PanelSelection(selected: selected, offset: offset)
        let next = grid.scrolling(selection, by: distance, moveSelection: moveSelection, count: results.count)
        if offset == next.offset { scrollRemainder = 0 }
        guard next != selection else { return }
        offset = next.offset
        selected = next.selected
        refresh()
    }

    /// Where the panel is all an agent's terminal, scroll_up and scroll_down move it back or forward by half
    /// of what shows; false elsewhere.
    private func scrollTerminalPage(_ direction: Int) -> Bool {
        mode.detailOnly && detailView.scrollTerminal(direction * max(1, detailView.terminalRows / 2))
    }

    /// Scrolls the list by whole rows, stopping at the first and last entries.
    /// The selection stays on screen, so scrolling past it drags it along.
    /// Over a terminal preview, scrolls the terminal by whole lines instead.
    override func scrollWheel(with event: NSEvent) {
        if detailView.showsTerminal, let root = contentView,
           detailView.frame.contains(root.convert(event.locationInWindow, from: nil)) {
            let lines: Int
            if event.hasPreciseScrollingDeltas {
                scrollRemainder += event.scrollingDeltaY
                let step = detailView.terminalLineHeight
                lines = Int(scrollRemainder / step)
                scrollRemainder -= CGFloat(lines) * step
            } else {
                lines = event.scrollingDeltaY > 0 ? 3 : event.scrollingDeltaY < 0 ? -3 : 0
            }
            if lines != 0 { detailView.scrollTerminal(lines) }
            return
        }
        let grid = gridLayout
        guard results.count > (grid?.capacity ?? listCapacity) else { return }
        let rowsMoved: Int
        if event.hasPreciseScrollingDeltas {
            scrollRemainder -= event.scrollingDeltaY
            let step = grid?.cellHeight ?? config.appearance.rowHeight
            rowsMoved = Int(scrollRemainder / step)
            scrollRemainder -= CGFloat(rowsMoved) * step
        } else {
            rowsMoved = event.scrollingDeltaY > 0 ? -1 : event.scrollingDeltaY < 0 ? 1 : 0
        }
        guard rowsMoved != 0 else { return }
        if let grid {
            scrollGrid(grid, by: rowsMoved, moveSelection: false)
            return
        }
        let selection = PanelSelection(selected: selected, offset: offset)
        guard let next = selection.scrolling(by: rowsMoved, resultCount: results.count, visibleRows: listCapacity) else {
            scrollRemainder = 0
            return
        }
        selected = next.selected
        offset = next.offset
        refresh()
    }

    private func footerControl(at event: NSEvent) -> (label: NSTextField, frame: NSRect, run: () -> Void)? {
        let point = footer.convert(event.locationInWindow, from: nil)
        guard !footer.isHidden, footer.bounds.contains(point), !isRecordingHotkey else { return nil }
        func bounds(_ label: NSTextField, _ keys: KeycapsView) -> NSRect {
            let frame = keys.isHidden ? label.frame : label.frame.union(keys.frame)
            return frame.insetBy(dx: -config.appearance.padding / 2, dy: -3)
        }
        let actions = bounds(actionsLabel, actionsKeys)
        if actions.contains(point), overlay == .actions || !results.isEmpty {
            return (actionsLabel, actions, { [unowned self] in
                overlay = overlay == .actions ? .none : .actions
                menuSelected = 0
                refresh()
            })
        }
        guard overlay == .none else { return nil }
        for hint in footerHints {
            let frame = bounds(hint.label, hint.keys)
            if frame.contains(point) { return (hint.label, frame, hint.run) }
        }
        return nil
    }

    func cancelFooterPress() {
        pressedFooterLabel = nil
        footerPressHighlight.isHidden = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard let pressedFooterLabel else { return super.mouseDragged(with: event) }
        let target = footerControl(at: event)
        footerPressHighlight.isHidden = target?.label !== pressedFooterLabel
        if let target, !footerPressHighlight.isHidden { footerPressHighlight.frame = target.frame }
    }

    override func mouseUp(with event: NSEvent) {
        guard let pressedFooterLabel else { return super.mouseUp(with: event) }
        let target = footerControl(at: event)
        cancelFooterPress()
        if let target, target.label === pressedFooterLabel { target.run() }
    }

    /// Clicking a row runs it.
    override func mouseDown(with event: NSEvent) {
        guard let root = contentView else { return super.mouseDown(with: event) }
        let point = root.convert(event.locationInWindow, from: nil)
        if let target = footerControl(at: event) {
            pressedFooterLabel = target.label
            footerPressHighlight.frame = target.frame
            footerPressHighlight.isHidden = false
            footer.displayIfNeeded()
            return
        }
        if overlay == .actions {
            let inMenu = actionsMenuView.convert(event.locationInWindow, from: nil)
            if let i = menuRows.indices.first(where: { !menuRows[$0].isHidden && menuRows[$0].frame.contains(inMenu) }) {
                let entries = shownEntries
                let index = menuFirst + i
                if index < entries.count { entries[index].run() }
            } else if actionsMenuView.bounds.contains(inMenu) {
                // Keep the menu open when clicking its padding or heading.
            } else {
                overlay = .none
                refresh()
            }
            return
        }
        if case .recording = overlay { return }
        if footer.frame.contains(point) {
            let p = footer.convert(event.locationInWindow, from: nil)
            if !backLabel.isHidden, backKeys.frame.union(backLabel.frame).contains(p), let back = mode.onClose {
                back()
                return
            }
        }
        let index = mode.gridCellSize != nil
            ? gridView.cell(at: gridView.convert(event.locationInWindow, from: nil))
            : rows.indices.first(where: { !rows[$0].isHidden && rows[$0].frame.contains(point) })
        guard let i = index else { return super.mouseDown(with: event) }
        selected = offset + i
        launchSelected()
    }

    func openInApp(_ item: PanelItem) {
        guard let open = item.openInApp else { return }
        if item.requiresPasteAccess, !PermissionSession.shared.accessibility() { return }
        if item.openInAppKeepsOpen { open.run(); return }
        launchAndDismiss(item, restoreFocus: false, action: open.run)
    }

    func launchSelected() {
        guard selected < results.count else { return }
        let item = results[selected]
        if case .command(let id) = item.hotkeyTarget, !PermissionSession.shared.ready(for: id) { return }
        if item.requiresPasteAccess, !PermissionSession.shared.accessibility() { return }
        if item.keepsOpen {
            item.action()
            if !PermissionSession.shared.active, overlay == .actions { overlay = .none; refresh() }
            return
        }
        launchAndDismiss(item, restoreFocus: item.restoresFocus, action: item.action)
    }

    private func launchAndDismiss(_ item: PanelItem, restoreFocus: Bool, action: () -> Void) {
        // Submit file opens and Finder reveals before extension cleanup.
        if item.opensFile {
            action()
            dismiss(restoreFocus: false)
        } else {
            dismiss(restoreFocus: restoreFocus)
            action()
        }
    }

    /// Re-runs the search for the current text in place, keeping the selection, e.g. when a status changes.
    func updateResults() {
        guard isVisible, overlay == .none else { return }
        searchKeepingSelection()
        refresh()
    }

    /// Re-runs the search for the current text keeping the selection where possible, e.g. after a config reload.
    func reloadResults() {
        searchKeepingSelection()
        refresh()
        if overlay == .actions, menuField.currentEditor() != nil { return }
        makeFirstResponder(input)
        (input.currentEditor() as? NSTextView)?.insertionPointColor = NSColor(config.appearance.foreground)
    }

    private func searchKeepingSelection() {
        let ids = results.selectionIDs
        let id = ids.flatMap { $0.indices.contains(selected) ? $0[selected] : nil }
        query = input.stringValue
        results = mode.search(query)
        if let id, let index = results.selectionIDs?.firstIndex(of: id) { selected = index }
        else { selected = min(selected, max(0, results.count - 1)) }
        if ids != nil || results.selectionIDs != nil {
            offset = max(0, min(offset, results.count - listCapacity, selected))
            if selected >= offset + listCapacity { offset = max(0, selected - listCapacity + 1) }
        } else {
            offset = min(offset, selected)
        }
    }

    func controlTextDidChange(_ obj: Notification) {
        guard obj.object as? NSTextField === menuField else { return requery() }
        menuQuery = menuField.stringValue
        menuSelected = 0
        refresh()
    }

    /// Re-runs the search for the current text, e.g. after typing or a rescan.
    /// Replaces the search text and searches again, e.g. clearing a brew command once it starts.
    func setQuery(_ query: String) {
        input.stringValue = query
        requery()
    }

    func requery() {
        query = input.stringValue
        results = mode.search(query)
        selected = 0
        offset = 0
        refresh()
    }
}
