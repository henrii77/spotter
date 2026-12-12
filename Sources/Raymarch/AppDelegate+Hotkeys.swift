import AppKit
import RaymarchCore

extension AppDelegate {
    // MARK: Item hotkeys

    /// The hotkey set for an app (matched by name, ignoring case) or a command.
    func hotkey(for target: HotkeyTarget) -> KeyCombo? {
        switch target {
        case .app(let name): appHotkeyIndex[name.lowercased()]
        case .command(let id): config.commandHotkeys[id]
        }
    }

    /// Writes a hotkey for an item into the config file (nil removes it), then reloads.
    /// Any other item using the same keys loses them. Returns a message for the footer.
    func setHotkey(_ combo: KeyCombo?, for target: HotkeyTarget) -> String {
        let label: String
        switch target {
        case .app(let name): label = name
        case .command(let id): label = commands.first { $0.id == id }?.title ?? id
        }
        if let combo {
            let reserved = [config.hotkey] + [config.colorPicker.hotkey].compactMap { $0 }
            if reserved.contains(combo) { return "\(combo.symbols.joined()) is already a Spotter shortcut" }
        }
        guard let url = configURL, var text = try? String(contentsOf: url, encoding: .utf8) else {
            return "Couldn't read the config"
        }
        func write(_ table: String, _ key: String, _ value: String?) {
            text = ConfigWriter.set(text, table: table, key: key, value: value)
        }
        if let combo {
            for (name, c) in config.appHotkeys where c == combo && target != .app(name) { write("hotkeys.apps", name, nil) }
            for (id, c) in config.commandHotkeys where c == combo && target != .command(id) { write("hotkeys.commands", id, nil) }
        }
        switch target {
        case .app(let name):
            // Reuse the key as already written, so "safari" and "Safari" don't both end up in the file.
            let key = config.appHotkeys.keys.first { $0.lowercased() == name.lowercased() } ?? name
            write("hotkeys.apps", key, combo?.configString)
        case .command(let id):
            // Removing a hotkey the defaults set writes "" over it, so the default doesn't come back.
            let fallback = Config.standard.commandHotkeys[id] == nil ? nil : ""
            write("hotkeys.commands", id, combo?.configString ?? fallback)
        }
        do {
            _ = try Config.parse(text)
            try text.write(to: url, atomically: true, encoding: .utf8)
        } catch {
            return "Couldn't save: \(error)"
        }
        reloadNow()
        return combo.map { "\(label): \($0.symbols.joined(separator: " "))" } ?? "Removed hotkey for \(label)"
    }

    /// A command's hotkey with text typed in the root search: the command takes that text, if it can.
    func runWithTyped(_ command: Command) -> Bool {
        guard panel.isVisible, panel.mode.name == AgentRows.rootMode, let withText = command.withText else { return false }
        let typed = panel.query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !typed.isEmpty else { return false }
        withText(typed)
        return true
    }

    func unregisterHotKeys() {
        hotKey = nil
        colorHotKey = nil
        itemHotKeys = []
    }

    private func registerItemHotKeys() {
        itemHotKeys = []
        for (name, combo) in config.appHotkeys {
            let hk = HotKey(combo: combo) { [weak self] in
                guard let self else { return }
                if panel.isVisible { panel.dismiss(restoreFocus: false) }
                if let app = apps.first(where: { $0.name.lowercased() == name.lowercased() }) {
                    recordLaunch("app:" + app.path)
                    NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: app.path),
                                                       configuration: NSWorkspace.OpenConfiguration())
                } else {
                    NSLog("raymarch: no app named \(name) for hotkey \(combo)")
                }
            }
            if let hk { itemHotKeys.append(hk) } else { NSLog("raymarch: could not register hotkey \(combo) for \(name)") }
        }
        for (id, combo) in config.commandHotkeys {
            let release = commands.first(where: { $0.id == id })?.release
            let hk = HotKey(combo: combo, release: release) { [weak self] in
                guard let self, let command = commands.first(where: { $0.id == id }) else { return }
                recordLaunch("command:" + id)
                guard PermissionSession.shared.ready(for: id) else { return }
                if runWithTyped(command) { return }
                if panel.isVisible && !command.keepsOpen { panel.dismiss() }
                command.run()
            }
            if let hk { itemHotKeys.append(hk) } else { NSLog("raymarch: could not register hotkey \(combo) for \(id)") }
        }
    }

    func registerHotKey() {
        registerItemHotKeys()
        hotKey = nil
        hotKey = HotKey(combo: config.hotkey) { [weak self] in
            guard let self else { return }
            // The main shortcut always closes an open panel, whatever it is showing.
            // With close_on_focus_loss off, an open panel without focus gets it back first.
            if PermissionSession.shared.active && !PermissionSession.shared.visitingSettings { panel.dismiss(restoreFocus: false) }
            else if panel.lostFocus { panel.refocus() }
            else if panel.isVisible { panel.dismiss() } else { toggle(appsMode, named: "apps", query: rootQuery) }
        }
        if hotKey == nil { NSLog("raymarch: could not register hotkey \(config.hotkey)") }
        colorHotKey = nil
        if let combo = config.colorPicker.hotkey {
            colorHotKey = HotKey(combo: combo) { [weak self] in
                guard let self else { return }
                if panel.isVisible { panel.dismiss() }
                colorPicker.pick()
            }
            if colorHotKey == nil { NSLog("raymarch: could not register hotkey \(combo)") }
        }
    }

    /// Reminder shortcuts that should close the panel: ones with a modifier (so typing a query never
    /// matches) that aren't Raymarch's own hotkeys.
    var reminderCombos: Set<KeyCombo> {
        let own: Set<KeyCombo> = [config.hotkey, config.colorPicker.hotkey].compactMap { $0 }.reduce(into: []) { $0.insert($1) }
        return Set(appShortcuts.values.compactMap { ShortcutImport.combo(forKeys: $0.keys) })
            .filter { !$0.modifiers.isEmpty && !own.contains($0) }
    }

    /// Rescans only when something the index depends on may have changed.
    func rescanIfNeeded() {
        if appsDirty || Date().timeIntervalSince(lastScan) > 600 || currentImportStamps() != importStamps { rescan() }
    }

    private func currentImportStamps() -> [Date?] {
        config.shortcutImports.map {
            try? FileManager.default.attributesOfItem(atPath: ($0 as NSString).expandingTildeInPath)[.modificationDate] as? Date
        }
    }

    /// Watches the search paths, so adding, removing or moving an app marks the index for a rescan.
    private func watchSearchPaths() {
        let paths = config.search.paths.map { ($0 as NSString).expandingTildeInPath }
            .filter { FileManager.default.fileExists(atPath: $0) }
        guard appWatcher?.paths != paths else { return }
        appWatcher = DirectoryWatcher(paths: paths) { [weak self] in
            MainActor.assumeIsolated { self?.appsDirty = true }
        }
    }

    func rescan() {
        appsDirty = false
        lastScan = Date()
        importStamps = currentImportStamps()
        watchSearchPaths()
        let search = config.search
        let imports = config.shortcutImports, manual = config.appShortcuts
        Task.detached(priority: .userInitiated) {
            let found = AppIndex.scan(paths: search.paths, maxDepth: search.maxDepth)
            let shortcuts = ShortcutImport.suggestions(ShortcutImport.load(paths: imports), manual: manual, apps: found) {
                Bundle(path: $0)?.bundleIdentifier
            }
            await MainActor.run {
                if shortcuts != self.appShortcuts {
                    self.appShortcuts = shortcuts
                    if found == self.apps {
                        if self.panel.isVisible { if self.panel.mode.name == "apps" { self.panel.requery() } } else { self.prewarm() }
                    }
                }
                guard found != self.apps else { return }
                let points = LauncherPanel.iconPoints(self.config)
                let scale = NSScreen.screens.map(\.backingScaleFactor).max() ?? 2
                let paths = found.map(\.path)
                let space = self.panel.pixelSpace
                Task.detached(priority: .utility) { IconCache.shared.preload(paths, points: points, scale: scale, space: space) }
                self.apps = found
                if self.panel.isVisible { if self.panel.mode.name == "apps" { self.panel.requery() } } else { self.prewarm() }
            }
        }
    }
}
