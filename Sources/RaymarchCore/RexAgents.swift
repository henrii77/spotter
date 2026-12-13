import Foundation

/// Reading Rex's API replies to find the coding agents running in its terminals.
public enum RexAgents {
    /// A terminal in a Rex session.
    public struct Terminal: Equatable, Sendable {
        public let sessionID: String
        public let sessionLabel: String
        public let windowID: String
        public let windowLabel: String
        public let blockID: String
    }

    public struct Agent: Equatable, Sendable {
        public let terminal: Terminal
        /// The agent's name, e.g. "claude" or "codex".
        public let app: String
        /// What it reported: "working", "blocked", "idle", "done"; "running" when it reports nothing.
        public let state: String
        /// Where it runs.
        public let cwd: String?
        /// The title it gave its terminal, cleaned for a row; nil when it gave none.
        public var title: String? = nil
        /// The last line it reported about its status (Rex's `msg`); nil when it reported none.
        public var message: String? = nil
        /// Timestamp of the unread result reported by Rex (OSC 7501).
        public var completionID: String? = nil
    }

    /// The terminals in a session.view reply.
    public static func terminals(view: Data) -> [Terminal] {
        guard let v = try? JSONSerialization.jsonObject(with: view) as? [String: Any],
              let session = v["session_id"] as? String else { return [] }
        let label = v["label"] as? String ?? ""
        var out: [Terminal] = []
        for w in v["windows"] as? [[String: Any]] ?? [] {
            guard let windowID = w["window_id"] as? String else { continue }
            for layer in w["layers"] as? [[String: Any]] ?? [] {
                for b in layer["blocks"] as? [[String: Any]] ?? [] {
                    guard let id = b["block_id"] as? String,
                          (b["creator_name"] as? String ?? "").hasSuffix(".terminal") else { continue }
                    out.append(Terminal(sessionID: session, sessionLabel: label, windowID: windowID,
                                        windowLabel: w["label"] as? String ?? "", blockID: id))
                }
            }
        }
        return out
    }

    /// The session IDs in a session.list reply.
    public static func sessions(list: Data) -> [String] {
        guard let v = try? JSONSerialization.jsonObject(with: list) as? [String: Any] else { return [] }
        return (v["sessions"] as? [[String: Any]] ?? []).compactMap { $0["session_id"] as? String }
    }

    /// The agent in a terminal, from its program_status and process replies: one that reports its
    /// status to Rex, or a program in the foreground named in `known`. nil for anything else.
    public static func agent(in terminal: Terminal, status: Data?, process: Data?, known: Set<String>, title: Data? = nil) -> Agent? {
        let named = title.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }?["title"] as? String

        let p = process.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        let foreground = p?["foreground"] as? [String: Any]
        let cwd = foreground?["cwd"] as? String
        let pid = (foreground?["pid"] as? NSNumber)?.int32Value
        /// The terminal's title, or for Claude Code with no useful one, its last prompt from the session files.
        func titled(_ app: String) -> String? {
            if let t = AgentTitle.clean(named, app: app) { return t }
            guard app.lowercased().contains("claude"), let pid else { return nil }
            return ClaudeSessions.shared.title(pid: pid)
        }
        let s = status.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        // Completion records can survive the reporting process.
        let records = (s?["records"] as? [[String: Any]] ?? []).sorted {
            ($0["updated_at"] as? String ?? "") > ($1["updated_at"] as? String ?? "")
        }
        if let r = records.first, let state = r["state"] as? String {
            let app = r["effective_app"] as? String ?? r["app"] as? String ?? (r["owner"] as? [String: Any])?["name"] as? String ?? "agent"
            let message = records.lazy.compactMap { ($0["msg"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .first { !$0.isEmpty }
            let completion = state == "done" || state == "error"
            return Agent(terminal: terminal, app: app, state: state, cwd: cwd,
                         title: titled(app) ?? r["title"] as? String, message: message,
                         completionID: completion ? r["updated_at"] as? String : nil)
        }
        if let name = foreground?["name"] as? String, known.contains(name.lowercased()) {
            return Agent(terminal: terminal, app: name, state: "running", cwd: cwd, title: titled(name))
        }
        return nil
    }

    /// The terminal `rex new --json` made, from its reply; nil when the reply names none.
    public static func terminal(new: Data, label: String) -> Terminal? {
        guard let v = try? JSONSerialization.jsonObject(with: new) as? [String: Any], let session = v["session_id"] as? String,
              let w = (v["initial_windows"] as? [[String: Any]])?.first, let window = w["window_id"] as? String,
              let block = (w["block_ids"] as? [String])?.first else { return nil }
        return Terminal(sessionID: session, sessionLabel: label, windowID: window, windowLabel: w["label"] as? String ?? "", blockID: block)
    }

    /// An agent just asked for, as it reads until Rex reports it: at work on `task` in `cwd`. Before Rex
    /// made its terminal (nil), it has a stand-in one that no other agent has, named by `id`.
    public static func starting(app: String, task: String, cwd: String, in terminal: Terminal?, id: Int) -> Agent {
        Agent(terminal: terminal ?? Terminal(sessionID: "", sessionLabel: "", windowID: "", windowLabel: "", blockID: "starting:\(id)"),
              app: app, state: "working", cwd: cwd.isEmpty ? nil : cwd, title: task)
    }

    /// Ones that need you first, then busy ones, then the rest.
    public static func rank(_ state: String) -> Int {
        switch state {
        case "blocked": 0
        case "working", "running": 1
        case "done": 2
        default: 3
        }
    }
}
