import AppKit
import CryptoKit
import RaymarchCore
import UniformTypeIdentifiers
import os

/// The root launcher and the dedicated file picker share one on-disk filename index.
@MainActor
final class FilesExtension: LauncherExtension {
    static let id = "files"
    private let host: ExtensionHost
    private let cacheDirectory: URL
    private var policy: FilenameIndex.Policy?
    private var index: FilenameIndex?
    private var watcher: DirectoryWatcher?
    private var poll: Timer?
    private var ready = false
    private var maxResults = 8
    private var minLength = 2

    /// The last answer and the text it was for.
    private var answered = ""
    private var hits: [FileSearch.Hit] = []
    /// The text the newest query is for.
    private var asked = ""
    private var requestID = 0
    private var dedicated = false
    nonisolated static let modeName = "file-search"
    private let generation = OSAllocatedUnfairLock(initialState: 0)
    /// File icons by type, so a folder of PDFs loads one icon.
    private var icons: [String: NSImage] = [:]
    private let home = NSHomeDirectory()
    /// Opens a file some other way, e.g. a PDF in the pdf extension's app; false leaves it to the default app.
    private let opener: (String) -> Bool

    init(host: ExtensionHost, cacheDirectory: URL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("dev.raymarch.Raymarch/files-v1"), opener: @escaping (String) -> Bool = { _ in false }) {
        self.cacheDirectory = cacheDirectory
        self.host = host
        self.opener = opener
    }

    func apply(_ s: ExtensionSettings) throws {
        let roots = try s.strings("paths").map {
            URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath).standardizedFileURL.path
        }
        let policy = FilenameIndex.Policy(roots: Array(Set(roots)).sorted(), excluded: try s.strings("exclude").sorted())
        maxResults = max(1, try s.int("max_results"))
        minLength = max(1, try s.int("min_length"))
        panelDidClose()
        guard self.policy != policy else { return }
        disable()
        self.policy = policy
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let signature = SHA256.hash(data: try encoder.encode(policy)).map { String(format: "%02x", $0) }.joined()
        let cache = cacheDirectory.appendingPathComponent(signature + ".sqlite")
        let index = FilenameIndex(policy: policy, url: cache) { [weak self] complete in
            DispatchQueue.main.async {
                guard let self, self.policy == policy else { return }
                self.ready = self.ready || complete
                self.asked = ""
                self.host.refresh(self.dedicated ? Self.modeName : "apps")
            }
        }
        self.index = index
        let excluded = Set(policy.excluded)
        watcher = DirectoryWatcher(paths: policy.roots, fileEvents: true) { [weak index] paths, lost in
            if lost { index?.update(policy.roots, recursive: true); return }
            let directories = Set(paths.filter { !FileSearch.isNoise($0, excluded: excluded) }.map {
                ($0 as NSString).deletingLastPathComponent
            })
            if !directories.isEmpty { index?.update(Array(directories), recursive: false) }
        }
        if watcher == nil {
            // Some volumes do not provide change notifications.
            poll = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak index] _ in
                index?.update(policy.roots, recursive: true)
            }
        }
        index.start()
    }

    func disable() {
        poll?.invalidate()
        poll = nil
        watcher = nil
        index?.stop()
        index = nil
        policy = nil
        ready = false
        panelDidClose()
    }

    func panelDidClose() {
        requestID += 1
        let id = requestID
        generation.withLock { $0 = id }
        asked = ""
        answered = ""
        hits = []
    }

    private lazy var searchIcon = NSWorkspace.shared.icon(for: UTType(filenameExtension: "savedSearch") ?? .folder)

    var commands: [Command] {
        [Command(id: "search_files", title: "Search Files", keepsOpen: true, defaultSymbol: "magnifyingglass",
                 image: searchIcon) { [unowned self] in
            host.present(fileMode, "")
        }]
    }

    var fileMode: PanelMode {
        PanelMode(name: Self.modeName, placeholder: "Search files and folders by name…") { [unowned self] query in
            let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
            let found = results(for: text, filesOnly: true)
            if !found.isEmpty {
                return PanelResults(count: found.count, selectionIDs: found.map(\.path)) { [unowned self] in item(found[$0]) }
            }
            let message: String
            if text.isEmpty { message = "Type a file or folder name" }
            else if !ready { message = "Indexing files…" }
            else if answered != text { message = "Searching files…" }
            else { message = "No matching files" }
            return PanelResults([PanelItem(title: message, iconPath: nil, keepsOpen: true) {}])
        } onClose: { [unowned self] in host.root("") } onLeave: { [unowned self] in panelDidClose() }
    }

    func trail(for query: String) -> [PanelItem] {
        results(for: query.trimmingCharacters(in: .whitespacesAndNewlines), filesOnly: false).map(item)
    }

    private func results(for text: String, filesOnly: Bool) -> [FileSearch.Hit] {
        guard text.count >= (filesOnly ? 1 : minLength), let index else {
            if !asked.isEmpty { panelDidClose() }
            return []
        }
        if text != asked || dedicated != filesOnly {
            asked = text
            dedicated = filesOnly
            requestID += 1
            let id = requestID, generation = generation
            generation.withLock { $0 = id }
            index.search(text, limit: maxResults, cancelled: { generation.withLock { $0 != id } }) { [weak self] found in
                DispatchQueue.main.async {
                    guard let self, self.requestID == id else { return }
                    self.answered = text
                    self.hits = found
                    self.host.refresh(filesOnly ? Self.modeName : "apps")
                }
            }
        }
        return text == answered ? hits : hits.filter { FileSearch.matches($0.name, text) }
    }

    private func item(_ hit: FileSearch.Hit) -> PanelItem {
        let url = URL(fileURLWithPath: hit.path)
        return PanelItem(title: hit.name, iconPath: nil, image: icon(hit.path, folder: hit.isDirectory),
                        kind: ItemKind(label: FileSearch.folder(of: hit.path, home: home), standalone: true),
                        restoresFocus: false, openInApp: ("Reveal in Finder", {
                            NSWorkspace.shared.activateFileViewerSelecting([url])
                        })) { [opener] in
            if !opener(hit.path) { NSWorkspace.shared.open(url) }
        }
    }

    private func icon(_ path: String, folder: Bool) -> NSImage {
        let ext = (path as NSString).pathExtension.lowercased()
        let key = folder ? "/folder" : ext
        if let hit = icons[key] { return hit }
        let type = folder ? UTType.folder : (UTType(filenameExtension: ext) ?? .data)
        let made = NSWorkspace.shared.icon(for: type)
        icons[key] = made
        return made
    }
}
