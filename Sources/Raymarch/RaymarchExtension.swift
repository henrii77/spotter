import AppKit
import RaymarchCore

/// Raymarch's own commands: raymarch:restart quits Raymarch and opens it again;
/// raymarch:self_update upgrades Raymarch and raymarch-transcribe with Homebrew in the background
/// (`SelfUpdate`), with a row at the top of the root search, then restarts Raymarch if one changed;
/// raymarch:settings and raymarch:keybinds list the settings, and the shortcuts (the launcher hotkey,
/// [keybinds] and [hotkeys.*]), to search, each one's documentation beside the list; raymarch:extensions
/// lists the extensions, each one's commands beside the list; Enter (or keybinds.toggle, space) turns one on or off. Enter flips a
/// true/false one; a setting with fixed choices lists them, a list of text shows its entries to add to
/// and remove, and any other takes a typed value, checked as you type. Changes are written into the
/// config file, which keeps its comments and layout, and only when Raymarch would still load it.
/// raymarch:usage lists every command with how many times it was run, by the launcher or a hotkey, the
/// most used first; Enter puts the command in the root search.
/// raymarch:pick_icon lists the app icon styles, a picture of the selected one beside the list; Enter
/// writes icon.style, then builds and installs Raymarch from its source (scripts/install.sh) and restarts
/// it, because the bundle gets the icon when the app is built. With no source, only the setting changes.
/// ai:self_modify takes a change in words and starts a Claude Code agent that makes it in
/// Raymarch's source, in a new Rex session; Rex starts a headless server if none is running. Its row
/// shows in the self_modify color, and `SelfModifyWatch` tells you when it finished.
/// ai:close_self_modify ends the Rex sessions of every agent ai:self_modify started.
/// Its launcher hotkey, pressed with text typed, starts the agent on that text at once.
@MainActor
final class RaymarchExtension: LauncherExtension {
    static let id = "raymarch"
    private let host: ExtensionHost
    private let reload: () -> Void
    /// The list an edit returns to, and what was typed in it.
    private var list = List.settings
    private var listQuery = ""
    private var selfModify = SelfModify()
    /// Why the last agent didn't start, shown in the prompt until something is typed.
    private var selfModifyError: String?
    /// Whether raymarch:settings and raymarch:keybinds are listed.
    private var showSettings = true, showKeybinds = true, showExtensions = true
    private let update = SelfUpdate()
    /// An extension's commands by id, with their scope, e.g. "raymarch:settings"; set by the app delegate.
    var extensionCommands: (String) -> [String] = { _ in [] }

    /// The self_modify_* settings.
    private struct SelfModify {
        var dir = "", rex = "", command = "claude", model = "", effort = "", permissionMode = "", context = ""
        var mute = false
    }

    /// Where this build's source was, three levels up from this file; for a build made in a git
    /// worktree, the main checkout.
    private static let builtFrom = SourceCheckout.main(of: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().path)

    private enum List: String {
        case settings, keybinds, extensions

        func contains(_ s: Setting) -> Bool {
            if self == .extensions { return s.table.count == 2 && s.table[0] == "extensions" && s.key == "enabled" }
            let shortcut = s.path == "hotkey" || s.table.first == "keybinds" || s.table.first == "hotkeys"
            return self == .keybinds ? shortcut : !shortcut
        }
    }

    init(host: ExtensionHost, reload: @escaping () -> Void) {
        self.host = host
        self.reload = reload
        update.onChange = { host.refresh("apps") }
    }

    func apply(_ s: ExtensionSettings) throws {
        selfModify = SelfModify(dir: try s.path("self_modify_dir"), rex: try s.path("self_modify_rex"),
                                command: try s.string("self_modify_command"), model: try s.string("self_modify_model"),
                                effort: try s.string("self_modify_effort"),
                                permissionMode: try s.string("self_modify_permission_mode"),
                                context: try s.string("self_modify_context"),
                                mute: try s.bool("self_modify_mute"))
        SelfModifyWatch.shared.notify = try s.bool("self_modify_notify")
        SelfModifyWatch.shared.opensAgent = try s.bool("self_modify_notify_opens_agent")
        showSettings = try s.bool("settings")
        showKeybinds = try s.bool("keybinds")
        showExtensions = try s.bool("extensions")
    }

    var commands: [Command] {
        var all = [Command(id: "self_modify", title: "self_modify", keepsOpen: true,
                           withText: { [unowned self] in startSelfModify($0) }, scope: "ai") { [unowned self] in
            selfModifyError = nil
            host.present(selfModifyMode, "")
         },
         Command(id: "close_self_modify", title: "close_self_modify", scope: "ai") { [unowned self] in closeSelfModify() },
         Command(id: "restart", title: "restart") { Self.restartApp() },
         Command(id: "self_update", title: "self_update", keepsOpen: true) { [unowned self] in
            update.start()
            host.root("")
         },
         Command(id: "pick_icon", title: "pick_icon", keepsOpen: true) { [unowned self] in host.present(iconMode, "") },
         Command(id: "usage", title: "usage", keepsOpen: true) { [unowned self] in host.present(usageMode, "") },
         Command(id: "settings", title: "settings", keepsOpen: true) { [unowned self] in host.present(listMode(.settings), "") },
         Command(id: "keybinds", title: "keybinds", keepsOpen: true) { [unowned self] in host.present(listMode(.keybinds), "") },
         Command(id: "extensions", title: "extensions", keepsOpen: true) { [unowned self] in host.present(listMode(.extensions), "") }]
        all.removeAll { ($0.id == "settings" && !showSettings) || ($0.id == "keybinds" && !showKeybinds)
            || ($0.id == "extensions" && !showExtensions) }
        return all
    }

    /// Every command and how many times it was run, the most used first.
    var usageMode: PanelMode {
        PanelMode(name: "raymarch-usage", placeholder: "command usage") { [unowned self] q in
            let all = host.catalog()
            var rows: [(id: String, name: String, uses: Int)] = []
            for (key, name) in zip(all.keys, all.names) where key.hasPrefix("command:") {
                rows.append((String(key.dropFirst("command:".count)), name, host.uses(key)))
            }
            rows.sort { a, b in a.uses != b.uses ? a.uses > b.uses : a.name < b.name }
            if !q.trimmingCharacters(in: .whitespaces).isEmpty { rows = Fuzzy.rank(q, rows, limit: .max, name: { $0.name }) }
            let shown = rows
            return PanelResults(count: shown.count) { [unowned self] i in
                let r = shown[i]
                let label = r.uses == 0 ? "Not used" : r.uses == 1 ? "1 use" : "\(r.uses) uses"
                return PanelItem(title: r.name, iconPath: nil, symbol: host.symbol(r.id, "command"),
                                 kind: ItemKind(label: label, standalone: true), keepsOpen: true) { [unowned self] in host.root(r.name) }
            }
        } onClose: { [unowned self] in
            host.root("")
        }
    }

    /// Quits, then opens Raymarch again once this process has exited.
    private static func restartApp() {
        let bundle = Bundle.main.bundlePath
        let target = bundle.hasSuffix(".app") ? bundle : Bundle.main.executablePath ?? bundle
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "while kill -0 \"$1\" 2>/dev/null; do sleep 0.1; done; open \"$2\"", "sh",
                       String(ProcessInfo.processInfo.processIdentifier), target]
        do { try p.run() } catch { NSLog("raymarch: restart: \(error)"); return }
        NSApp.terminate(nil)
    }

    /// The update's step, or how it ended, at the top of the root search; Enter opens its log.
    func lead(for query: String) -> [PanelItem] {
        guard query.isEmpty, let state = update.state else { return [] }
        let kind = ItemKind(label: "Update", standalone: true)
        let log = { _ = NSWorkspace.shared.open(SelfUpdate.log) }
        switch state {
        case .running(let s):
            return [PanelItem(title: "Updating Spotter: \(s)", iconPath: nil, kind: kind, working: true, action: log)]
        case .done(let s):
            return [PanelItem(title: s, iconPath: nil, symbol: "checkmark.circle", kind: kind, action: log)]
        case .failed(let s):
            return [PanelItem(title: "Update failed: \(s)", iconPath: nil, symbol: "xmark.octagon", kind: kind, action: log)]
        }
    }

    func panelDidClose() { update.clearFinished() }

    // MARK: Self modify

    private var selfModifyMode: PanelMode {
        PanelMode(name: "self-modify", placeholder: "what should change in raymarch?", search: { [unowned self] q in
            let text = q.trimmingCharacters(in: .whitespacesAndNewlines)
            var rows: [PanelItem] = []
            if let e = selfModifyError {
                if text.isEmpty { rows.append(message(e)) } else { selfModifyError = nil }
            }
            if text.isEmpty {
                rows.append(message("Type a change; Enter starts \(selfModify.model) in Rex to make it"))
            } else {
                rows.append(PanelItem(title: "Change Spotter: \(text)", iconPath: nil, symbol: "wand.and.stars",
                                      kind: ItemKind(label: "Rex agent", standalone: true), keepsOpen: true) { [unowned self] in
                    startSelfModify(text)
                })
            }
            return PanelResults(rows)
        }, onClose: { [unowned self] in host.root("") })
    }

    /// Starts the agent in a new Rex session in Raymarch's source, then goes back to the root search,
    /// where the agent shows at once, and while it works, if the rex extension is on.
    private func startSelfModify(_ task: String) {
        let s = selfModify
        let dir = s.dir.isEmpty ? Self.builtFrom : s.dir
        guard FileManager.default.fileExists(atPath: dir + "/Package.swift") else {
            return failSelfModify("Spotter's source isn't at \(dir); set extensions.raymarch.self_modify_dir")
        }
        guard let rex = RexExtension.findCLI(s.rex) else {
            return failSelfModify("Rex's command-line tool wasn't found; set extensions.raymarch.self_modify_rex")
        }
        let context = s.context + "\nSpotter's source: \(dir). The user's config file: \(ConfigLocation.url.path)."
        let waking = SelfModifyWatch.shared.starting(task, app: Self.program(s), dir: dir, home: false)
        host.root("")
        Task { [weak self] in
            let r = await Subprocess.run(rex, ["new", "self-modify", "--cwd", dir, "--interactive", "--json", "--"]
                                         + Self.agent(s, context: context, task: task), errors: true)
            let made = r.ok ? RexAgents.terminal(new: r.data, label: "self-modify") : nil
            // The watch follows the agent's pane, which keeps its ID if its tab moves to another session.
            if let made { SelfModifyWatch.shared.add(pane: made.blockID, task: task) }
            SelfModifyWatch.shared.started(waking, terminal: made)
            if s.mute, let made { await RexExtension.mute(rex, window: made.windowID) }
            guard let self, !r.ok else { return }
            failSelfModify("Rex didn't start the agent: " + String(decoding: r.data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    /// The agent's program by name, as its row shows it until Rex reports it.
    private static func program(_ s: SelfModify) -> String { (s.command as NSString).lastPathComponent }

    /// The agent's command line: the self_modify_* settings, the context, then the task.
    private static func agent(_ s: SelfModify, context: String, task: String) -> [String] {
        var agent = [s.command]
        if !s.model.isEmpty { agent += ["--model", s.model] }
        if !s.effort.isEmpty { agent += ["--effort", s.effort] }
        if !s.permissionMode.isEmpty { agent += ["--permission-mode", s.permissionMode] }
        if !context.isEmpty { agent += ["--append-system-prompt", context] }
        return agent + [task]
    }

    /// Closes the Rex pane of every agent self_modify started (or the session, for ones saved by
    /// session), one at a time, since Rex closes none of a list when one is gone already.
    private func closeSelfModify() {
        let panes = SelfModifyWatch.shared.closeAll()
        guard !panes.isEmpty, let rex = RexExtension.findCLI(selfModify.rex) else { return }
        Task {
            for id in panes {
                // A full block ID names its session too.
                let args = id.hasPrefix("session:") ? ["session", "kill", id] : ["block", "close", "-s", id, id]
                let r = await Subprocess.run(rex, args, errors: true)
                if !r.ok { NSLog("raymarch: close_self_modify \(id): " + String(decoding: r.data, as: UTF8.self)) }
            }
        }
    }

    private func failSelfModify(_ why: String) {
        NSLog("raymarch: self_modify: \(why)")
        selfModifyError = why
        host.present(selfModifyMode, "")
    }

    // MARK: Pick icon

    /// Row pictures, by style and size.
    private var iconThumbs: [String: NSImage] = [:]
    private var iconsCleared = false
    private static let iconDir = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Caches/dev.raymarch.Raymarch/icons")

    /// Every icon style, the selected one large beside the list.
    var iconMode: PanelMode {
        PanelMode(name: "pick-icon", placeholder: "search icons", search: { [unowned self] q in
            let icon = (try? Config.load(from: ConfigLocation.url).icon) ?? Config.standard.icon
            let query = q.trimmingCharacters(in: .whitespaces).lowercased().replacingOccurrences(of: " ", with: "_")
            let styles = Config.Icon.Style.allCases.filter { query.isEmpty || $0.rawValue.contains(query) }
            if styles.isEmpty { return PanelResults([message("No icon matches \u{201C}\(q)\u{201D}")]) }
            let points = (host.iconPoints)()
            var note: [PanelItem] = []
            if let style = iconInstalling {
                note = [PanelItem(title: "Building Spotter with \(style)", iconPath: nil, kind: ItemKind(label: "Install", standalone: true),
                                  keepsOpen: true, working: true) {}]
            } else if let e = iconError {
                note = [PanelItem(title: e, iconPath: nil, symbol: "xmark.octagon", kind: ItemKind(label: "Open Log", standalone: true)) {
                    _ = NSWorkspace.shared.open(Self.installLog)
                }]
            }
            let rows = PanelResults(count: styles.count) { [unowned self] i in
                var shown = icon
                shown.style = styles[i]
                let current = styles[i] == icon.style
                return PanelItem(title: styles[i].rawValue, iconPath: nil, image: iconThumb(shown, points: points),
                                 kind: current ? ItemKind(label: "Current", standalone: true) : nil, keepsOpen: true,
                                 detail: { [unowned self] in iconDetail(shown, current: current) }) { [unowned self] in
                    pickIcon(styles[i], current: current)
                }
            }
            return PanelResults(count: styles.count + note.count) { i in i < note.count ? note[i] : rows[i - note.count] }
        }, onClose: { [unowned self] in host.root("") }, showsDetail: true)
    }

    /// The style a build is under way for, and why the last build failed.
    private var iconInstalling: String?
    private var iconError: String?
    private static let installLog = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Caches/dev.raymarch.Raymarch/install.log")

    /// Raymarch's source, if it is there, and the folder of the running bundle; nil for a run with no bundle.
    private var installTarget: (script: String, dir: String)? {
        let source = selfModify.dir.isEmpty ? Self.builtFrom : selfModify.dir
        let script = source + "/scripts/install.sh", bundle = Bundle.main.bundlePath
        guard bundle.hasSuffix(".app"), FileManager.default.isExecutableFile(atPath: script) else { return nil }
        return (script, (bundle as NSString).deletingLastPathComponent)
    }

    /// Writes icon.style, then installs a build with that icon in place of the running bundle.
    private func pickIcon(_ style: Config.Icon.Style, current: Bool) {
        guard iconInstalling == nil else { return }
        iconError = nil
        if !current {
            guard let s = settings().first(where: { $0.path == "icon.style" }) else { return }
            if let error = write(s, literal: SettingsCatalog.literal(.string(style.rawValue))) {
                iconError = error
                return host.refresh("pick-icon")
            }
        }
        guard let target = installTarget else { return }
        // The output goes to a file: install.sh stops this app, and must not stop with it.
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "exec \"$1\" > \"$2\" 2>&1 < /dev/null", "sh", target.script, Self.installLog.path]
        var env = ProcessInfo.processInfo.environment
        env["INSTALL_DIR"] = target.dir
        p.environment = env
        p.terminationHandler = { p in
            let failed = p.terminationStatus != 0
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.iconInstalling = nil
                    // A good install restarts Raymarch, so only a failure gets here with something to tell.
                    if failed { self.iconError = "The build failed; the installed Spotter did not change" }
                    self.host.refresh("pick-icon")
                }
            }
        }
        do {
            try FileManager.default.createDirectory(at: Self.installLog.deletingLastPathComponent(), withIntermediateDirectories: true)
            try p.run()
            iconInstalling = style.rawValue
        } catch { iconError = "Could not start the build: \(error)" }
        host.refresh("pick-icon")
    }

    private func iconThumb(_ icon: Config.Icon, points: CGFloat) -> NSImage {
        let key = "\(icon.style.rawValue)@\(Int(points))"
        if let hit = iconThumbs[key] { return hit }
        let made = NSImage(cgImage: AppIcon.image(icon, pixels: Int(points * 2)), size: NSSize(width: points, height: points))
        iconThumbs[key] = made
        return made
    }

    /// The icon as a picture file, drawn on first use; files of an earlier run are removed.
    private func iconDetail(_ icon: Config.Icon, current: Bool) -> PanelDetail {
        let fm = FileManager.default
        if !iconsCleared {
            iconsCleared = true
            try? fm.removeItem(at: Self.iconDir)
        }
        let key = icon.style.rawValue
        let url = Self.iconDir.appendingPathComponent(key + ".png")
        if !fm.fileExists(atPath: url.path) {
            do {
                try fm.createDirectory(at: Self.iconDir, withIntermediateDirectories: true)
                try AppIcon.writePNG(AppIcon.image(icon, pixels: 1024), to: url)
            } catch { NSLog("raymarch: pick_icon: \(error)") }
        }
        return PanelDetail(id: "icon \(key) \(current)", preview: .image(url), information: [
            ("Style", icon.style.rawValue, nil),
            ("Current", current ? "yes" : "no", nil),
            ("Enter", installTarget != nil ? "builds and restarts Spotter" : "sets icon.style", nil),
        ])
    }

    private func settings() -> [Setting] {
        let text = (try? String(contentsOf: ConfigLocation.url, encoding: .utf8)) ?? ""
        do { return try SettingsCatalog.list(user: text) } catch {
            NSLog("raymarch: settings: \(error)")
            return (try? SettingsCatalog.list(user: "")) ?? []
        }
    }

    private func listMode(_ which: List) -> PanelMode {
        PanelMode(name: which.rawValue, placeholder: "search \(which.rawValue)", search: { [unowned self] q in
            list = which
            listQuery = q
            let all = settings().filter(which.contains)
            let name: (Setting) -> String = { which == .extensions ? $0.table[1] : $0.path }
            let shown = q.trimmingCharacters(in: .whitespaces).isEmpty ? all : Fuzzy.rank(q, all, limit: .max, name: name)
            return PanelResults(count: shown.count) { [unowned self] i in
                which == .extensions ? row(shown[i], title: name(shown[i]), detail: extensionDetail) : row(shown[i])
            }
        }, onClose: { [unowned self] in
            host.root("")
        }, showsDetail: true, toggles: which == .extensions)
    }

    /// A setting in the list: Enter flips a true/false one and opens the editor for any other.
    private func row(_ s: Setting, title: String? = nil, detail: ((Setting) -> PanelDetail)? = nil) -> PanelItem {
        PanelItem(title: title ?? s.path, iconPath: nil, symbol: symbol(s), image: swatch(s),
                  kind: ItemKind(label: SettingsCatalog.display(s.value), standalone: true), keepsOpen: true,
                  detail: { [unowned self] in (detail ?? self.detail)(s) }) { [unowned self] in
            if let on = s.value.bool {
                if let error = write(s, literal: on ? "false" : "true") { NSLog("raymarch: \(error)") }
            } else {
                edit(s)
            }
        }
    }

    private func symbol(_ s: Setting) -> String {
        if let on = s.value.bool { return on ? "checkmark.square" : "square" }
        if s.choices != nil { return "list.bullet.circle" }
        if s.value.array != nil { return "list.bullet" }
        if s.value.int != nil || s.value.double != nil { return "number" }
        return "textformat"
    }

    /// A color setting's color, drawn as a rounded square; nil for others or an empty color.
    private func swatch(_ s: Setting, _ text: String? = nil) -> NSImage? {
        guard s.isColor, let hex = text ?? s.value.string, let c = try? RGBA(hex: hex) else { return nil }
        return NSImage(size: NSSize(width: 16, height: 16), flipped: false) { rect in
            let path = NSBezierPath(roundedRect: rect.insetBy(dx: 1, dy: 1), xRadius: 4, yRadius: 4)
            NSColor(srgbRed: c.r, green: c.g, blue: c.b, alpha: c.a).setFill()
            path.fill()
            NSColor.gray.withAlphaComponent(0.6).setStroke()
            path.stroke()
            return true
        }
    }

    /// An extension in raymarch:extensions: the commands it adds, one a line.
    private func extensionDetail(_ s: Setting) -> PanelDetail {
        let id = s.table[1], commands = extensionCommands(id)
        return PanelDetail(id: "extension \(id)", preview: .text(commands.isEmpty ? "No commands." : commands.joined(separator: "\n")))
    }

    /// What the setting is for, beside the list: its documentation, then its value, default and type.
    private func detail(_ s: Setting) -> PanelDetail {
        var info: [(label: String, value: String, iconPath: String?)] = [
            ("Value", SettingsCatalog.display(s.value), nil),
            ("Default", s.defaultValue.map(SettingsCatalog.display) ?? "none", nil),
            ("Type", s.typeName, nil),
        ]
        if let c = s.choices { info.append(("Choices", c.joined(separator: ", "), nil)) }
        info.append(("Changed", s.isSet && s.value != s.defaultValue ? "yes" : "no", nil))
        let doc = s.doc.isEmpty ? "No description." : s.doc
        return PanelDetail(id: "\(s.path)=\(SettingsCatalog.literal(s.value))", preview: .text(doc), information: info)
    }

    /// Opens the editor that fits the value: a list of choices, a list's entries, or a typed value.
    private func edit(_ s: Setting, error: String? = nil) {
        if s.choices != nil { host.present(choiceMode(s, error: error), "") }
        else if s.items != nil { host.present(itemsMode(s, error: error), "") }
        else { host.present(valueMode(s, error: error), SettingsCatalog.editText(s.value)) }
    }

    /// Pick one of the allowed values; the current one is ticked.
    private func choiceMode(_ s: Setting, error: String?) -> PanelMode {
        editor(s, placeholder: "choose \(s.path)", error: error) { [unowned self] q in
            let options = s.choices ?? []
            let query = q.trimmingCharacters(in: .whitespaces).lowercased()
            let shown = query.isEmpty ? options : options.filter { $0.lowercased().contains(query) }
            if shown.isEmpty { return [message("No choice matches \u{201C}\(q)\u{201D}: pick \(options.joined(separator: ", "))")] }
            return shown.map { c in
                let current = s.value.string == c
                return PanelItem(title: c, iconPath: nil, symbol: current ? "checkmark.circle.fill" : "circle",
                                 kind: current ? ItemKind(label: "Current", standalone: true) : nil, keepsOpen: true,
                                 detail: { [unowned self] in detail(s) }) { [unowned self] in
                    current ? back() : commit(s, literal: SettingsCatalog.literal(.string(c)))
                }
            }
        }
    }

    /// A list of text, an entry a row: type to add one, Enter on an entry removes it. Typing a whole
    /// TOML list, starting with "[", replaces it instead.
    private func itemsMode(_ s: Setting, error: String?) -> PanelMode {
        editor(s, placeholder: "type to add to \(s.path); Enter on an entry removes it", error: error) { [unowned self] q in
            let items = s.items ?? []
            let typed = q.trimmingCharacters(in: .whitespaces)
            var rows: [PanelItem] = []
            if typed.hasPrefix("[") {
                if let v = SettingsCatalog.parse(typed, like: s.value) {
                    rows.append(setRow(s, v, title: "Replace with \(SettingsCatalog.display(v))"))
                } else {
                    rows.append(message("Not a list yet: \(typed)"))
                }
                return rows
            }
            if !typed.isEmpty && !items.contains(typed) {
                rows.append(setRow(s, .array((items + [typed]).map(TOMLValue.string)), title: "Add \u{201C}\(typed)\u{201D}",
                                   symbol: "plus.circle", label: "Add"))
            }
            let shown = typed.isEmpty ? items : items.filter { $0.localizedCaseInsensitiveContains(typed) }
            for item in shown {
                var rest = items
                rest.remove(at: rest.firstIndex(of: item)!)
                rows.append(setRow(s, .array(rest.map(TOMLValue.string)), title: item, symbol: "minus.circle", label: "Remove",
                                   stay: true))
            }
            if items.isEmpty && typed.isEmpty { rows.append(message("Empty: type an entry to add it")) }
            return rows
        }
    }

    /// Type a value; the first row says what Enter will do, or why it can't yet.
    private func valueMode(_ s: Setting, error: String?) -> PanelMode {
        editor(s, placeholder: "\(s.typeName) for \(s.path)", error: error) { [unowned self] q in
            guard let value = SettingsCatalog.parse(q, like: s.value) else {
                return [message(q.trimmingCharacters(in: .whitespaces).isEmpty ? "Type a \(s.typeName)" : "Not a \(s.typeName): \(q)")]
            }
            if value == s.value {
                return [PanelItem(title: "Keep \(SettingsCatalog.display(value))", iconPath: nil, symbol: "checkmark",
                                  image: swatch(s, value.string), kind: ItemKind(label: "Current", standalone: true),
                                  keepsOpen: true, detail: { [unowned self] in detail(s) }) { [unowned self] in back() }]
            }
            return [setRow(s, value, title: "Set to \(SettingsCatalog.display(value))")]
        }
    }

    /// An editing view: `rows` for what is typed, then a row resetting a changed setting to its default.
    /// A failed write's message comes first until something is typed.
    private func editor(_ s: Setting, placeholder: String, error: String?, rows: @escaping (String) -> [PanelItem]) -> PanelMode {
        var error = error
        return PanelMode(name: "settings-edit", placeholder: placeholder, search: { [unowned self] q in
            var out = rows(q)
            if let e = error { out.insert(message(e), at: 0) }
            if !q.isEmpty { error = nil }
            if s.isSet, s.value != s.defaultValue || s.defaultValue == nil {
                let title = s.defaultValue.map { "Reset to default: \(SettingsCatalog.display($0))" } ?? "Remove from your config"
                out.append(PanelItem(title: title, iconPath: nil, symbol: "arrow.uturn.backward", keepsOpen: true,
                                     detail: { [unowned self] in detail(s) }) { [unowned self] in commit(s, literal: nil) })
            }
            return PanelResults(out)
        }, onClose: { [unowned self] in back() }, showsDetail: true)
    }

    /// A row that sets the value, checked first: a value Raymarch wouldn't load shows why instead.
    /// `stay` keeps the editor open after, for changing several entries of a list.
    private func setRow(_ s: Setting, _ value: TOMLValue, title: String, symbol: String = "checkmark",
                        label: String = "Set", stay: Bool = false) -> PanelItem {
        let literal = SettingsCatalog.literal(value)
        let current = (try? String(contentsOf: ConfigLocation.url, encoding: .utf8)) ?? ""
        do { _ = try SettingsCatalog.apply(current, s, literal: literal) } catch {
            return message("\(title): \(error)")
        }
        return PanelItem(title: title, iconPath: nil, symbol: symbol, image: swatch(s, value.string),
                         kind: ItemKind(label: label, standalone: true), keepsOpen: true,
                         detail: { [unowned self] in detail(s) }) { [unowned self] in
            commit(s, literal: literal, stay: stay || s.items != nil)
        }
    }

    /// A row that only tells something; Enter does nothing.
    private func message(_ text: String) -> PanelItem {
        PanelItem(title: text, iconPath: nil, symbol: "exclamationmark.circle", keepsOpen: true) {}
    }

    /// Writes the change, then goes back to the list, or with `stay` reopens the editor on the new value.
    private func commit(_ s: Setting, literal: String?, stay: Bool = false) {
        if let error = write(s, literal: literal) { return edit(s, error: error) }
        guard stay, literal != nil, let fresh = settings().first(where: { $0.path == s.path }) else { return back() }
        edit(fresh)
    }

    private func back() { host.present(listMode(list), listQuery) }

    /// Writes the setting (nil removes it from the user's config), if the result still loads. Returns why not.
    private func write(_ s: Setting, literal: String?) -> String? {
        do {
            let url = try ConfigLocation.ensureExists()
            let text = try SettingsCatalog.apply(try String(contentsOf: url, encoding: .utf8), s, literal: literal)
            try text.write(to: url, atomically: true, encoding: .utf8)
        } catch {
            return "Couldn't set \(s.path): \(error)"
        }
        reload()
        return nil
    }
}
