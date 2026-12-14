import AppKit
import RaymarchCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    var config = Config.standard {
        didSet {
            appHotkeyIndex = [String: KeyCombo](config.appHotkeys.map { ($0.key.lowercased(), $0.value) },
                                        uniquingKeysWith: { first, _ in first })
            catalogStore = nil
            applyExtensions()
        }
    }
    /// [hotkeys.apps] keyed by lowercased app name, so each result row looks its hotkey up directly.
    var appHotkeyIndex: [String: KeyCombo] = [:]
    /// The app index is rebuilt only when this is set: by FSEvents under the search paths, a changed
    /// shortcut import file, or the index getting old. Opening the launcher otherwise does no scanning.
    var appsDirty = true
    var lastScan = Date.distantPast
    var appWatcher: DirectoryWatcher?
    /// Modification dates of the shortcut import files as of the last scan.
    var importStamps: [Date?] = []
    /// Usage stats and clipboard history are written here, off the main thread, in order.
    static let ioQueue = DispatchQueue(label: "raymarch.io", qos: .utility)
    var configURL: URL?
    var configModified: Date?
    /// Watches the config's directory while live_reload is on.
    var configWatcher: DirectoryWatcher?
    var hotKey: HotKey?
    var panel: LauncherPanel!
    var apps: [AppEntry] = [] {
        didSet { catalogStore = nil }
    }
    /// Reminder shortcuts per app path, imported from window manager configs plus [apps.shortcuts].
    var appShortcuts: [String: SuggestedShortcut] = [:] {
        didSet { catalogStore = nil }
    }
    private let reminders = ReminderWatcher()
    let colorPicker = ColorPicker()
    var colorHotKey: HotKey?
    var usage = UsageStats()
    var links = (try? SavedLinks.load(from: SavedLinks.storeURL)) ?? SavedLinks()
    /// search.link_favicons: the icons of the saved links' sites.
    let linkIcons = LinkIcons()
    /// Global hotkeys set for individual apps and commands ([hotkeys.apps], [hotkeys.commands]).
    var itemHotKeys: [HotKey] = []

    func applicationDidBecomeActive(_ notification: Notification) { PermissionSession.shared.returnedFromSettings() }

    func applicationDidFinishLaunching(_ notification: Notification) {
        _ = RunningApps.shared // start tracking running apps before the first open
        BusyMarker.set(false) // left by a copy that didn't exit cleanly
        reloadConfig()
        do { usage = try UsageStats.load(from: UsageStats.storeURL) }
        catch { NSLog("raymarch: could not read usage stats: \(error)") }
        usage.prune()
        panel = LauncherPanel(config: config)
        PermissionSession.shared.panel = panel
        linkIcons.onChange = { [unowned self] in if panel.isVisible, panel.mode.name == "apps" { panel.updateResults() } }
        if config.search.linkFavicons { linkIcons.fetchMissing(links.entries) }
        panel.onSetHotkey = { [unowned self] in setHotkey($1, for: $0) }
        panel.onRemoveHotkey = { [unowned self] in setHotkey(nil, for: $0) }
        panel.onLauncherHotkey = { [unowned self] combo in
            guard let id = config.launcherHotkeys.first(where: { $0.value == combo })?.key,
                  let command = commands.first(where: { $0.id == id }) else { return false }
            recordLaunch("command:" + id)
            guard PermissionSession.shared.ready(for: id) else { return true }
            if !runWithTyped(command) {
                if !command.keepsOpen { panel.dismiss() }
                command.run()
            }
            return true
        }
        panel.onSearchScope = { [unowned self] scope in switchSearchScope(scope) }
        panel.onToggleAgents = { [unowned self] in
            AgentRows.hidden.toggle()
            if panel.mode.name == AgentRows.rootMode { panel.updateResults() }
            return AgentRows.hidden ? "Agents hidden" : "Agents shown"
        }
        panel.hotkeyFor = { [unowned self] in hotkey(for: $0) }
        panel.onRecording = { [unowned self] recording in
            // Pause every global hotkey while recording so the keys reach the recorder.
            if recording { unregisterHotKeys() } else { registerHotKey() }
        }
        reminders.onHit = { [weak self] in
            guard let self, !panel.isRecordingHotkey, !PermissionSession.shared.active, config.closeOnFocusLoss else { return }
            panel.dismiss(restoreFocus: false) // the shortcut's owner is moving focus
        }
        panel.onVisibilityChange = { [weak self] visible in
            guard let self else { return }
            if visible { reminders.combos = reminderCombos; reminders.start() } else {
                reminders.stop()
                windowAgents.stop()
                activeExtensions.forEach { $0.panelDidClose() }
                // Once the close has settled, get the apps list drawn for the next opening.
                DispatchQueue.main.async { [weak self] in self?.prewarm() }
            }
        }
        // Talking to the login item service can take a while; it need not hold up the first open.
        let launchAtLogin = config.launchAtLogin
        DispatchQueue.main.async { LoginItem.sync(enabled: launchAtLogin) }
        colorPicker.apply(config.colorPicker)
        watchScripts()
        registerHotKey()
        watchConfig()
        rescan()
        if CommandLine.arguments.contains("--show") { panel.present(startMode) }
        if let i = CommandLine.arguments.firstIndex(of: "--snapshot"), i + 1 < CommandLine.arguments.count {
            snapshot(to: CommandLine.arguments[i + 1])
        }
        if CommandLine.arguments.contains("--bench") { bench() }
    }

    /// True during `prewarm`: the search it runs is for a hidden panel.
    var warming = false
    // MARK: Extensions

    /// Every extension Raymarch has; each is used only while its [extensions.<id>] table enables it.
    lazy var allExtensions: [LauncherExtension] = {
        var extensions: [LauncherExtension] = [
            raymarch,
            clipboard, symbols, CalculatorExtension(host: extensionHost), NaturalCalcExtension(host: extensionHost), BrewExtension(host: extensionHost), ScreenshotExtension { [unowned self] in NSColor(config.appearance.accent) },
            dictionary,
            KeePassXCExtension(host: extensionHost), SpotifyExtension(),
            pdf, FilesExtension(host: extensionHost) { [unowned self] in pdf.open($0) },
            RexExtension(host: extensionHost), TaildropExtension(host: extensionHost),
            AirDropExtension(host: extensionHost), HerdrExtension(host: extensionHost), TranscribeExtension(host: extensionHost),
            SystemSettingsExtension(host: extensionHost), MenuBarExtension(host: extensionHost), WiFiExtension(host: extensionHost),
            BluetoothExtension(host: extensionHost),
            SemanticExtension(host: extensionHost), AskExtension(host: extensionHost), DownloadsExtension(host: extensionHost),
            SteamExtension(host: extensionHost), uninstaller,
        ]
        #if canImport(VaultKit)
        extensions.append(PasswordsExtension(host: extensionHost))
        #endif
        return extensions
    }()
    /// Whether apps get the Uninstall action: [extensions.uninstall] is on.
    var uninstallOn: Bool { activeExtensions.contains { $0 === uninstaller } }
    /// Kept by name for the Uninstall action of an app's row, and for --uninstall.
    lazy var uninstaller = UninstallExtension(host: extensionHost)
    /// Kept by name for --pick-icon.
    lazy var raymarch: RaymarchExtension = {
        let r = RaymarchExtension(host: extensionHost) { [unowned self] in reloadNow() }
        r.extensionCommands = { [unowned self] id in
            allExtensions.first { type(of: $0).id == id }?.qualifiedCommands.map(\.id) ?? []
        }
        return r
    }()
    /// Kept by name for --bench and --clipboard.
    lazy var clipboard = ClipboardExtension(host: extensionHost)
    lazy var symbols = SymbolsExtension(host: extensionHost)
    /// Kept by name for --dictionary and --reverse.
    lazy var dictionary = DictionaryExtension(host: extensionHost) { [unowned self] in panel.isVisible }
    /// Kept by name: the files extension opens PDFs through it.
    private lazy var pdf = PDFExtension(host: extensionHost)
    lazy var processMonitor = ProcessMonitor(host: extensionHost) { [unowned self] in config.macosRefresh }
    var scriptWatcher: DirectoryWatcher?
    var discoveredScripts: [String: ScriptCommand] = [:]
    var availableScripts: [String: ScriptCommand] {
        // An explicitly configured invocation of a discovered file keeps its existing ID and settings.
        let configuredPaths = Set(config.scripts.values.compactMap { script -> String? in
            guard script.run.hasPrefix("./") else { return nil }
            let cwd = ((script.cwd ?? "~") as NSString).expandingTildeInPath
            return URL(fileURLWithPath: cwd).appendingPathComponent(String(script.run.dropFirst(2))).standardizedFileURL.path
        })
        return discoveredScripts.filter { !configuredPaths.contains($0.value.executablePath ?? "") }
            .merging(config.scripts) { _, configured in configured }
    }

    func watchScripts(in directory: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("scripts", isDirectory: true)) {
        let refresh = { [weak self] in
            guard let self else { return }
            let scripts = ScriptCommand.discoverRaycastScripts(in: directory)
            guard scripts != discoveredScripts else { return }
            discoveredScripts = scripts
            catalogStore = nil
            if panel.isVisible { panel.updateResults() }
        }
        scriptWatcher = DirectoryWatcher(paths: [directory.path], onChange: refresh)
        refresh()
    }

    lazy var scriptCommands = ScriptCommands(host: extensionHost, current: { [unowned self] id in
        config.disabledCommands.contains(ScriptCommand.prefix + id) ? nil : availableScripts[id]
    }, dismiss: { [unowned self] in
        if panel.isVisible { panel.dismiss() }
    }, paste: { [unowned self] in
        guard !panel.isVisible else { return "Output copied. Close the launcher to paste it" }
        guard AXIsProcessTrusted() else { return "Output copied. Allow Accessibility access to paste" }
        pasteIntoFrontApp()
        return nil
    })
    lazy var extensionHost: ExtensionHost = {
        ExtensionHost(
            present: { [unowned self] mode, query in toggle(mode, named: mode.name, query: query) },
            show: { [unowned self] mode, query in panel.present(mode, query: query) },
            root: { [unowned self] query in
                if reloadConfig() { applyConfig() }
                panel.present(appsMode, query: query, selectQuery: query.isEmpty)
            },
            setQuery: { [unowned self] in panel.setQuery($0) },
            refresh: { [unowned self] name in if panel.mode.name == name { panel.updateResults() } },
            paste: { [unowned self] in pasteIntoFrontApp() },
            symbol: { [unowned self] id, fallback in config.commandSymbols[id] ?? fallback },
            iconPoints: { [unowned self] in LauncherPanel.iconPoints(config) },
            warming: { [unowned self] in warming },
            catalog: { [unowned self] in let c = catalog(at: Date()); return (c.keys, c.names) },
            uses: { [unowned self] in usage.count($0) },
            catalogRows: { [unowned self] keys, limit in catalogRows(keys, limit: limit) },
            appearance: { [unowned self] in config.appearance })
    }()
    lazy var windowAgents = WindowAgents(host: extensionHost)
    var activeExtensions: [LauncherExtension] = []

    var catalogStore: Catalog?
    /// The hits of the root search under way, and the ones an extension added to it through
    /// ExtensionHost.catalogRows; neither gets a second row.
    var rootFound: [Int] = []
    var rootExtra: Set<Int> = []
    var badgePaths: [String: String?] = [:]
}
