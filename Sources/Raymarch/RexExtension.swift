import AppKit
import RaymarchCore

private struct RexTerminalError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// The coding agents running in Rex's terminals, listed as `AgentList` describes. Agents
/// are found by what they report to Rex (working, blocked, idle) or, for ones that report nothing, by
/// the program's name.
@MainActor
final class RexExtension: AgentSearchProvider {
    static let id = "rex"
    private let host: ExtensionHost
    private var known: Set<String> = []
    private var cliSetting = ""
    private var reviewed = UserDefaults.standard.dictionary(forKey: "rexReviewedCompletions") as? [String: String] ?? [:]
    private let home = NSHomeDirectory()

    private lazy var list = AgentList<RexAgents.Agent>(host: host, source: .init(
        name: "Rex", id: Self.id,
        missing: "Rex's command-line tool wasn't found; set extensions.rex.cli", stopped: "Rex isn't running",
        // What the agent is doing, from the title it gave its terminal, and where.
        label: { [unowned self] a in
            var l = AgentLabel(title: a.title ?? a.app, dir: a.cwd.map { AgentRows.folder($0) } ?? a.terminal.sessionLabel, app: a.app, status: a.state, place: a.terminal.sessionLabel)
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
        show: { [unowned self] in openAgent($0) },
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
        emptyMessage: "No live Rex agents"))

    init(host: ExtensionHost) { self.host = host }

    func apply(_ s: ExtensionSettings) throws {
        known = Set(try s.strings("agents").map { $0.lowercased() })
        cliSetting = try s.path("cli")
        list.interval = max(0.5, try s.double("refresh"))
        list.quickInterval = max(0.1, try s.double("starting_refresh"))
        SelfModifyWatch.shared.pendingChanged = { [unowned self] in list.sourceChanged() }
        list.inRoot = try s.bool("in_root")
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
        SelfModifyWatch.shared.fetch = nil
        SelfModifyWatch.shared.showAgent = nil
        SelfModifyWatch.shared.pendingChanged = {}
    }
    private var rexApp: URL? { NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.superlogical.rex") }

    func searchAgents(_ query: String) -> PanelResults { list.searchAgents(query) }

    private var openingSession = false

    private func openAgent(_ agent: RexAgents.Agent) {
        guard !openingSession, let cli, let rexApp else { return }
        openingSession = true
        Task {
            defer { openingSession = false }
            do {
                let t = agent.terminal
                guard let live = await Self.agents(cli, known: known, only: [t.blockID], session: t.sessionID)?.first,
                      live.app == agent.app else {
                    list.openList(notice: "Agent is no longer running")
                    return
                }
                let pane = live.terminal
                let running = NSRunningApplication.runningApplications(withBundleIdentifier: "com.superlogical.rex").first
                if running == nil {
                    _ = try await NSWorkspace.shared.openApplication(at: rexApp, configuration: .init())
                }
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
                running?.activate(options: [])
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
    nonisolated private static func agents(_ cli: String, known: Set<String>, only: Set<String>? = nil, session: String? = nil) async -> [RexAgents.Agent]? {
        let sessions: [String]
        if let session {
            sessions = [session]
        } else {
            let list = await rex(cli, ["api", "call", "session.list"])
            guard list.ok else { return nil }
            sessions = RexAgents.sessions(list: list.data)
        }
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
