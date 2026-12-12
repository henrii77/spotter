import AppKit
import RaymarchCore

extension LauncherPanel {
    func layoutFooter(height: CGFloat) {
        let a = config.appearance, pad = a.padding, fh = footerHeight
        guard a.footer else { return }
        // The first menu entry is the action performed by Return.
        let entries = overlay == .none ? menuEntries : []
        let shownEntries = mode.name == "apps" ? Array(entries.prefix(1)) : entries.filter(\.inFooter)
        let state = FooterState(height: height, status: statusText,
                                hints: shownEntries.map { FooterState.Hint(title: $0.title, keys: $0.keys) },
                                back: mode.onClose != nil)
        if state == footerState {
            for i in footerHints.indices { footerHints[i].run = shownEntries[i].run }
            return
        }
        footerState = state
        footer.frame = NSRect(x: 0, y: height - fh, width: a.width, height: fh)
        footerLine.frame = NSRect(x: 0, y: 0, width: a.width, height: 1)
        let keys = actionsKeys.intrinsicContentSize
        actionsKeys.frame = NSRect(x: a.width - pad * 2.5 - ceil(keys.width), y: ((fh - keys.height) / 2).rounded(),
                                   width: ceil(keys.width), height: ceil(keys.height))
        let label = actionsLabel.intrinsicContentSize
        actionsLabel.frame = NSRect(x: actionsKeys.frame.minX - pad - ceil(label.width), y: ((fh - label.height) / 2).rounded(),
                                    width: ceil(label.width), height: ceil(label.height))
        // In a sub-view the close key's caps and "Back" lead on the left.
        var left = pad * 1.5
        backKeys.isHidden = !state.back
        backLabel.isHidden = !state.back
        if state.back {
            let ks = backKeys.intrinsicContentSize, ls = backLabel.intrinsicContentSize
            backKeys.frame = NSRect(x: left, y: ((fh - ks.height) / 2).rounded(), width: ceil(ks.width), height: ceil(ks.height))
            backLabel.frame = NSRect(x: backKeys.frame.maxX + pad, y: ((fh - ls.height) / 2).rounded(),
                                     width: ceil(ls.width) + 2, height: ceil(ls.height))
            left = backLabel.frame.maxX + pad * 2
        }
        // A status message keeps the room it needs (up to half the footer); it truncates past that.
        let statusWidth = statusText.isEmpty ? 0 : min(ceil(status.intrinsicContentSize.width), a.width / 2)
        let leftLimit = left + (statusWidth > 0 ? statusWidth + pad * 2 : 0)
        let hintsRight = actionsLabel.frame.minX - pad * 3
        let available = hintsRight - leftLimit
        footerHints.forEach { $0.label.isHidden = true; $0.keys.isHidden = true }
        footerHints = []
        var groups: [(NSTextField, KeycapsView, CGFloat, () -> Void)] = []
        var used: CGFloat = 0
        for entry in shownEntries {
            // A hint's views are made once and kept in the footer, hidden while it isn't offered.
            let name = entry.title + "\u{1}" + entry.keys.joined(separator: "\u{1}")
            let (label, caps) = hintViews[name] ?? {
                let label = NSTextField(labelWithString: entry.title)
                label.font = actionsLabel.font
                label.textColor = NSColor(a.foreground)
                label.sizeToFit()
                label.frame.size.width = ceil(label.frame.width) + 2 // labels clip their last glyph at the exact width
                let caps = KeycapsView()
                caps.font = actionsKeys.font
                caps.textColor = actionsKeys.textColor
                caps.borderColor = actionsKeys.borderColor
                caps.fillColor = actionsKeys.fillColor
                caps.keys = entry.keys
                label.isHidden = true
                caps.isHidden = true
                footer.addSubview(label)
                footer.addSubview(caps)
                hintViews[name] = (label, caps)
                return (label, caps)
            }()
            let w = label.frame.width + (entry.keys.isEmpty ? 0 : pad + ceil(caps.intrinsicContentSize.width))
            guard used + w + (groups.isEmpty ? 0 : pad * 2) <= available else { break }
            used += w + (groups.isEmpty ? 0 : pad * 2)
            groups.append((label, caps, w, entry.run))
        }
        let dividerHeight = ceil(actionsLabel.intrinsicContentSize.height * 0.8)
        footerActionDivider.isHidden = groups.isEmpty
        footerActionDivider.frame = NSRect(x: (hintsRight + pad * 1.5).rounded(), y: ((fh - dividerHeight) / 2).rounded(),
                                           width: 1, height: dividerHeight)
        var right = hintsRight
        for (label, caps, w, run) in groups.reversed() {
            let x = right - w
            let ls = label.frame.size, ks = caps.intrinsicContentSize
            label.frame = NSRect(x: x, y: ((fh - ls.height) / 2).rounded(), width: ls.width, height: ceil(ls.height))
            caps.frame = NSRect(x: label.frame.maxX + pad, y: ((fh - ks.height) / 2).rounded(),
                                width: ceil(ks.width), height: ceil(ks.height))
            caps.isHidden = caps.keys.isEmpty
            label.isHidden = false
            footerHints.insert((label, caps, run), at: 0)
            right = x - pad * 2
        }
        let sh = ceil(status.intrinsicContentSize.height)
        status.frame = NSRect(x: left, y: ((fh - sh) / 2).rounded(),
                              width: max(0, right - left), height: sh)
    }

    func layoutMenu(height: CGFloat) {
        if overlay == .none {
            if !actionsMenuView.isHidden { actionsMenuView.isHidden = true }
            return
        }
        let a = config.appearance, pad = a.padding
        // The same popup shows the actions, or the recorder while a hotkey is being set.
        var entries: [MenuEntry]
        var recording = false
        let searching = overlay == .actions && a.actionsSearch
        switch overlay {
        case .actions: entries = shownEntries
        case .recording(_, let title):
            recording = true
            entries = [MenuEntry(title: "Hotkey for \(title)", keys: []) {},
                       MenuEntry(title: recordingHint, keys: config.keybinds.close.first?.symbols ?? []) {}]
        case .none: entries = []
        }
        // The search text matches no action: one dimmed row says so.
        let noMatch = searching && entries.isEmpty && !menuEntries.isEmpty
        if noMatch { entries = [MenuEntry(title: "No actions", keys: []) {}] }
        actionsMenuView.isHidden = entries.isEmpty
        guard !entries.isEmpty else { return }
        menuSelected = min(menuSelected, entries.count - 1)
        let rowH = a.rowHeight + pad / 2, inset = pad * 1.5
        let width = min(max(320, a.width * 0.45), a.width - pad * 2)
        menuHeading.stringValue = recording || selected >= results.count ? "" : results[selected].title
        menuHeading.isHidden = menuHeading.stringValue.isEmpty
        let titleHeight = menuHeading.isHidden ? 0 : ceil(menuHeading.intrinsicContentSize.height)
        let headingH = menuHeading.isHidden ? 0 : titleHeight + inset
        menuHeading.frame = NSRect(x: inset + pad, y: inset, width: width - 2 * (inset + pad), height: titleHeight)
        // The search field is under the rows, so it stays in its place while the list changes.
        let searchH = searching ? max(rowH, menuFieldHeight + pad * 2) : 0
        let room = height - footerHeight - searchH - headingH - pad * 4
        let count = min(entries.count, menuRows.count, max(1, Int(room / rowH)))
        menuFirst = max(0, menuSelected - count + 1)
        let rowsH = CGFloat(count) * rowH + headingH + pad * 2
        let menuH = rowsH + searchH
        menuField.isHidden = !searching
        menuFieldLine.isHidden = !searching
        if searching {
            menuFieldLine.frame = NSRect(x: 0, y: rowsH, width: width, height: 1)
            menuField.frame = NSRect(x: inset + pad - 2, y: rowsH + ((searchH - menuFieldHeight) / 2).rounded(),
                                     width: width - 2 * (inset + pad) + 4, height: menuFieldHeight)
        }
        let x = a.actionsMenu == "right" ? a.width - pad - width : pad
        actionsMenuView.frame = NSRect(x: x, y: height - footerHeight - pad - menuH, width: width, height: menuH)
        for (i, row) in menuRows.enumerated() {
            row.isHidden = i >= count
            guard i < count else { continue }
            let index = menuFirst + i
            row.frame = NSRect(x: pad, y: pad + headingH + CGFloat(i) * rowH, width: width - pad * 2, height: rowH)
            row.label.stringValue = entries[index].title
            row.label.textColor = NSColor(recording && i == 1 ? a.accent : noMatch ? a.dimmed : a.foreground)
            row.shortcut.keys = entries[index].keys
            row.shortcut.isHidden = entries[index].keys.isEmpty
            let keys = row.shortcut.intrinsicContentSize
            row.shortcut.frame = NSRect(x: row.frame.width - inset - ceil(keys.width), y: ((rowH - keys.height) / 2).rounded(),
                                        width: ceil(keys.width), height: ceil(keys.height))
            let lh = ceil(row.label.intrinsicContentSize.height)
            row.label.frame = NSRect(x: inset, y: ((rowH - lh) / 2).rounded(),
                                     width: max(0, row.shortcut.frame.minX - inset - pad), height: lh)
            row.layer?.backgroundColor = !recording && !noMatch && index == menuSelected ? NSColor(a.selection).cgColor : NSColor.clear.cgColor
        }
    }

    /// The actions the menu shows: all of them, or those its search text matches, best match first.
    var shownEntries: [MenuEntry] {
        let all = menuEntries
        guard config.appearance.actionsSearch, !menuQuery.isEmpty else { return all }
        return ActionSearch.matching(menuQuery, in: all.map(\.title)).map { all[$0] }
    }

    /// What the actions menu offers for the selected item.
    private var menuEntries: [MenuEntry] {
        guard selected < results.count else { return [] }
        let item = results[selected]
        var entries = [MenuEntry(title: item.launchTitle, keys: config.keybinds.launch.first?.symbols ?? [], inFooter: false) {
            [unowned self] in
            launchSelected()
        }]
        if let forceKill = item.forceKill {
            entries.append(MenuEntry(title: "Force Kill", keys: config.keybinds.forceQuit.first?.symbols ?? [], inFooter: false) {
                [unowned self] in
                overlay = .none
                forceKill()
            })
        }
        if let target = item.hotkeyTarget {
            // An app's footer shows only Actions; its actions are all in the menu.
            entries.append(MenuEntry(title: "Set Hotkey", keys: config.keybinds.setHotkey.first?.symbols ?? [],
                                     inFooter: item.quit == nil) {
                [unowned self] in startRecording(target, title: item.title)
            })
            if hotkeyFor(target) != nil {
                entries.append(MenuEntry(title: "Remove Hotkey", keys: [], inFooter: false) { [unowned self] in
                    overlay = .none
                    showStatus(onRemoveHotkey(target))
                })
            }
        }
        if let close = item.closeAgent {
            entries.append(MenuEntry(title: close.title, keys: config.keybinds.closeAgent.first?.symbols ?? [], inFooter: false) {
                [unowned self] in
                overlay = .none
                close.run()
            })
        }
        if let save = item.saveLink {
            entries.append(MenuEntry(title: save.title, keys: config.keybinds.saveLink.first?.symbols ?? []) {
                [unowned self] in saveLinkSelected()
            })
        }
        if let alias = item.setAlias {
            entries.append(MenuEntry(title: "Set Alias", keys: config.keybinds.setAlias.first?.symbols ?? []) {
                [unowned self] in
                overlay = .none
                alias()
            })
        }
        if let copy = item.copy, item.copyPath == nil || item.openWithURL != nil {
            entries.append(MenuEntry(title: copy.title, keys: config.keybinds.copy.first?.symbols ?? []) {
                [unowned self] in copySelected()
            })
        }
        if let copyPath = item.copyPath {
            entries.append(MenuEntry(title: "Copy Path", keys: Self.copyPathKey.symbols, inFooter: item.openWithURL == nil) {
                [unowned self] in
                dismiss()
                copyPath()
            })
        }
        if let copyURL = item.copyFileURL {
            entries.append(MenuEntry(title: "Copy File URL", keys: [], inFooter: false) { [unowned self] in
                dismiss()
                copyURL()
            })
        }
        if let uninstall = item.uninstall {
            entries.append(MenuEntry(title: "Uninstall", keys: config.keybinds.uninstall.first?.symbols ?? [], inFooter: false) {
                [unowned self] in
                overlay = .none
                uninstall()
            })
        }
        if item.bury != nil {
            entries.append(MenuEntry(title: "Bury", keys: config.keybinds.bury.first?.symbols ?? [], inFooter: false) {
                [unowned self] in burySelected()
            })
        }
        if item.disable != nil {
            entries.append(MenuEntry(title: "Disable", keys: config.keybinds.disableCommand.first?.symbols ?? [], inFooter: false) {
                [unowned self] in disableSelected()
            })
        }
        if let file = item.openWithURL {
            entries.append(MenuEntry(title: "Open With…", keys: Self.openWithKey.symbols, inFooter: false) {
                [unowned self] in chooseApplication(for: file)
            })
        }
        if let open = item.openInApp {
            entries.append(MenuEntry(title: open.title, keys: config.keybinds.openInApp.first?.symbols ?? [], inFooter: false) {
                [unowned self] in
                if item.requiresPasteAccess, !PermissionSession.shared.accessibility() { return }
                if !item.openInAppKeepsOpen { dismiss(restoreFocus: false) }
                open.run()
            })
        }
        if item.quit != nil, item.isRunning() {
            entries.append(MenuEntry(title: "Quit", keys: config.keybinds.quit.first?.symbols ?? [], inFooter: false) {
                [unowned self] in control(.quit)
            })
            entries.append(MenuEntry(title: "Force Quit", keys: config.keybinds.forceQuit.first?.symbols ?? [], inFooter: false) {
                [unowned self] in control(.forceQuit)
            })
            entries.append(MenuEntry(title: "Restart", keys: config.keybinds.restart.first?.symbols ?? [], inFooter: false) {
                [unowned self] in control(.restart)
            })
        }
        return entries
    }

    /// Copies what the selected item pastes and closes the panel; nothing is pasted.
    func copySelected() {
        guard selected < results.count, let copy = results[selected].copy else { return }
        if results[selected].copyKeepsOpen { copy.run(); return }
        overlay = .none
        dismiss()
        copy.run()
    }

    /// True when the copy keybind is for the selected item: it has a copy action and no text is selected
    /// in the search field (⌘C copies selected text).
    var copiesItem: Bool {
        guard selected < results.count, results[selected].copy != nil else { return false }
        return (input.currentEditor()?.selectedRange.length ?? 0) == 0
    }

    /// Saves or removes the selected web address, then searches again so the list shows the change.
    func saveLinkSelected() {
        overlay = .none
        guard selected < results.count, let save = results[selected].saveLink else { return }
        let message = save.run()
        let (keptSelected, keptOffset) = (selected, offset)
        requery()
        if results.count > 0 {
            selected = min(keptSelected, results.count - 1)
            offset = min(keptOffset, selected)
            refresh()
        }
        showStatus(message)
    }

    /// Turns the selected command off; the list is searched again without it.
    func burySelected() {
        overlay = .none
        guard selected < results.count, let bury = results[selected].bury else { return }
        showStatus(bury())
    }

    func disableSelected() {
        overlay = .none
        guard selected < results.count, let disable = results[selected].disable else { return }
        showStatus(disable())
    }

    /// Quits or restarts the selected app, keeping the panel open to show the result.
    func control(_ how: AppControl) {
        overlay = .none
        guard selected < results.count, let quit = results[selected].quit else { return }
        showStatus(quit(how))
        refresh()
    }

    func appControl(for combo: KeyCombo) -> AppControl? {
        let k = config.keybinds
        if k.forceQuit.contains(combo) { return .forceQuit }
        if k.quit.contains(combo) { return .quit }
        if k.restart.contains(combo) { return .restart }
        return nil
    }
}
