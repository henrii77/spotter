import AppKit
import RaymarchCore

/// The coding agents running in Rex's terminals, listed and messaged as `AgentList` describes. Agents
/// are found by what they report to Rex (working, blocked, idle) or, for ones that report nothing, by
/// the program's name.
@MainActor
final class RexExtension: AgentSearchProvider {
    static let id = "rex"
    private let host: ExtensionHost
    private var known: Set<String> = []
    private var cliSetting = ""
    private var colors = true
    private var reviewed = UserDefaults.standard.dictionary(forKey: "rexReviewedCompletions") as? [String: String] ?? [:]
    private let home = NSHomeDirectory()

    private lazy var list = AgentList<RexAgents.Agent>(host: host, source: .init(
        name: "Rex", id: Self.id,
        missing: "Rex's command-line tool wasn't found; set extensions.rex.cli", stopped: "Rex isn't running",
        // What the agent is doing, from the title it gave its terminal, and where.
        label: { [unowned self] a in
            var l = AgentLabel(title: a.title ?? a.app, dir: a.cwd.map { AgentRows.folder($0) } ?? a.terminal.sessionLabel, app: a.app, status: a.state, place: a.terminal.sessionLabel)
            l.includeInRoot = !RexQuickTerminal.chatBlocks.values.contains(a.terminal.blockID)
            let app = a.app.lowercased()
            if let report = a.completionID, reviewed[a.terminal.blockID] != report,
               known.contains(where: { app == $0 || app.hasPrefix($0 + "-") }) {
                l.finished = a.title ?? a.message ?? a.app
            }
            // One just asked for has its task as its title, and its color from the first moment.
            if let p = SelfModifyWatch.shared.pending(pane: a.terminal.blockID) {
                l.selfModify = !p.home
            } else if let run = SelfModifyWatch.shared.runs.run(a.terminal.blockID) {
                l.selfModify = run.kind == nil
                if run.finished { l.finished = run.task }
            }
            return l
        },
        fetch: { [unowned self] in
            guard let cli else { return nil }
            let known = known
            return { await Self.agents(cli, known: known) }
        },
        send: { [unowned self] in send($0, to: $1.terminal) },
        show: { [unowned self] in openAgent($0, floating: false) },
        read: { [unowned self] a in
            guard let cli else { return nil }
            let colors = colors
            return { await Self.output(cli, a.terminal, colors: colors) }
        },
        opened: { SelfModifyWatch.shared.opened($0.terminal.blockID) },
        close: { [unowned self] in
            close($0.terminal)
            SelfModifyWatch.shared.dropPending(pane: $0.terminal.blockID)
        },
        // Agents asked for and not at work yet come first, in place of what Rex says about their panes so far.
        merge: { fetched in
            let w = SelfModifyWatch.shared
            w.prunePending(Swift.Dictionary(fetched.map { ($0.terminal.blockID, $0.state) }, uniquingKeysWith: { a, _ in a }))
            return fetched
        },
        hurry: { !SelfModifyWatch.shared.pending.isEmpty },
        paneID: { $0.terminal.blockID },
        openTerminal: { [unowned self] in openAgent($0, floating: true, previous: $1) },
        emptyMessage: "No live Rex agents"))

    init(host: ExtensionHost) { self.host = host }

    func apply(_ s: ExtensionSettings) throws {
        known = Set(try s.strings("agents").map { $0.lowercased() })
        cliSetting = try s.path("cli")
        list.interval = max(0.5, try s.double("refresh"))
        list.quickInterval = max(0.1, try s.double("starting_refresh"))
        SelfModifyWatch.shared.pendingChanged = { [unowned self] in list.sourceChanged() }
        list.inRoot = try s.bool("in_root")
        colors = try s.bool("colors")
        SelfModifyWatch.shared.show = { [unowned self] in host.root("") }
        SelfModifyWatch.shared.showAgent = { [unowned self] in show($0.terminal) }
        SelfModifyWatch.shared.fetch = { [unowned self] in
            guard let cli else { return nil }
            let known = known
            return { await Self.agents(cli, known: known, only: $0) }
        }
    }

    func panelDidClose() { list.stop() }
    func disable() {
        list.stop()
        quickTerminal?.dismiss()
        SelfModifyWatch.shared.fetch = nil
        SelfModifyWatch.shared.showAgent = nil
        SelfModifyWatch.shared.pendingChanged = {}
    }
    private var rexApp: URL? { NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.superlogical.rex") }

    func searchAgents(_ query: String) -> PanelResults { list.searchAgents(query) }

    private var quickTerminal: RexQuickTerminal?
    private var openingSession = false

    private func openAgent(_ agent: RexAgents.Agent, floating: Bool, previous: NSRunningApplication? = nil) {
        guard !openingSession, let cli, let rexApp else { return }
        openingSession = true
        Task {
            defer { openingSession = false; quickTerminal = nil }
            do {
                let t = agent.terminal
                guard let live = await Self.agents(cli, known: known, only: [t.blockID])?.first,
                      live.app == agent.app else {
                    list.openList(notice: "Agent is no longer running")
                    return
                }
                let pane = live.terminal
                if floating {
                    let quick = RexQuickTerminal(cli: cli)
                    quickTerminal = quick
                    let chat = try await RexChatResume.resolve(cli: cli, session: pane.sessionID, block: pane.blockID, agent: live.app, sessionLabel: pane.sessionLabel)
                    try await quick.present(chat: chat, previous: previous) { [self] in
                        chat.rememberConversation(for: pane.blockID)
                        await markReviewed(live, cli: cli)
                    }
                    return
                }
                _ = try await NSWorkspace.shared.openApplication(at: rexApp, configuration: .init())
                var selected = false
                if let client = await Self.appClient(cli) {
                    selected = await Self.rex(cli, ["-C", client, "do", "session.select", "session_id=\(pane.sessionID)", "window_id=\(pane.windowID)"]).ok
                }
                if !selected {
                    // Rex also publishes a native Apple Events “show” command for local apps.
                    guard PermissionSession.shared.automation("com.superlogical.rex") else { return }
                    let script = """
                    on run argv
                        set suffixID to "/" & (item 1 of argv)
                        tell application id "com.superlogical.rex"
                            repeat with candidate in (get every session)
                                if (remote of candidate is false) and ((id of candidate) ends with suffixID) then
                                    show candidate
                                    return
                                end if
                            end repeat
                            error "The selected Rex session is no longer available."
                        end tell
                    end run
                    """
                    let reply = await Subprocess.run("/usr/bin/osascript", ["-e", script, pane.sessionID], errors: true)
                    guard reply.ok else { throw RexTerminalError("Couldn’t show the selected session. Check Rex’s Remote Control or Spotter’s Automation access.") }
                }
                guard await Self.rex(cli, ["window", "focus", "-s", pane.sessionID, pane.windowID]).ok,
                      await Self.rex(cli, ["focus", "-s", pane.sessionID, pane.blockID]).ok else {
                    throw RexTerminalError("Agent is no longer running")
                }
                await markReviewed(live, cli: cli)
            } catch {
                let alert = NSAlert()
                alert.messageText = "Couldn’t open the Rex pane"
                alert.informativeText = error.localizedDescription
                alert.runModal()
            }
        }
    }
    private func markReviewed(_ agent: RexAgents.Agent, cli: String) async {
        let pane = agent.terminal
        if let report = agent.completionID, reviewed[pane.blockID] != report {
            reviewed[pane.blockID] = report
            UserDefaults.standard.set(reviewed, forKey: "rexReviewedCompletions")
            list.sourceChanged()
        }

        guard let client = await Self.appClient(cli),
              RexUnreadState.isUnread(session: pane.sessionID, block: pane.blockID, completion: agent.completionID) else { return }
        let result = await Self.rex(cli, ["-C", client, "do", "client.tab.unread",
                                          "window_id=\(pane.windowID)", "block_id=\(pane.blockID)", "unread=false"])
        if !result.ok { NSLog("Spotter: Rex could not mark the finished agent pane as read") }
    }

    func lead(for query: String) -> [PanelItem] { list.lead(for: query) }
    func last(for query: String) -> [PanelItem] { list.last(for: query) }

    private var cli: String? { Self.findCLI(cliSetting) }

    /// The rex command: the configured one, one on the PATH, or the one inside Rex.app.
    static func findCLI(_ setting: String) -> String? {
        if !setting.isEmpty { return FileManager.default.isExecutableFile(atPath: setting) ? setting : nil }
        let home = NSHomeDirectory()
        let candidates = ["/opt/homebrew/bin/rex", "/usr/local/bin/rex", home + "/.local/bin/rex"]
        if let found = candidates.first(where: FileManager.default.isExecutableFile(atPath:)) { return found }
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.superlogical.rex") else { return nil }
        let bundled = app.appendingPathComponent("Contents/Helpers/Rex Server.rex/Contents/MacOS/rex").path
        return FileManager.default.isExecutableFile(atPath: bundled) ? bundled : nil
    }

    /// Runs the rex command; never starts a Rex server that isn't running.
    nonisolated private static func rex(_ cli: String, _ args: [String]) async -> Subprocess.Reply {
        await Subprocess.run(cli, ["--autostart=false", "--timeout", "3s"] + args)
    }

    /// Types the message into the agent's terminal, then presses Enter to submit it.
    private func send(_ text: String, to t: RexAgents.Terminal) {
        guard let cli else { return }
        Task {
            let typed = await Self.rex(cli, ["send", "-s", t.sessionID, "-b", t.blockID, text])
            guard typed.ok else { NSLog("raymarch: rex send failed"); return }
            // A moment for the agent's input box to take the text before Enter submits it.
            try? await Task.sleep(for: .milliseconds(80))
            _ = await Self.rex(cli, ["send-key", "-s", t.sessionID, "-b", t.blockID, "enter"])
        }
    }

    /// Closes the agent's pane, which ends the agent.
    private func close(_ t: RexAgents.Terminal) {
        guard let cli else { return }
        Task {
            let r = await Self.rex(cli, ["block", "close", "-s", t.sessionID, t.blockID])
            if !r.ok { NSLog("raymarch: rex block close failed") }
        }
    }

    // MARK: Talking to Rex

    /// Every session's terminals, then each terminal's status and processes, all at once. With `only`,
    /// the terminals in those panes and no others: three calls to Rex less for each one left out.
    nonisolated private static func agents(_ cli: String, known: Set<String>, only: Set<String>? = nil) async -> [RexAgents.Agent]? {
        let list = await rex(cli, ["api", "call", "session.list"])
        guard list.ok else { return nil }
        let sessions = RexAgents.sessions(list: list.data)
        let terminals = await withTaskGroup(of: [RexAgents.Terminal].self) { group in
            for s in sessions { group.addTask { RexAgents.terminals(view: await rex(cli, ["api", "call", "-s", s, "session.view"]).data) } }
            return await group.reduce(into: []) { $0 += $1 }
        }.filter { only?.contains($0.blockID) ?? true }
        @Sendable func call(_ t: RexAgents.Terminal, _ method: String) async -> Data? {
            let args = #"{"block_id":"\#(t.blockID)","method":"\#(method)"}"#
            let r = await rex(cli, ["api", "call", "-s", t.sessionID, "block.method", args])
            return r.ok ? r.data : nil
        }
        let found = await withTaskGroup(of: RexAgents.Agent?.self) { group in
            for t in terminals {
                group.addTask {
                    async let status = call(t, "program_status")
                    async let process = call(t, "process")
                    async let title = call(t, "title")
                    return RexAgents.agent(in: t, status: await status, process: await process, known: known, title: await title)
                }
            }
            return await group.reduce(into: [RexAgents.Agent]()) { if let a = $1 { $0.append(a) } }
        }
        return found.sorted {
            (RexAgents.rank($0.state), $0.terminal.sessionLabel, $0.terminal.blockID)
                < (RexAgents.rank($1.state), $1.terminal.sessionLabel, $1.terminal.blockID)
        }
    }

    /// The end of the terminal's screen and scrollback as text: the whole of it when short, otherwise
    /// its last part, read from where Rex keeps the long result. With colors, the text keeps its
    /// escape sequences, for `TerminalText`.
    nonisolated private static func output(_ cli: String, _ t: RexAgents.Terminal, colors: Bool) async -> String? {
        @Sendable func call(_ method: String, _ args: String) async -> [String: Any]? {
            let r = await rex(cli, ["api", "call", "-s", t.sessionID, "block.method",
                                    #"{"block_id":"\#(t.blockID)","method":"\#(method)","args":\#(args)}"#])
            return r.ok ? try? JSONSerialization.jsonObject(with: r.data) as? [String: Any] : nil
        }
        // Escape sequences take many bytes per line, so read more of them.
        let tail = colors ? 120_000 : 24_000
        let format = colors ? "vt" : "text"
        guard let first = await call("format", #"{"trim":true,"format":"\#(format)","max_bytes":\#(tail)}"#) else { return nil }
        guard let id = first["id"] as? Int, let total = first["total"] as? Int, total > tail else { return first["content"] as? String }
        // A part can come back shorter than asked, so read on until the end.
        var offset = total - tail, text = ""
        while offset < total {
            guard let part = await call("blob_read", #"{"id":\#(id),"offset":\#(offset),"max_bytes":65536}"#),
                  let data = part["data"] as? String, !data.isEmpty else { return nil }
            text += data
            offset += data.utf8.count
            if part["eof"] as? Bool == true { break }
        }
        // Starting partway through, the first line is cut: leave it out.
        return String(text.drop { $0 != "\n" }.dropFirst())
    }

    /// The Mac app's client, which shows sessions; -C needs it by ID.
    nonisolated private static func appClient(_ cli: String) async -> String? {
        let clients = await rex(cli, ["client", "ls", "--json"])
        return (try? JSONSerialization.jsonObject(with: clients.data) as? [String: Any])?["clients"]
            .flatMap { $0 as? [[String: Any]] }?
            .first { ($0["info"] as? [String: Any])?["kind"] as? String == "app" && ($0["info"] as? [String: Any])?["platform"] as? String == "macos" }?["client_id"] as? String
    }

    /// Mutes the tab of a window in the Rex app: no sound and no notification from Rex for it.
    nonisolated static func mute(_ cli: String, window: String) async {
        guard let app = await appClient(cli) else { return }
        let r = await rex(cli, ["-C", app, "do", "client.tab.mute", "muted=true", "window_id=\(window)"])
        if !r.ok { NSLog("raymarch: rex: tab not muted") }
    }

    /// Brings Rex forward on the agent's session, tab and pane.
    private func show(_ t: RexAgents.Terminal) {
        guard let cli else { return }
        Task {
            if let app = await Self.appClient(cli) {
                _ = await Self.rex(cli, ["-C", app, "do", "session.select", "session_id=\(t.sessionID)", "window_id=\(t.windowID)"])
            }
            _ = await Self.rex(cli, ["focus", "-s", t.sessionID, t.blockID])
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.superlogical.rex") {
                _ = try? await NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
            }
        }
    }
}
