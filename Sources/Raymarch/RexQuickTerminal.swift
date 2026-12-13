import AppKit
import RaymarchCore

struct RexTerminalError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

@MainActor
final class RexQuickTerminal {
    private struct View: Decodable {
        struct Window: Decodable {
            struct Layer: Decodable {
                struct Block: Decodable { let block_id, creator_name: String }
                let blocks: [Block]
            }
            let window_id, focused_block_id: String
            let layers: [Layer]
            var blocks: [Layer.Block] { layers.flatMap(\.blocks) }
        }
        let session_id, active_window_id: String
        let windows: [Window]
        var active: Window? { windows.first { $0.window_id == active_window_id } }
    }
    private struct Created: Decodable { let window_id: String; let block_ids: [String] }
    private struct Swap: Codable {
        let session, original, attachment, temporaryWindow: String
        var keepChat: Bool? = nil
    }
    private let journal = "RexQuickTerminalPendingSwap"
    private let cli: String
    private var dismissed = false
    private var restoreFocus = false
    private var closeShortcut: HotKey?
    private var mouse: Any?
    private var localMouse: Any?
    private var activation: NSObjectProtocol?
    init(cli: String) { self.cli = cli }
    func dismiss() {
        closeShortcut = nil
        dismissed = true
    }

    private func rex(_ args: [String]) async throws -> Data {
        let result = await Subprocess.run(cli, ["--autostart=false", "--timeout", "3s"] + args, errors: true)
        guard result.ok else {
            let detail = String(decoding: result.data.prefix(400), as: UTF8.self)
            throw RexTerminalError(detail.isEmpty ? "Rex couldn’t complete the terminal operation." : detail)
        }
        return result.data
    }

    private func inspect(_ session: String) async throws -> View {
        try await JSONDecoder().decode(View.self, from: rex(["session", "inspect", session, "--json"]))
    }

    // Close only the helper block, and only after the user's shell has been returned.
    private func recover() async throws {
        guard let data = UserDefaults.standard.data(forKey: journal) else { return }
        let swap = try JSONDecoder().decode(Swap.self, from: data)
        let view = try await inspect(swap.session)
        if let parked = view.windows.first(where: { $0.window_id == swap.temporaryWindow }) {
            let ids = parked.blocks.map(\.block_id)
            if ids == [swap.original] {
                _ = try await rex(["swap", "-s", swap.session, swap.original, swap.attachment])
            }
            let restored = try await inspect(swap.session)
            guard restored.windows.first(where: { $0.window_id == swap.temporaryWindow })?.blocks.map(\.block_id) == [swap.attachment] else {
                throw RexTerminalError("The Quick Terminal layout changed. Spotter left its panes open.")
            }
            if swap.keepChat != true {
                _ = try await rex(["block", "close", "-s", swap.session, swap.attachment])
            }
        }
        if swap.keepChat != true {
            let remaining = Self.chatBlocks.filter { $0.value != swap.attachment }
            UserDefaults.standard.set(remaining, forKey: "RexQuickTerminalChatBlocks")
        }
        UserDefaults.standard.removeObject(forKey: journal)
    }

    private func toggle() async throws {
        let result = await Subprocess.run("/usr/bin/osascript", ["-e", "tell application id \"com.superlogical.rex\" to perform \"client.quick_terminal.toggle\""], errors: true)
        if !result.ok { throw RexTerminalError("Rex couldn’t toggle its Quick Terminal. Check Spotter’s Automation permission for Rex.") }
    }

    private func windows() -> [CGWindowID: CGRect] {
        guard let pid = NSRunningApplication.runningApplications(withBundleIdentifier: "com.superlogical.rex").first?.processIdentifier,
              let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], 0) as? [[String: Any]] else { return [:] }
        var result: [CGWindowID: CGRect] = [:]
        for row in rows where row[kCGWindowOwnerPID as String] as? Int32 == pid && row[kCGWindowLayer as String] as? Int == NSWindow.Level.floating.rawValue {
            if let id = row[kCGWindowNumber as String] as? CGWindowID, let bounds = row[kCGWindowBounds as String] as? NSDictionary,
               let rect = CGRect(dictionaryRepresentation: bounds) { result[id] = rect }
        }
        return result
    }

    private func watch(_ id: CGWindowID) throws {
        closeShortcut = HotKey(combo: KeyCombo(keyCode: KeyCombo.keyCodes["w"]!, modifiers: .command)) { [weak self] in
            self?.restoreFocus = true
            self?.dismiss()
        }
        guard closeShortcut != nil else { throw RexTerminalError("Spotter couldn’t reserve ⌘W to dismiss the Quick Terminal.") }
        let clicked: (NSEvent) -> Void = { [weak self] event in
            guard let self, let point = event.cgEvent?.location else { return }
            if self.windows()[id]?.contains(point) != true { self.dismiss() }
        }
        let buttons: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        mouse = NSEvent.addGlobalMonitorForEvents(matching: buttons, handler: clicked)
        localMouse = NSEvent.addLocalMonitorForEvents(matching: buttons) { event in clicked(event); return event }
        activation = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            if app?.bundleIdentifier != "com.superlogical.rex" {
                MainActor.assumeIsolated { self?.dismiss() }
            }
        }
    }

    nonisolated static var chatBlocks: [String: String] {
        UserDefaults.standard.dictionary(forKey: "RexQuickTerminalChatBlocks") as? [String: String] ?? [:]
    }

    private func resume(_ chat: RexChatResume, in quick: View, chats: [String: String]) async throws -> (String, String) {
        let cached = chats[chat.key]
        if let cached, let parked = quick.windows.first(where: { $0.blocks.map(\.block_id) == [cached] }),
           let info = try? await rex(["block", "call", "-s", quick.session_id, "-b", cached, "process"]),
           let fields = try? JSONSerialization.jsonObject(with: info) as? [String: Any], fields["foreground"] is [String: Any] {
            return (cached, parked.window_id)
        } else {
            if let cached, quick.windows.contains(where: { $0.blocks.map(\.block_id) == [cached] }) {
                // Only discard a chat pane whose child demonstrably exited.
                let info = try await rex(["block", "call", "-s", quick.session_id, "-b", cached, "process"])
                guard let fields = try JSONSerialization.jsonObject(with: info) as? [String: Any],
                      fields["last_exit"] != nil, !(fields["last_exit"] is NSNull) else { throw RexTerminalError("Rex couldn’t read the resumed chat’s status.") }
                _ = try await rex(["block", "close", "-s", quick.session_id, cached])
            }
            var args = ["window", "new", "-s", quick.session_id, "Spotter Agent Chat", "--focus=false", "--keep-open", "--json", "--shell=none"]
            if let cwd = chat.cwd { args += ["--cwd", cwd] }
            for variable in chat.environment { args += ["--env", variable] }
            // Keep command arguments separate. Resume records may contain private arguments.
            let reply = await Subprocess.run(cli, ["--autostart=false", "--timeout", "3s"] + args + ["--"] + chat.command)
            guard reply.ok, let created = try? JSONDecoder().decode(Created.self, from: reply.data), let id = created.block_ids.first else {
                throw RexTerminalError("Rex couldn’t start this agent’s resume command.")
            }
            var chats = Self.chatBlocks
            chats[chat.key] = id
            UserDefaults.standard.set(chats, forKey: "RexQuickTerminalChatBlocks")
            return (id, created.window_id)
        }
    }

    private func showAttachment(_ attachment: String, window: String, original: String, in quick: View) async throws {
        guard attachment != original else { return }
        let borrowed = quick.windows.contains { $0.window_id == window }
        let swap = Swap(session: quick.session_id, original: original, attachment: attachment,
                        temporaryWindow: window, keepChat: borrowed)
        UserDefaults.standard.set(try JSONEncoder().encode(swap), forKey: journal)
        _ = try await rex(["swap", "-s", quick.session_id, original, attachment])
    }

    func present(chat: RexChatResume.Target, previous: NSRunningApplication?, onPresented: () async -> Void = {}) async throws {
        guard PermissionSession.shared.automation("com.superlogical.rex") else { return }
        try await recover()
        var panelID: CGWindowID?
        var failure: Error?
        do {
            guard windows().count <= 1 else { throw RexTerminalError("Rex has several floating windows open. Close the others and try again.") }
            if windows().isEmpty { try await toggle() }
            for _ in 0..<30 {
                if let id = windows().keys.first { panelID = id; break }
                try await Task.sleep(for: .milliseconds(50))
            }
            guard let panelID else { throw RexTerminalError("Rex didn’t display its Quick Terminal.") }
            try watch(panelID)
            let quick = try await inspect("quick-terminal")
            guard let original = quick.active?.focused_block_id else { throw RexTerminalError("The Quick Terminal has no active pane.") }
            let chats = Self.chatBlocks.filter { entry in quick.windows.contains { $0.blocks.contains { $0.block_id == entry.value } } }
            let attachment: String
            let window: String
            switch chat {
            case .parked(let indexed):
                var match: View.Window?
                for candidate in quick.windows where candidate.blocks.count == 1 {
                    let block = candidate.blocks[0].block_id
                    guard chats.values.contains(block),
                          await indexed.matchesParked(cli: cli, session: quick.session_id, block: block) else { continue }
                    match = candidate
                    break
                }
                guard await indexed.sourceStillMatches(cli: cli) else {
                    throw RexTerminalError("The selected conversation changed. Select its agent again.")
                }
                if let match, await indexed.matchesParked(cli: cli, session: quick.session_id, block: match.blocks[0].block_id) {
                    attachment = match.blocks[0].block_id
                    window = match.window_id
                } else if let previous = indexed.previousResume {
                    // The previous temporary pane was dismissed. Reopen the verified thread in a fresh pane.
                    (attachment, window) = try await resume(previous, in: quick, chats: [:])
                } else {
                    throw RexTerminalError("Couldn’t verify a running Quick Terminal pane for this conversation. Use ⌘Return to open its Rex pane.")
                }
            case .resume(let chat):
                (attachment, window) = try await resume(chat, in: quick, chats: chats)
            }
            try await showAttachment(attachment, window: window, original: original, in: quick)
            if !dismissed, windows()[panelID] != nil { await onPresented() }
            while !dismissed && windows()[panelID] != nil { try await Task.sleep(for: .milliseconds(100)) }
        } catch { failure = error }
        closeShortcut = nil
        if let mouse { NSEvent.removeMonitor(mouse) }
        if let localMouse { NSEvent.removeMonitor(localMouse) }
        if let activation { NSWorkspace.shared.notificationCenter.removeObserver(activation) }
        if let panelID, windows()[panelID] != nil { do { try await toggle() } catch { failure = error } }
        try await recover()
        let front = NSWorkspace.shared.frontmostApplication
        if restoreFocus, front?.bundleIdentifier == "com.superlogical.rex" || front?.processIdentifier == ProcessInfo.processInfo.processIdentifier {
            previous?.activate(options: [])
        }
        if let failure { throw failure }
    }
}
