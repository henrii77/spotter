import AppKit
import RaymarchCore

extension AppDelegate {
    func applyExtensions() {
        AgentRows.typedLast = config.search.agentsLast
        activeExtensions = allExtensions.filter { ext in
            let id = type(of: ext).id
            guard let settings = config.extensions[id], settings.enabled else { return false }
            do { try ext.apply(settings); return true }
            catch { NSLog("raymarch: extension \(id) is off: \(error)"); return false }
        }
        for ext in allExtensions where !activeExtensions.contains(where: { $0 === ext }) { ext.disable() }
    }

    /// Re-reads the config even if the file looks unchanged, and applies it.
    func reloadNow() {
        configModified = nil
        if reloadConfig() { applyConfig() }
        rescan()
        if panel.isVisible { panel.reloadResults() }
    }

    func applyConfig() {
        panel.apply(config: config)
        LoginItem.sync(enabled: config.launchAtLogin)
        AgentRows.folderLimit = config.search.agentFolder
        Fuzzy.anyWordOrder = config.search.anyWordOrder
        colorPicker.apply(config.colorPicker)
        registerHotKey()
        watchConfig()
    }

    /// live_reload: applies the config as soon as it is saved, redrawing the launcher if it is open.
    /// Watches the directory, since editors often replace the file instead of writing into it.
    func watchConfig() {
        guard config.liveReload, let dir = configURL?.resolvingSymlinksInPath().deletingLastPathComponent().path else {
            configWatcher = nil
            return
        }
        guard configWatcher?.paths != [dir] else { return }
        configWatcher = DirectoryWatcher(paths: [dir], latency: 0.1) { [weak self] in
            guard let self, reloadConfig() else { return }
            applyConfig()
            if panel.isVisible { panel.reloadResults() }
        }
    }
}
