import AppKit
import RaymarchCore

/// Taildrop through the tailscale CLI. taildrop:send sends the files selected in Finder (or file URLs on
/// the clipboard, or ones picked in an open panel) to a device chosen from a list; taildrop:receive moves
/// files waiting in the Taildrop inbox into the download folder and lists them. taildrop:clipboard sends
/// what is on the clipboard, ignoring Finder: copied files as they are, text or an image as a new file.
@MainActor
final class TaildropExtension: LauncherExtension {
    static let id = "taildrop"
    private let host: ExtensionHost
    private var cli = "", downloads = ""

    init(host: ExtensionHost) { self.host = host }

    func apply(_ s: ExtensionSettings) throws {
        cli = try s.path("cli")
        downloads = try s.path("download_dir")
    }

    var commands: [Command] {
        [Command(id: "send", title: "send", keepsOpen: true) { [unowned self] in send() },
         Command(id: "clipboard", title: "clipboard", keepsOpen: true) { [unowned self] in sendClipboard() },
         Command(id: "receive", title: "receive", keepsOpen: true) { [unowned self] in receive() }]
    }

    // MARK: Sending

    private enum Targets {
        case loading
        case loaded([Taildrop.Target])
        case failed(String)
    }
    private enum Transfer: Equatable {
        case sending
        case sent
        case failed(String)
    }
    private var files: [URL] = []
    private var targets = Targets.loading
    /// The state of each send in this session, by device address.
    private var transfers: [String: Transfer] = [:]

    private func send() {
        let picked = Outgoing.finderSelection() ?? Outgoing.clipboardFiles()
        if let picked, !picked.isEmpty { start(picked) } else { pickFiles() }
    }

    private func sendClipboard() {
        if let urls = Outgoing.clipboardFiles() ?? Outgoing.clipboardContentFile(folder: "raymarch-taildrop") { start(urls); return }
        files = []
        targets = .failed("The clipboard has nothing to send")
        host.present(sendMode, "")
    }

    private func start(_ urls: [URL]) {
        files = urls
        transfers = [:]
        targets = .loading
        host.present(sendMode, "")
        Task {
            let out = await run(["file", "cp", "--targets"])
            if out.code == 0 { targets = .loaded(Taildrop.targets(fromListing: out.stdout)) }
            else { targets = .failed(Self.reason(out)) }
            host.refresh(Self.sendModeName)
        }
    }

    private static let sendModeName = "taildrop-send"

    private var sendMode: PanelMode {
        let what = files.count == 1 ? files[0].lastPathComponent : files.isEmpty ? "the clipboard" : "\(files.count) files"
        return PanelMode(name: Self.sendModeName, placeholder: "send \(what) to…") { [unowned self] q in
            switch targets {
            case .loading:
                return PanelResults([PanelItem(title: "Finding devices…", iconPath: nil, keepsOpen: true, busy: true) {}])
            case .failed(let message):
                return PanelResults([PanelItem(title: message, iconPath: nil, symbol: "xmark.octagon",
                                               kind: ItemKind(label: "Retry", standalone: true), keepsOpen: true) { [unowned self] in
                    if files.isEmpty { sendClipboard() } else { start(files) }
                }])
            case .loaded(let list):
                if list.isEmpty {
                    return PanelResults([PanelItem(title: "No devices can receive files", iconPath: nil, symbol: "xmark.octagon", keepsOpen: true) {}])
                }
                let shown = q.trimmingCharacters(in: .whitespaces).isEmpty ? list : Fuzzy.rank(q, list, limit: .max, name: \.name)
                return PanelResults(count: shown.count) { [unowned self] i in row(shown[i]) }
            }
        } onClose: { [unowned self] in
            host.root("")
        }
    }

    private func row(_ t: Taildrop.Target) -> PanelItem {
        let symbol = host.symbol(Self.qualified("send"), "paperplane")
        switch transfers[t.address] {
        case .sending:
            return PanelItem(title: "Sending to \(t.name)", iconPath: nil, kind: ItemKind(label: "Sending", standalone: true),
                             keepsOpen: true, busy: true) {}
        case .sent:
            return PanelItem(title: "Sent to \(t.name)", iconPath: nil, symbol: "checkmark.circle",
                             kind: ItemKind(label: "Send again", standalone: true), keepsOpen: true) { [unowned self] in transfer(to: t) }
        case .failed(let message):
            return PanelItem(title: "Couldn't send to \(t.name)", iconPath: nil, symbol: "xmark.octagon",
                             kind: ItemKind(label: message, standalone: true), keepsOpen: true) { [unowned self] in transfer(to: t) }
        case nil:
            return PanelItem(title: t.name, iconPath: nil, symbol: t.online ? symbol : "moon.zzz",
                             kind: ItemKind(label: t.online ? t.address : t.note, standalone: true), keepsOpen: true) { [unowned self] in
                transfer(to: t)
            }
        }
    }

    private func transfer(to t: Taildrop.Target) {
        guard transfers[t.address] != .sending else { return }
        transfers[t.address] = .sending
        host.refresh(Self.sendModeName)
        let paths = files.map(\.path)
        Task {
            let out = await run(["file", "cp", "--update-interval=0"] + paths + [t.name + ":"])
            transfers[t.address] = out.code == 0 ? .sent : .failed(Self.reason(out))
            host.refresh(Self.sendModeName)
        }
    }

    /// A file to send, chosen in the launcher, when nothing is selected in Finder or copied.
    private func pickFiles() {
        PanelPrompt(host: host).file("Choose a file to send with Taildrop", "To send more than one, select them in Finder first.",
                                     types: [], button: "Send") { [unowned self] in start([$0]) }
    }

    // MARK: Receiving

    private enum Inbox {
        case receiving
        case received([URL])
        case failed(String)
    }
    private var inbox = Inbox.receiving
    private static let receiveModeName = "taildrop-receive"

    private func receive() {
        inbox = .receiving
        host.present(receiveMode, "")
        let dir = downloads
        Task {
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            let before = Self.contents(of: dir)
            let out = await run(["file", "get", "--conflict=rename", dir])
            let new = Self.contents(of: dir).subtracting(before).sorted().map { URL(fileURLWithPath: dir).appendingPathComponent($0) }
            inbox = out.code == 0 || !new.isEmpty ? .received(new) : .failed(Self.reason(out))
            host.refresh(Self.receiveModeName)
        }
    }

    private static func contents(of dir: String) -> Set<String> {
        Set((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? [])
    }

    private var receiveMode: PanelMode {
        PanelMode(name: Self.receiveModeName, placeholder: "taildrop inbox") { [unowned self] _ in
            switch inbox {
            case .receiving:
                return PanelResults([PanelItem(title: "Receiving…", iconPath: nil, keepsOpen: true, busy: true) {}])
            case .failed(let message):
                return PanelResults([PanelItem(title: message, iconPath: nil, symbol: "xmark.octagon",
                                               kind: ItemKind(label: "Retry", standalone: true), keepsOpen: true) { [unowned self] in
                    receive()
                }])
            case .received(let urls):
                if urls.isEmpty {
                    return PanelResults([PanelItem(title: "No files waiting", iconPath: nil, symbol: "tray",
                                                   kind: ItemKind(label: "Check again", standalone: true), keepsOpen: true) { [unowned self] in
                        receive()
                    }])
                }
                return PanelResults(urls.map { url in
                    PanelItem(title: url.lastPathComponent, iconPath: url.path, kind: ItemKind(label: "Show in Finder"),
                              restoresFocus: false, opensFile: true) {
                        NSWorkspace.shared.activateFileViewerSelecting([url])
                    }
                })
            }
        } onClose: { [unowned self] in
            host.root("")
        }
    }

    // MARK: tailscale

    private var executable: String? {
        if !cli.isEmpty { return FileManager.default.isExecutableFile(atPath: cli) ? cli : nil }
        return ["/opt/homebrew/bin/tailscale", "/usr/local/bin/tailscale",
                "/Applications/Tailscale.app/Contents/MacOS/Tailscale"].first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    private struct Output: Sendable {
        let code: Int32
        let stdout: String
        let stderr: String
    }

    /// The last line of what went wrong, short enough for a row.
    private static func reason(_ out: Output) -> String {
        let lines = (out.stderr + "\n" + out.stdout).split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("Warning: client version") }
        return lines.last ?? "tailscale exited with \(out.code)"
    }

    /// Runs the tailscale CLI off the main thread.
    private func run(_ args: [String]) async -> Output {
        guard let exe = executable else {
            return Output(code: -1, stdout: "", stderr: "tailscale CLI not found: brew install tailscale, or set extensions.taildrop.cli")
        }
        return await Task.detached(priority: .userInitiated) {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: exe)
            p.arguments = args
            let out = Pipe(), err = Pipe()
            p.standardInput = FileHandle.nullDevice
            p.standardOutput = out
            p.standardError = err
            do { try p.run() } catch { return Output(code: -1, stdout: "", stderr: error.localizedDescription) }
            // Read both pipes before waiting, so a full pipe can't stall the process.
            async let stdout = out.fileHandleForReading.readDataToEndOfFile()
            let stderr = err.fileHandleForReading.readDataToEndOfFile()
            let data = await stdout
            p.waitUntilExit()
            return Output(code: p.terminationStatus, stdout: String(decoding: data, as: UTF8.self),
                          stderr: String(decoding: stderr, as: UTF8.self))
        }.value
    }
}
