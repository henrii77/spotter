import Foundation
import CryptoKit
import Darwin
import RaymarchCore

/// The foreground agent's own command for resuming a particular conversation.
struct RexChatResume {
    let command: [String]
    let cwd: String?
    var environment: [String] = []

    var key: String {
        let data = (try? JSONEncoder().encode([command, [cwd ?? ""], environment])) ?? Data()
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private struct ProcessInfo: Decodable {
        struct Foreground: Decodable { let pid: Int32; let name: String; let path, cwd: String? }
        let foreground: Foreground?
    }
    private struct Records: Decodable {
        struct Record: Decodable {
            struct Owner: Decodable { let pid: Int32; let name: String }
            let owner: Owner
            let chosen, trusted: Bool?
            let command: [String]
            let reported_command: [String]?
            let cwd, source: String?
            let env: [String]?
        }
        let records: [Record]
    }

    // A directly launched "codex resume <uuid>" already identifies its conversation,
    // including when the TUI has closed its transcript between writes.
    private static func codexInvocation(_ pid: Int32) -> (id: String?, home: String?) {
        var mib = [CTL_KERN, KERN_PROCARGS2, pid]
        var length = 0
        guard sysctl(&mib, 3, nil, &length, nil, 0) == 0, length > 4 else { return (nil, nil) }
        var data = [UInt8](repeating: 0, count: length)
        guard sysctl(&mib, 3, &data, &length, nil, 0) == 0 else { return (nil, nil) }
        let argc = Int(data.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) })
        guard argc > 0, let end = data[4..<length].firstIndex(of: 0),
              let start = data[end..<length].firstIndex(where: { $0 != 0 }) else { return (nil, nil) }
        let fields = data[start..<length].split(separator: 0, omittingEmptySubsequences: false)
        let argv = fields.prefix(argc).map { String(decoding: $0, as: UTF8.self) }
        let id = zip(argv, argv.dropFirst()).first(where: { $0 == "resume" && UUID(uuidString: $1) != nil })?.1
        let prefix = Array("CODEX_HOME=".utf8)
        let home = fields.dropFirst(argc).first(where: { $0.starts(with: prefix) }).map { String(decoding: $0.dropFirst(prefix.count), as: UTF8.self) }
        return (id, home)
    }

    enum Target {
        case resume(RexChatResume)
        case parked(IndexedChat)

        // A temporary pane goes away on dismissal. Retain only the last verified thread ID for its source.
        func rememberConversation(for block: String) {
            let id: UUID
            switch self {
            case .parked(let indexed): id = indexed.id
            case .resume(let chat):
                guard let program = chat.command.first, URL(fileURLWithPath: program).lastPathComponent == "codex",
                      let pair = zip(chat.command, chat.command.dropFirst()).first(where: { $0.0 == "resume" }),
                      let thread = UUID(uuidString: pair.1) else { return }
                id = thread
            }
            var known = UserDefaults.standard.dictionary(forKey: "RexViewedCodexThreads") as? [String: String] ?? [:]
            known[block] = id.uuidString
            UserDefaults.standard.set(known, forKey: "RexViewedCodexThreads")
        }
    }

    struct IndexedChat {
        let id: UUID
        let sourcePID: Int32
        let sourceSession, sourceBlock, sessionLabel: String
        let indexURL: URL
        let previousResume: RexChatResume?

        private struct Title: Decodable {
            struct Owner: Decodable { let pid: Int32 }
            let title: String
            let owner: Owner
        }

        static func conversation(cli: String, session: String, block: String, pid: Int32,
                                 label: String, index: URL) async throws -> UUID? {
            let args = ["--autostart=false", "--timeout", "3s", "block", "call", "-s", session, "-b", block, "title"]
            let reply = await Subprocess.run(cli, args)
            guard reply.ok, let title = try? JSONDecoder().decode(Title.self, from: reply.data),
                  title.owner.pid == pid, let name = AgentTitle.clean(title.title, app: "codex"),
                  let data = try? Data(contentsOf: index) else { return nil }
            do { return try CodexSessionIndex.lookup(name, sessionLabel: label, in: data) }
            catch CodexSessionIndex.LookupError.ambiguous {
                throw RexTerminalError("Several Codex chats have this title. Use ⌘Return to open the selected Rex pane.")
            }
        }

        func matchesParked(cli: String, session: String, block: String) async -> Bool {
            let args = ["--autostart=false", "--timeout", "3s", "block", "call", "-s", session, "-b", block, "process"]
            let result = await Subprocess.run(cli, args)
            guard result.ok, let fg = try? JSONDecoder().decode(ProcessInfo.self, from: result.data).foreground,
                  fg.name.lowercased() == "codex", let resumed = codexInvocation(fg.pid).id,
                  UUID(uuidString: resumed) == id else { return false }
            // A TUI can switch threads after launch. Verify its current title as well as its argv.
            return (try? await Self.conversation(cli: cli, session: session, block: block, pid: fg.pid,
                                                 label: sessionLabel, index: indexURL)) == id
        }

        func sourceStillMatches(cli: String) async -> Bool {
            (try? await Self.conversation(cli: cli, session: sourceSession, block: sourceBlock, pid: sourcePID,
                                          label: sessionLabel, index: indexURL)) == id
        }
    }

    static func resolve(cli: String, session: String, block: String, agent: String, sessionLabel: String) async throws -> Target {
        let args = ["--autostart=false", "--timeout", "3s", "block", "call", "-s", session, "-b", block]
        async let process = Subprocess.run(cli, args + ["process"])
        async let metadata = Subprocess.run(cli, args + ["program_resume_records"])
        guard let fg = try? JSONDecoder().decode(ProcessInfo.self, from: await process.data).foreground else {
            throw RexTerminalError("Agent is no longer running")
        }
        let records = try? JSONDecoder().decode(Records.self, from: await metadata.data)
        if let record = records?.records.first(where: { r in
            guard r.chosen == true, r.trusted == true, r.owner.pid == fg.pid, r.owner.name == fg.name,
                  r.command.count > 1 else { return false }
            // Detection replays the original argv. A plain invocation can start an unrelated chat.
            let tokens = r.command.dropFirst()
            if tokens.contains("--last") || tokens.contains("--continue") { return false }
            if r.source == "detected" || ["codex", "claude"].contains(URL(fileURLWithPath: r.command[0]).lastPathComponent) {
                return zip(tokens, tokens.dropFirst()).contains { ["resume", "--resume", "--session", "-s", "-r"].contains($0) && !$1.hasPrefix("-") }
            }
            return true
        }) {
            return .resume(Self(command: record.command, cwd: record.cwd ?? fg.cwd, environment: record.env ?? []))
        }
        guard let exe = fg.path, FileManager.default.isExecutableFile(atPath: exe) else {
            throw RexTerminalError("The agent executable is unavailable. Use ⌘Return to open its Rex pane.")
        }
        // Even when Rex cannot replay a command under its trust rules, a live
        // foreground agent can identify its chat. Use only its UUID, never
        // execute the reported command or import its options in this path.
        let native = URL(fileURLWithPath: exe).lastPathComponent.lowercased()
        if ["codex", "claude"].contains(native), agent.lowercased().contains(native),
           let report = records?.records.first(where: { $0.owner.pid == fg.pid && $0.owner.name == fg.name && $0.source != "detected" }) {
            let args = report.reported_command ?? report.command
            let flag = native == "codex" ? "resume" : "--resume"
            if let program = args.first, URL(fileURLWithPath: program).lastPathComponent.lowercased() == native,
               let id = zip(args, args.dropFirst()).first(where: { $0 == flag && UUID(uuidString: $1) != nil })?.1 {
                let home = native == "codex" ? codexInvocation(fg.pid).home : nil
                return .resume(Self(command: [exe, flag, id], cwd: fg.cwd, environment: home.map { ["CODEX_HOME=" + $0] } ?? []))
            }
        }
        if agent.lowercased().contains("claude"), fg.name.lowercased().contains("claude") {
            let info = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/sessions/\(fg.pid).json")
            if let data = try? Data(contentsOf: info), let entry = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let id = entry["sessionId"] as? String, UUID(uuidString: id) != nil {
                return .resume(Self(command: [exe, "--resume", id], cwd: entry["cwd"] as? String ?? fg.cwd))
            }
        }
        if agent.lowercased().contains("codex"), fg.name.lowercased().contains("codex") {
            let invocation = codexInvocation(fg.pid)
            if let id = invocation.id {
                return .resume(Self(command: [exe, "resume", id], cwd: fg.cwd,
                            environment: invocation.home.map { ["CODEX_HOME=" + $0] } ?? []))
            }
            // The TUI can own its rollout itself or through a dedicated app-server child.
            let children = await Subprocess.run("/usr/bin/pgrep", ["-P", String(fg.pid)])
            let pids = [fg.pid] + String(decoding: children.data, as: UTF8.self).split(whereSeparator: \.isNewline).compactMap { Int32($0) }
            let files = await Subprocess.run("/usr/sbin/lsof", ["-nP", "-Fn", "-p", pids.map(String.init).joined(separator: ",")])
            var chats: [String: URL] = [:]
            for line in String(decoding: files.data, as: UTF8.self).split(whereSeparator: \.isNewline) where line.hasPrefix("n/") {
                let file = URL(fileURLWithPath: String(line.dropFirst()))
                let name = file.deletingPathExtension().lastPathComponent
                guard file.pathExtension == "jsonl", name.hasPrefix("rollout-"), let id = UUID(uuidString: String(name.suffix(36))),
                      let sessions = file.pathComponents.lastIndex(of: "sessions") else { continue }
                chats[id.uuidString.lowercased()] = URL(fileURLWithPath: NSString.path(withComponents: Array(file.pathComponents[..<sessions])))
            }
            if chats.count == 1, let (id, home) = chats.first {
                return .resume(Self(command: [exe, "resume", id], cwd: fg.cwd, environment: ["CODEX_HOME=" + home.path]))
            }
            let home = invocation.home.map { URL(fileURLWithPath: $0) }
                ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex")
            let index = home.appendingPathComponent("session_index.jsonl")
            if let id = try await IndexedChat.conversation(cli: cli, session: session, block: block, pid: fg.pid,
                                                           label: sessionLabel, index: index) {
                let known = UserDefaults.standard.dictionary(forKey: "RexViewedCodexThreads") as? [String: String]
                let previousResume = native == "codex" && known?[block] == id.uuidString
                    ? Self(command: [exe, "resume", id.uuidString.lowercased()], cwd: fg.cwd,
                           environment: invocation.home.map { ["CODEX_HOME=" + $0] } ?? [])
                    : nil
                return .parked(IndexedChat(id: id, sourcePID: fg.pid, sourceSession: session, sourceBlock: block,
                                          sessionLabel: sessionLabel, indexURL: index, previousResume: previousResume))
            }
        }
        throw RexTerminalError("No exact resume command is available for this chat. Use ⌘Return to open its Rex pane.")
    }
}
