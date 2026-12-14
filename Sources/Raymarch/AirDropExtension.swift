import AppKit
import RaymarchCore

/// AirDrop through the system share sheet. airdrop:clipboard sends what is on the clipboard: copied files
/// as they are, a link as a link (it opens in Safari on the other device), text or an image as a new file.
/// airdrop:send sends the files selected in Finder, or copied files, or ones picked in an open panel.
/// airdrop:receive sets who can send to this Mac (Everyone, Contacts Only, No One), opens the AirDrop window,
/// and lists files received with AirDrop, newest first; the list updates while the panel is open.
@MainActor
final class AirDropExtension: NSObject, LauncherExtension, NSSharingServiceDelegate {
    static let id = "airdrop"
    private let host: ExtensionHost
    /// The share in progress, kept alive until AirDrop reports how it went.
    private var service: NSSharingService?
    private var problem = ""

    init(host: ExtensionHost) { self.host = host }

    var commands: [Command] {
        [Command(id: "clipboard", title: "clipboard") { [unowned self] in sendClipboard() },
         Command(id: "send", title: "send") { [unowned self] in sendFiles() },
         Command(id: "receive", title: "receive", keepsOpen: true) { [unowned self] in receive() }]
    }

    private func sendClipboard() {
        if let files = Outgoing.clipboardFiles() { share(files); return }
        if let link = Outgoing.clipboardLink() { share([link]); return }
        if let file = Outgoing.clipboardContentFile(folder: "raymarch-airdrop") { share(file); return }
        fail("The clipboard has nothing to send")
    }

    private func sendFiles() {
        if let files = Outgoing.finderSelection() ?? Outgoing.clipboardFiles() { share(files); return }
        PanelPrompt(host: host).file("Choose a file to send with AirDrop", "To send more than one, or a folder, select them in Finder first.",
                                     types: [], button: "AirDrop") { [unowned self] in share([$0]) }
    }

    private func share(_ items: [Any]) {
        guard let airdrop = NSSharingService(named: .sendViaAirDrop) else { fail("AirDrop is not available on this Mac"); return }
        guard airdrop.canPerform(withItems: items) else { fail("AirDrop can't send this"); return }
        airdrop.delegate = self
        service = airdrop
        // The AirDrop window belongs to the frontmost app, so come forward or it opens behind.
        NSApp.activate(ignoringOtherApps: true)
        airdrop.perform(withItems: items)
    }

    nonisolated func sharingService(_ sharingService: NSSharingService, didShareItems items: [Any]) {
        Task { @MainActor in service = nil }
    }

    nonisolated func sharingService(_ sharingService: NSSharingService, didFailToShareItems items: [Any], error: Error) {
        let message = error.localizedDescription
        Task { @MainActor in
            service = nil
            // Closing the AirDrop window is reported as a cancellation; that isn't worth a message.
            if (error as NSError).code != NSUserCancelledError { fail(message) }
        }
    }

    // MARK: Receiving

    private static let receiveModeName = "airdrop-receive"
    /// Received files, found by Spotlight; live while the receive panel is open.
    private var query: NSMetadataQuery?
    private var received: [URL] = []
    private var gathering = true
    private var switching: Discoverable?
    private var receiveProblem: String?

    /// The values sharingd keeps in DiscoverableMode.
    private enum Discoverable: String, CaseIterable {
        case everyone = "Everyone", contacts = "Contacts Only", off = "Off"
        var title: String {
            switch self {
            case .everyone: "Receive from Everyone"
            case .contacts: "Receive from Contacts Only"
            case .off: "Receive from No One"
            }
        }
        var symbol: String {
            switch self {
            case .everyone: "person.3"
            case .contacts: "person.crop.circle"
            case .off: "nosign"
            }
        }
    }

    private static var discoverable: Discoverable? {
        let app = "com.apple.sharingd" as CFString
        CFPreferencesAppSynchronize(app)
        guard let value = CFPreferencesCopyAppValue("DiscoverableMode" as CFString, app) as? String else { return nil }
        return Discoverable(rawValue: value)
    }

    private func receive() {
        receiveProblem = nil
        startQuery()
        host.present(receiveMode, "")
    }

    private func startQuery() {
        query?.stop()
        gathering = true
        let q = NSMetadataQuery()
        q.predicate = NSPredicate(fromMetadataQueryString: "kMDItemUserSharedReceivedTransport == \"*AirDrop*\"c")
        q.searchScopes = [NSMetadataQueryLocalComputerScope]
        q.sortDescriptors = [NSSortDescriptor(key: NSMetadataItemFSContentChangeDateKey, ascending: false)]
        let center = NotificationCenter.default
        for name in [Notification.Name.NSMetadataQueryDidFinishGathering, .NSMetadataQueryDidUpdate] {
            center.addObserver(self, selector: #selector(queryChanged), name: name, object: q)
        }
        query = q
        q.start()
    }

    @objc private func queryChanged(_ note: Notification) {
        guard let q = note.object as? NSMetadataQuery, q === query else { return }
        q.disableUpdates()
        received = (0..<min(q.resultCount, 100)).compactMap {
            ((q.result(at: $0) as? NSMetadataItem)?.value(forAttribute: NSMetadataItemPathKey) as? String).map(URL.init(fileURLWithPath:))
        }.filter { FileManager.default.fileExists(atPath: $0.path) }
        q.enableUpdates()
        gathering = false
        host.refresh(Self.receiveModeName)
    }

    private func stopQuery() {
        guard let q = query else { return }
        q.stop()
        NotificationCenter.default.removeObserver(self, name: nil, object: q)
        query = nil
    }

    /// Writes the mode sharingd reads and restarts it, the way the AirDrop menu in Control Center would set it.
    private func setDiscoverable(_ mode: Discoverable) {
        guard switching == nil else { return }
        switching = mode
        receiveProblem = nil
        host.refresh(Self.receiveModeName)
        Task {
            let wrote = await Subprocess.run("/usr/bin/defaults", ["write", "com.apple.sharingd", "DiscoverableMode", "-string", mode.rawValue])
            if wrote.ok { _ = await Subprocess.run("/usr/bin/killall", ["sharingd"]) }
            else { receiveProblem = "Couldn't set AirDrop to \(mode.rawValue)" }
            switching = nil
            host.refresh(Self.receiveModeName)
        }
    }

    private var receiveMode: PanelMode {
        PanelMode(name: Self.receiveModeName, placeholder: "airdrop inbox") { [unowned self] q in
            let text = q.trimmingCharacters(in: .whitespaces)
            var rows: [PanelItem] = []
            if let receiveProblem {
                rows.append(PanelItem(title: receiveProblem, iconPath: nil, symbol: "xmark.octagon", keepsOpen: true) {})
            }
            let current = Self.discoverable
            let modes = Discoverable.allCases.map { mode -> PanelItem in
                if switching == mode {
                    return PanelItem(title: mode.title, iconPath: nil, kind: ItemKind(label: "Setting", standalone: true),
                                     keepsOpen: true, busy: true) {}
                }
                return PanelItem(title: mode.title, iconPath: nil, symbol: current == mode ? "checkmark.circle" : mode.symbol,
                                 kind: ItemKind(label: current == mode ? "Current" : "Set", standalone: true),
                                 keepsOpen: true) { [unowned self] in setDiscoverable(mode) }
            }
            let window = PanelItem(title: "Open AirDrop Window", iconPath: Self.airdropApp, kind: ItemKind(label: "Finder"),
                                   restoresFocus: false) {
                NSWorkspace.shared.open(URL(fileURLWithPath: Self.airdropApp))
            }
            let files = received.map { url in
                PanelItem(title: url.lastPathComponent, iconPath: url.path, kind: ItemKind(label: "Show in Finder"),
                          restoresFocus: false, opensFile: true) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            }
            if text.isEmpty {
                rows += modes + [window]
                if gathering { rows.append(PanelItem(title: "Finding received files…", iconPath: nil, keepsOpen: true, busy: true) {}) }
                else if files.isEmpty { rows.append(PanelItem(title: "No files received with AirDrop", iconPath: nil, symbol: "tray", keepsOpen: true) {}) }
                else { rows += files }
                return PanelResults(rows)
            }
            return PanelResults(rows + Fuzzy.rank(text, modes + [window] + files, limit: .max, name: \.title))
        } onClose: { [unowned self] in
            stopQuery()
            host.root("")
        }
    }

    private static let airdropApp = "/System/Library/CoreServices/Finder.app/Contents/Applications/AirDrop.app"

    private func fail(_ message: String) {
        problem = message
        host.present(PanelMode(name: "airdrop", placeholder: "airdrop") { [unowned self] _ in
            PanelResults([PanelItem(title: problem, iconPath: nil, symbol: "xmark.octagon", keepsOpen: true) {}])
        } onClose: { [unowned self] in
            host.root("")
        }, "")
    }
}
