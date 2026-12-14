import AppKit
import RaymarchCore

/// Open AI windows and foreground terminal jobs. Discovery never launches an app or requests access.
@MainActor
final class WindowAgents {
    struct Match {
        let id: String
        let row: PanelItem
    }

    private let host: ExtensionHost
    private var polling: Task<Void, Never>?
    private var codexPolling: Task<Void, Never>?
    private var codexResults: [Match] = []
    private var codexIndex = SearchIndex(names: [])
    private var recentChats: [Match] = []
    private var recentIndex = SearchIndex(names: [])
    private let relativeTime: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        return formatter
    }()
    private var results: [Match] = []
    private var index = SearchIndex(names: [])

    init(host: ExtensionHost) { self.host = host }

    func stop() {
        polling?.cancel()
        polling = nil
        codexPolling?.cancel()
        codexPolling = nil
        // Codex can mark a chat read outside Spotter while the launcher is closed.
        codexResults = []
        codexIndex = SearchIndex(names: [])
        recentChats = []
        recentIndex = SearchIndex(names: [])
    }

    func recentCodexChats(_ query: String) -> [Match] {
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return recentChats }
        return recentIndex.rank(query).sorted().map { recentChats[$0] }
    }

    func matches(_ query: String) -> [Match] {
        if polling == nil && !host.warming() {
            codexPolling = Task { [weak self] in
                while !Task.isCancelled {
                    await self?.refreshCodex()
                    try? await Task.sleep(for: .seconds(2))
                }
            }
            polling = Task { [weak self] in
                while !Task.isCancelled {
                    await self?.refresh()
                    try? await Task.sleep(for: .seconds(2))
                }
            }
        }
        if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return codexResults + results }
        return codexIndex.rank(query).map { codexResults[$0] } + index.rank(query).map { results[$0] }
    }

    private func refresh() async {
        let running = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }
        let targets = running.compactMap { app -> AgentWindow.App? in
            guard let bundle = app.bundleIdentifier, let name = app.localizedName else { return nil }
            return .init(pid: app.processIdentifier, bundle: bundle, name: name)
        }
        let found = await AgentWindow.scan(targets)
        guard !Task.isCancelled else { return }
        var names: [String] = []
        results = found.compactMap { target in
            guard let app = running.first(where: { $0.processIdentifier == target.app.pid }), !app.isTerminated else { return nil }
            let focus = { target.focus(app) }
            var row = PanelItem(title: target.title, iconPath: app.bundleURL?.path,
                                sourceLabel: target.title == target.app.name ? "" : target.app.name,
                                kind: ItemKind(label: target.job?.tty ?? "Window"),
                                restoresFocus: false, launchTitle: "Show Window", action: focus)
            row.isAgent = true
            row.openInApp = ("Show in " + target.app.name, focus)
            names.append([target.title, target.app.name, target.keywords].joined(separator: " "))
            return Match(id: target.id, row: row)
        }
        index = SearchIndex(names: names)
        refreshViews()
    }

    private func refreshCodex() async {
        let codex = NSRunningApplication.runningApplications(withBundleIdentifier: "com.openai.codex").first
        let agents = codex == nil ? [] : await CodexAgent.scan()
        guard !Task.isCancelled else { return }
        var names: [String] = []
        var recentNames: [String] = []
        let now = Date()
        codexResults = []
        recentChats = []
        if let codex, !codex.isTerminated {
            for agent in agents {
                guard let link = URL(string: "codex://threads/" + agent.id) else { continue }
                let focus: () -> Void = {
                    guard !codex.isTerminated, let url = codex.bundleURL else { NSSound.beep(); return }
                    NSWorkspace.shared.open([link], withApplicationAt: url, configuration: .init()) { _, error in
                        if error != nil { DispatchQueue.main.async { NSSound.beep() } }
                    }
                }
                let name = "Codex " + agent.title + " " + agent.project
                let id = "codex-" + agent.id
                let status: String, label: String
                switch agent.status {
                case .recent(let date):
                    let age = relativeTime.localizedString(for: date, relativeTo: now)
                    let project = AgentTitle.shortFolder(agent.project, limit: AgentRows.folderLimit)
                    let detail = project.isEmpty ? age : project + " · " + age
                    let row = PanelItem(title: agent.title, iconPath: nil, image: HarnessLogo.image(for: "codex"),
                                        kind: ItemKind(label: detail, standalone: true), restoresFocus: false,
                                        launchTitle: "Show in Codex", action: focus)
                    recentNames.append(name)
                    recentChats.append(Match(id: id, row: row))
                    continue
                case .running: (status, label) = ("running", "Running")
                case .waiting: (status, label) = ("blocked", "Waiting")
                case .unread: (status, label) = ("unread", "Unread")
                }
                var row = AgentRows.item(title: agent.title, harness: "codex", status: status, dir: label,
                                         finished: agent.status == .unread ? agent.title : nil, action: focus)
                row.keepsOpen = false
                row.restoresFocus = false
                row.launchTitle = "Show in Codex"
                row.sourceLabel = agent.project.isEmpty ? "Codex" : "Codex · " + agent.project
                names.append(name)
                codexResults.append(Match(id: id, row: row))
            }
        }
        codexIndex = SearchIndex(names: names)
        recentIndex = SearchIndex(names: recentNames)
        refreshViews()
    }

    private func refreshViews() {
        host.refresh(SearchScope.agents.modeName)
        host.refresh(AgentRows.rootMode)
    }
}

private struct AgentWindow: @unchecked Sendable {
    struct App: Sendable {
        let pid: pid_t
        let bundle: String
        let name: String
    }
    struct Job {
        let pid: pid_t
        let tty: String
    }
    let app: App
    let title: String
    let keywords: String
    var window: AXUIElement?
    var tab: AXUIElement?
    var job: Job?
    var id: String { "window-\(app.pid)-\(job.map { Int($0.pid) } ?? (tab ?? window).map { Int(bitPattern: CFHash($0)) } ?? 0)" }

    static let desktop = [
        "com.anthropic.claudefordesktop": "Claude", "ai.perplexity.mac": "Perplexity"
    ]
    static let browsers: Set<String> = ["com.brave.Browser", "com.google.Chrome", "com.apple.Safari", "com.microsoft.edgemac"]
    static let terminals: Set<String> = ["com.mitchellh.ghostty", "com.apple.Terminal", "com.googlecode.iterm2"]

    static func scan(_ apps: [App]) async -> [Self] {
        let hosts = apps.filter { terminals.contains($0.bundle) }
        async let jobs = terminalJobs(hosts)
        var found: [Self] = []
        for app in apps {
            let keywords = desktop[app.bundle]
            guard keywords != nil || browsers.contains(app.bundle) else { continue }
            let element = AXUIElementCreateApplication(app.pid)
            AXUIElementSetMessagingTimeout(element, 0.15)
            let windows = attribute(element, kAXWindowsAttribute) as? [AXUIElement] ?? []
            if windows.isEmpty, let keywords, !AXIsProcessTrusted() {
                found.append(Self(app: app, title: app.name, keywords: keywords))
            }
            for window in windows {
                let title = attribute(window, kAXTitleAttribute) as? String ?? ""
                if let keywords {
                    guard attribute(window, kAXSubroleAttribute) as? String == kAXStandardWindowSubrole else { continue }
                    found.append(Self(app: app, title: title.isEmpty ? app.name : title, keywords: keywords, window: window))
                } else {
                    found += browserTabs(app, window, title)
                }
            }
        }
        return found + (await jobs)
    }

    static func attribute(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success else { return nil }
        return value
    }

    // Inspect browser chrome only. A conversation page's buttons and content are never search candidates.
    static func browserTabs(_ app: App, _ window: AXUIElement, _ title: String) -> [Self] {
        let services = ["Claude", "Google Gemini", "Perplexity"]
        func service(_ text: String) -> String? {
            services.first { text == $0 || text.hasPrefix($0 + " - ") || text.hasSuffix(" - " + $0) || text.hasSuffix(" — " + $0) }
        }
        var tabs: [Self] = []
        var remaining = 120
        func visit(_ element: AXUIElement, depth: Int) {
            guard depth < 9, remaining > 0 else { return }
            remaining -= 1
            let role = attribute(element, kAXRoleAttribute) as? String
            if role == "AXRadioButton" || role == "AXTab" {
                let label = attribute(element, kAXTitleAttribute) as? String ?? ""
                if let name = service(label) {
                    tabs.append(Self(app: app, title: label, keywords: name, window: window, tab: element))
                }
                return
            }
            guard ["AXWindow", "AXGroup", "AXTabGroup", "AXToolbar", "AXSplitGroup", "AXScrollArea"].contains(role) else { return }
            for child in attribute(element, kAXChildrenAttribute) as? [AXUIElement] ?? [] { visit(child, depth: depth + 1) }
        }
        visit(window, depth: 0)
        if tabs.isEmpty, let name = service(title.components(separatedBy: " - " + app.name).first ?? title) {
            tabs.append(Self(app: app, title: title, keywords: name, window: window))
        }
        return tabs
    }

    static func terminalJobs(_ hosts: [App]) async -> [Self] {
        guard !hosts.isEmpty else { return [] }
        let ps = await Subprocess.run("/bin/ps", ["-axo", "pid=,ppid=,tty=,stat=,ucomm="])
        let names: Set<String> = ["codex", "claude", "gemini", "opencode", "aider", "amp", "cursor-agent", "goose", "crush"]
        var parents: [pid_t: pid_t] = [:]
        var candidates: [(Job, String)] = []
        for line in String(decoding: ps.data, as: UTF8.self).split(separator: "\n") {
            let fields = line.split(whereSeparator: \.isWhitespace)
            guard fields.count >= 5, let pid = pid_t(fields[0]), let parent = pid_t(fields[1]) else { continue }
            parents[pid] = parent
            let name = fields[4].lowercased()
            if fields[2].hasPrefix("tty"), fields[3].contains("+"), names.contains(name) {
                candidates.append((Job(pid: pid, tty: String(fields[2])), name))
            }
        }
        var seen = Set<String>()
        return candidates.compactMap { job, name in
            var ancestor = job.pid
            while let parent = parents[ancestor], parent > 1, parent != ancestor {
                if let app = hosts.first(where: { $0.pid == parent }) {
                    guard seen.insert(job.tty).inserted else { return nil }
                    return Self(app: app, title: name.capitalized, keywords: job.tty, job: job)
                }
                ancestor = parent
            }
            return nil
        }
    }

    @MainActor func focus(_ running: NSRunningApplication) {
        guard !running.isTerminated else { NSSound.beep(); return }
        if let job {
            guard PermissionSession.shared.automation(app.bundle) else { return }
            Task {
                guard await Self.terminalJobs([app]).contains(where: { $0.job?.pid == job.pid && $0.job?.tty == job.tty }) else {
                    NSSound.beep()
                    return
                }
                let result = await Subprocess.run("/usr/bin/osascript", ["-e", terminalScript, "/dev/" + job.tty])
                if result.ok { running.activate(options: []) } else { NSSound.beep() }
            }
            return
        }
        if let window {
            guard Self.attribute(window, kAXRoleAttribute) != nil else { NSSound.beep(); return }
            AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
            AXUIElementPerformAction(window, kAXRaiseAction as CFString)
            AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
            if let tab, AXUIElementPerformAction(tab, kAXPressAction as CFString) != .success { NSSound.beep(); return }
        }
        running.activate(options: [])
    }

    var terminalScript: String {
        let find: String
        switch app.bundle {
        case "com.mitchellh.ghostty":
            find = """
            repeat with t in terminals
                if tty of t is targetTTY then
                    focus t
                    return
                end if
            end repeat
            """
        case "com.apple.Terminal":
            find = """
            repeat with w in windows
                repeat with t in tabs of w
                    if tty of t is targetTTY then
                        set selected tab of w to t
                        set index of w to 1
                        return
                    end if
                end repeat
            end repeat
            """
        default:
            find = """
            repeat with w in windows
                repeat with t in tabs of w
                    repeat with s in sessions of t
                        if tty of s is targetTTY then
                            select w
                            select t
                            select s
                            return
                        end if
                    end repeat
                end repeat
            end repeat
            """
        }
        return """
        on run argv
            set targetTTY to item 1 of argv
            tell application id "\(app.bundle)"
                if not running then error "Terminal closed"
                \(find)
            end tell
            error "Agent closed"
        end run
        """
    }
}
