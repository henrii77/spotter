import AppKit
import RaymarchCore
import UserNotifications

/// Presents configured scripts through the same command catalog as built-in commands.
@MainActor
final class ScriptCommands {
    private let host: ExtensionHost
    private let current: (String) -> ScriptCommand?
    private let dismiss: () -> Void
    private let paste: () -> String?

    private final class Run {
        let mode = "script-output-" + UUID().uuidString
        var lines: [String]?
    }

    init(host: ExtensionHost, current: @escaping (String) -> ScriptCommand?, dismiss: @escaping () -> Void,
         paste: @escaping () -> String?) {
        self.host = host
        self.current = current
        self.dismiss = dismiss
        self.paste = paste
    }

    func command(_ id: String, _ script: ScriptCommand) -> Command {
        var command = Command(id: ScriptCommand.prefix + id, title: script.name,
                              keepsOpen: script.argument != nil || script.confirm || script.output == .show || script.output == .notify || script.output == .paste,
                              defaultSymbol: script.symbol ?? "terminal") { [unowned self] in
            if script.argument != nil { ask(id, script) }
            else { prepare(id, script, query: "") }
        }
        if script.argument != nil {
            command.withText = { [unowned self] query in prepare(id, script, query: query) }
        }
        return command
    }

    private func symbol(_ id: String, _ script: ScriptCommand) -> String {
        host.symbol(ScriptCommand.prefix + id, script.symbol ?? "terminal")
    }

    private func ask(_ id: String, _ script: ScriptCommand, query: String = "") {
        guard let argument = script.argument, isCurrent(id, script) else { return }
        PanelPrompt(host: host).ask(script.name, "", [.text(argument, query)],
                                    button: script.confirm ? "Next" : "Run", symbol: symbol(id, script)) { [unowned self] values in
            prepare(id, script, query: values[0])
        }
    }

    private func prepare(_ id: String, _ script: ScriptCommand, query: String) {
        guard isCurrent(id, script) else { return }
        if script.confirm {
            PanelPrompt(host: host).confirm("Run \(script.name)?", button: "Run", symbol: symbol(id, script),
                                            cancel: { [unowned self] in
                if script.argument != nil { ask(id, script, query: query) }
                else { host.root("") }
            }) { [unowned self] in
                if isCurrent(id, script) { run(id, script, query: query) }
            }
        } else {
            run(id, script, query: query)
        }
    }

    /// A config save can replace a script while its prompt is open.
    private func isCurrent(_ id: String, _ script: ScriptCommand) -> Bool {
        guard current(id) == script else {
            fail(script, "The script changed or is off. Search for it again")
            return false
        }
        return true
    }

    private func run(_ id: String, _ script: ScriptCommand, query: String) {
        if script.output == .paste, !PermissionSession.shared.accessibility() { return }
        let result = script.output == .show ? Run() : nil
        if let result { showOutput(result, title: script.name, symbol: symbol(id, script)) }
        else if script.output != .notify { dismiss() }

        let permission = script.output == .notify ? PermissionSession.shared.begin() : nil
        Task {
            if script.output == .notify {
                guard Bundle.main.bundlePath.hasSuffix(".app") else {
                    PermissionSession.shared.finish(permission, "Notifications need the installed Spotter app")
                    return
                }
                let center = UNUserNotificationCenter.current()
                let settings = await center.notificationSettings()
                if let permission, !PermissionSession.shared.contains(permission) { return }
                if settings.authorizationStatus == .notDetermined {
                    do {
                        let granted = try await center.requestAuthorization(options: [.alert, .provisional])
                        PermissionSession.shared.dialogFinished(permission, granted ? "Notifications enabled · Run the script again" : "Notifications are off")
                    } catch {
                        PermissionSession.shared.finish(permission, "Notifications unavailable")
                    }
                    return
                }
                if settings.authorizationStatus == .denied {
                    PermissionSession.shared.finish(permission, "Notifications are off in System Settings")
                    return
                }
                if let permission {
                    guard PermissionSession.shared.contains(permission) else { return }
                    PermissionSession.shared.finish(permission)
                    dismiss()
                }
            }
            switch await ScriptRunner.run(script, query: query) {
            case .failure(let problem):
                fail(script, problem.message, stderr: problem.stderr)
            case .success(let output):
                switch script.output {
                case .silent: break
                case .copy: Self.copy(output)
                case .paste:
                    Self.copy(output)
                    if let problem = paste() { fail(script, problem) }
                case .show:
                    guard let result else { return }
                    result.lines = ScriptRunner.outputLines(output)
                    host.refresh(result.mode)
                case .notify:
                    do { try await Self.notify(script.name, output: output) }
                    catch { fail(script, "Could not send the notification", stderr: error.localizedDescription) }
                }
            }
        }
    }

    private func showOutput(_ run: Run, title: String, symbol: String) {
        host.show(PanelMode(name: run.mode, placeholder: "filter output") { query in
            guard let lines = run.lines else {
                return PanelResults([PanelItem(title: "Running \(title)…", iconPath: nil, keepsOpen: true, busy: true) {}])
            }
            if lines.isEmpty {
                return PanelResults([PanelItem(title: "No output from \(title)", iconPath: nil, symbol: symbol, keepsOpen: true) {}])
            }
            let shown = query.isEmpty ? lines : lines.filter { $0.localizedCaseInsensitiveContains(query) }
            return PanelResults(count: shown.count) { i in Self.copyRow(shown[i], symbol: symbol) }
        } onClose: { [unowned self] in host.root("") }, "")
    }

    private func fail(_ script: ScriptCommand, _ message: String, stderr: String = "") {
        let lines = ScriptRunner.outputLines(stderr)
        let heading = PanelItem(title: "\(script.name) · \(message)", iconPath: nil,
                                symbol: "xmark.octagon", keepsOpen: true) {}
        let rows = [heading] + lines.map { Self.copyRow($0, symbol: "exclamationmark.circle") }
        host.show(PanelMode(name: "script-error", placeholder: "script failed") { _ in
            PanelResults(rows)
        } onClose: { [unowned self] in host.root("") }, "")
    }

    private static func copyRow(_ line: String, symbol: String) -> PanelItem {
        PanelItem(title: line.isEmpty ? "Empty line" : line, iconPath: nil, symbol: symbol,
                  kind: ItemKind(label: "Copy", standalone: true), keepsOpen: true) { copy(line) }
    }

    private static func copy(_ text: String) {
        let clipboard = NSPasteboard.general
        clipboard.clearContents()
        clipboard.setString(text, forType: .string)
    }

    private static func notify(_ title: String, output: String) async throws {
        guard Bundle.main.bundlePath.hasSuffix(".app"), Bundle.main.bundleIdentifier != nil else {
            throw ConfigError("Notifications need the installed Spotter app")
        }
        let center = UNUserNotificationCenter.current()
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = output.isEmpty ? "Script finished" : output
        try await center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }
}
