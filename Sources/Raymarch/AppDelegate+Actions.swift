import AppKit
import RaymarchCore

extension AppDelegate {
    /// Picked colors, newest first, behind a "Pick Color" entry; choosing a color copies it again.
    var colorMode: PanelMode {
        PanelMode(name: "colors", placeholder: config.colorPicker.placeholder) { [unowned self] q in
            let pick = PanelItem(title: "Pick Color", iconPath: nil,
                                 symbol: config.commandSymbols["pick_color"] ?? "eyedropper",
                                 kind: .command) { [unowned self] in colorPicker.pick() }
            let size = LauncherPanel.iconPoints(config)
            let border = NSColor(srgbRed: config.appearance.border.r, green: config.appearance.border.g,
                                 blue: config.appearance.border.b, alpha: config.appearance.border.a)
            let colors = colorPicker.history.entries.map { color in
                PanelItem(title: colorPicker.text(color), iconPath: nil,
                          image: colorPicker.swatch(color, size: size, border: border),
                          kind: .color) { [unowned self] in colorPicker.copy(color) }
            }
            let all = [pick] + colors
            return PanelResults(Self.isBlank(q) ? all : Fuzzy.rank(q, all, limit: .max, name: \.title))
        } onClose: { [unowned self] in
            panel.present(appsMode)
        }
    }

    /// Asks the app to quit (it may still prompt to save), kills it, or quits and reopens it.
    static func control(_ app: AppEntry, _ how: AppControl) -> String {
        let instances = RunningApps.shared.instances(of: app.path)
        guard !instances.isEmpty else { return "\(app.name) isn't running" }
        let force = how == .forceQuit
        let ok = instances.map { force ? $0.forceTerminate() : $0.terminate() }.allSatisfy { $0 }
        switch how {
        case .forceQuit: return ok ? "Force quit \(app.name)" : "Couldn't force quit \(app.name)"
        case .quit: return ok ? "Quitting \(app.name)" : "Couldn't quit \(app.name)"
        case .restart:
            guard ok else { return "Couldn't quit \(app.name)" }
            reopen(app, after: instances, activate: instances.contains { $0.isActive })
            return "Restarting \(app.name)"
        }
    }

    /// Opens the app again once every old instance has exited; gives up after 15 s (say, a save prompt left open).
    private static func reopen(_ app: AppEntry, after old: [NSRunningApplication], activate: Bool) {
        Task { @MainActor in
            for _ in 0..<150 where old.contains(where: { !$0.isTerminated }) {
                try? await Task.sleep(for: .milliseconds(100))
            }
            guard old.allSatisfy(\.isTerminated) else { return }
            let config = NSWorkspace.OpenConfiguration()
            config.activates = activate
            _ = try? await NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: app.path), configuration: config)
        }
    }

    /// Counts a launch towards usage ranking and saves the stats.
    func recordLaunch(_ key: String) {
        usage.record(key)
        catalogStore?.rankedAt = .distantPast
        let snapshot = usage
        Self.ioQueue.async {
            do { try snapshot.save(to: UsageStats.storeURL) }
            catch { NSLog("raymarch: could not save usage stats: \(error)") }
        }
    }

    /// Sends cmd+v to whichever app had focus; the panel never activates Raymarch, so that app is still frontmost.
    func pasteIntoFrontApp() {
        guard PermissionSession.shared.accessibility() else {
            NSLog("raymarch: grant Accessibility permission to paste; the entry was only copied")
            return
        }
        Self.sendPasteShortcut()
    }

    static func sendPasteShortcut() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            let src = CGEventSource(stateID: .combinedSessionState)
            for down in [true, false] {
                let e = CGEvent(keyboardEventSource: src, virtualKey: 9, keyDown: down) // 'v'
                e?.flags = .maskCommand
                e?.post(tap: .cghidEventTap)
            }
        }
    }

    func toggle(_ mode: @autoclosure () -> PanelMode, named name: String, query: @autoclosure () -> String = "") {
        if panel.lostFocus { panel.refocus(); return }
        if panel.isVisible && panel.mode.name == name { panel.dismiss(); return }
        if reloadConfig() { applyConfig() }
        if name == "apps" { rescanIfNeeded() }
        panel.present(mode(), query: query())
    }

    /// Reloads the config if the file changed; returns whether it did.
    @discardableResult
    func reloadConfig() -> Bool {
        do {
            let url = try ConfigLocation.ensureExists()
            let modified = try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date
            guard url != configURL || modified != configModified else { return false }
            configURL = url
            configModified = modified
            config = try Config.load(from: url)
            return true
        } catch {
            NSLog("raymarch: config error, keeping previous config: \(error)")
            return false
        }
    }
}
