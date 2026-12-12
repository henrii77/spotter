import AppKit
import RaymarchCore

extension AppDelegate {
    // MARK: Modes

    /// `--clipboard` makes `--show` and `--snapshot` open clipboard history instead of apps, and
    /// `--pick-icon` the icon styles.
    var startMode: PanelMode {
        if CommandLine.arguments.contains("--pick-icon") { return raymarch.iconMode }
        // For looking at the views that ask a question in the launcher, and at raymarch:usage.
        if CommandLine.arguments.contains("--usage") { return raymarch.usageMode }
        if let i = CommandLine.arguments.firstIndex(of: "--uninstall") {
            let next = i + 1 < CommandLine.arguments.count ? CommandLine.arguments[i + 1] : ""
            if next.hasSuffix(".app") { return uninstaller.reviewMode(forAppAt: next) }
        }
        if CommandLine.arguments.contains("--prompt") {
            return PanelPrompt(host: extensionHost).stepMode("Unlock the vault", "Raymarch keeps the vault's key in your keychain. This is asked once.",
                                                             [.secret("Master password")], "Unlock")
        }
        if CommandLine.arguments.contains("--prompt-file") {
            return PanelPrompt(host: extensionHost).fileMode("Choose the Passwords export", "In Passwords: File › Export All Passwords to File.",
                                                             types: ["csv"], button: "Import")
        }
        // For looking at dictionary:search and dictionary:reverse, with --query.
        if CommandLine.arguments.contains("--dictionary") { return dictionary.searchMode }
        if CommandLine.arguments.contains("--reverse") { return dictionary.reverseMode }
        if CommandLine.arguments.contains("--symbols"), activeExtensions.contains(where: { $0 === symbols }) { return symbols.mode(.emoji) }
        if CommandLine.arguments.contains("--unicode"), activeExtensions.contains(where: { $0 === symbols }) { return symbols.mode(.unicode) }
        return CommandLine.arguments.contains("--clipboard") ? clipboard.mode : appsMode
    }

    // MARK: Commands

    var commands: [Command] {
        let list = [
            Command(id: "pick_color", title: "Pick Color") { [unowned self] in colorPicker.pick() },
            Command(id: "color_history", title: "Color History") { [unowned self] in
                toggle(colorMode, named: "colors")
            },
            Command(id: "macos:sleep", title: "macos:sleep") { Power.sleep() },
            Command(id: "macos:restart", title: "macos:restart") { Power.restart() },
            Command(id: "macos:shut_down", title: "macos:shut_down") { Power.shutDown() },
            Command(id: "macos:empty_trash", title: "macos:empty_trash") { Trash.empty() },
            Command(id: "macos:caffeinate", title: "macos:caffeinate", keepsOpen: true,
                    stateSymbol: { Caffeinate.isOn ? "cup.and.heat.waves.fill" : nil },
                    stateTitle: { Caffeinate.isOn ? "macos:decaffeinate" : nil }) { [unowned self] in
                Caffeinate.toggle()
                if panel.isVisible { panel.updateResults() }
            },
            Command(id: "raymarch:dredge", title: "raymarch:dredge", keepsOpen: true, defaultSymbol: "tray.and.arrow.up") { [unowned self] in
                extensionHost.present(dredgeMode, "")
            },
            Command(id: "macos:procs", title: "macos:procs", keepsOpen: true) { [unowned self] in
                processMonitor.open(.procs)
            },
            Command(id: "macos:ports", title: "macos:ports", keepsOpen: true) { [unowned self] in
                processMonitor.open(.ports)
            },
        ]
        let scripts = availableScripts.sorted { $0.key < $1.key }.map { scriptCommands.command($0.key, $0.value) }
        return (list + activeExtensions.flatMap { $0.qualifiedCommands } + scripts).filter { !config.disabledCommands.contains($0.id) }
    }

    /// Adds a command to commands.disabled in the config file, then reloads. Returns a message for the footer.
    func disableCommand(_ id: String) -> String {
        guard let url = configURL, let text = try? String(contentsOf: url, encoding: .utf8) else {
            return "Couldn't read the config"
        }
        let ids = config.disabledCommands.union([id]).sorted()
        let new = ConfigWriter.set(text, table: "commands", key: "disabled",
                                   literal: "[" + ids.map(ConfigWriter.quote).joined(separator: ", ") + "]")
        do {
            _ = try Config.parse(new)
            try new.write(to: url, atomically: true, encoding: .utf8)
        } catch {
            return "Couldn't save: \(error)"
        }
        reloadNow()
        return "Disabled \(id)"
    }
}
