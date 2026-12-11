import AppKit
import CoreServices
import RaymarchCore
import UniformTypeIdentifiers
import os

/// Files from the Spotlight index, listed after apps and commands as you type. Each keystroke starts a
/// query on a background queue and stops the one before it; until the new answer arrives, the last
/// answer stays on screen, narrowed to what still matches, so the list never empties and refills.
@MainActor
final class FilesExtension: LauncherExtension {
    static let id = "files"
    private let host: ExtensionHost
    private var scopes: [String] = []
    private var excluded: Set<String> = []
    private var maxResults = 8
    private var minLength = 2

    /// The last answer and the text it was for.
    private var answered = ""
    private var hits: [FileSearch.Hit] = []
    /// The text the newest query is for.
    private var asked = ""
    private var requestID = 0
    private var dedicated = false
    static let modeName = "file-search"
    private let runner = Runner()
    /// File icons by type, so a folder of PDFs loads one icon.
    private var icons: [String: NSImage] = [:]
    private let home = NSHomeDirectory()
    /// Opens a file some other way, e.g. a PDF in the pdf extension's app; false leaves it to the default app.
    private let opener: (String) -> Bool

    init(host: ExtensionHost, opener: @escaping (String) -> Bool = { _ in false }) {
        self.host = host
        self.opener = opener
    }

    func apply(_ s: ExtensionSettings) throws {
        panelDidClose()
        scopes = try s.strings("paths").map { ($0 as NSString).expandingTildeInPath }
        excluded = Set(try s.strings("exclude"))
        maxResults = max(1, try s.int("max_results"))
        minLength = max(1, try s.int("min_length"))
    }

    func disable() { panelDidClose() }

    func panelDidClose() {
        runner.cancel()
        requestID += 1
        asked = ""
        answered = ""
        hits = []
    }

    var commands: [Command] {
        [Command(id: "search_files", title: "Search Files", keepsOpen: true, defaultSymbol: "folder.badge.magnifyingglass") { [unowned self] in
            host.present(fileMode, "")
        }]
    }

    private var fileMode: PanelMode {
        PanelMode(name: Self.modeName, placeholder: "Search files and folders by name…") { [unowned self] query in
            let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
            let found = results(for: text, filesOnly: true)
            if !found.isEmpty {
                return PanelResults(count: found.count, selectionIDs: found.map(\.path)) { [unowned self] in item(found[$0]) }
            }
            let message: String
            if text.isEmpty { message = "Type a file or folder name" }
            else if answered != text { message = "Searching files…" }
            else { message = "No matching files" }
            return PanelResults([PanelItem(title: message, iconPath: nil, keepsOpen: true) {}])
        } onClose: { [unowned self] in host.root("") } onLeave: { [unowned self] in panelDidClose() }
    }

    func trail(for query: String) -> [PanelItem] {
        results(for: query.trimmingCharacters(in: .whitespacesAndNewlines), filesOnly: false).map(item)
    }

    private func results(for text: String, filesOnly: Bool) -> [FileSearch.Hit] {
        guard text.count >= (filesOnly ? 1 : minLength), let spotlight = FileSearch.query(for: text) else {
            if !asked.isEmpty { panelDidClose() }
            return []
        }
        if text != asked || dedicated != filesOnly {
            dedicated = filesOnly
            asked = text
            requestID += 1
            let id = requestID, excluded = excluded, limit = maxResults
            let scopes = scopes
            runner.run(spotlight, scopes: scopes) { [weak self] found, cancelled in
                guard let self else { return }
                @Sendable func publish(_ matches: [FileSearch.Hit]) {
                    let top = Array(FileSearch.rank(matches, for: text).prefix(limit))
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.requestID == id else { return }
                        self.answered = text
                        self.hits = top
                        self.host.refresh(filesOnly ? Self.modeName : "apps")
                    }
                }
                var kept = found.filter { !FileSearch.isNoise($0.path, excluded: excluded) }
                if filesOnly && kept.isEmpty && !cancelled() {
                    kept = FileSearch.scan(for: text, scopes: scopes, excluded: excluded, limit: 300,
                                           onProgress: publish, cancelled: cancelled)
                }
                if !cancelled() { publish(kept) }
            }
        }
        return text == answered ? hits : hits.filter { FileSearch.matches($0.name, text) }
    }

    private func item(_ hit: FileSearch.Hit) -> PanelItem {
        let url = URL(fileURLWithPath: hit.path)
        return PanelItem(title: hit.name, iconPath: nil, image: icon(hit.path),
                        kind: ItemKind(label: FileSearch.folder(of: hit.path, home: home), standalone: true),
                        restoresFocus: false, openInApp: ("Reveal in Finder", {
                            NSWorkspace.shared.activateFileViewerSelecting([url])
                        })) { [opener] in
            if !opener(hit.path) { NSWorkspace.shared.open(url) }
        }
    }

    private func icon(_ path: String) -> NSImage {
        let ext = (path as NSString).pathExtension.lowercased()
        var isDir: ObjCBool = false
        let folder = FileManager.default.fileExists(atPath: path, isDirectory: &isDir) && isDir.boolValue
        let key = folder ? "/folder" : ext
        if let hit = icons[key] { return hit }
        let type = folder ? UTType.folder : (UTType(filenameExtension: ext) ?? .data)
        let made = NSWorkspace.shared.icon(for: type)
        icons[key] = made
        return made
    }
}

/// Runs one Spotlight query at a time on its own queue; starting another stops the one running.
private final class Runner: @unchecked Sendable {
    private let queue = DispatchQueue(label: "raymarch.files", qos: .userInitiated)
    private let state = OSAllocatedUnfairLock<(generation: Int, running: MDQuery?)>(uncheckedState: (0, nil))
    /// How many results Spotlight is asked for, before noise is dropped and the rest ranked.
    private let fetch = 300

    func cancel() {
        state.withLockUnchecked { s in
            s.generation += 1
            if let q = s.running { MDQueryStop(q) }
        }
    }

    func run(_ spotlight: String, scopes: [String], done: @escaping @Sendable ([FileSearch.Hit], () -> Bool) -> Void) {
        let generation = state.withLockUnchecked { s -> Int in
            s.generation += 1
            if let q = s.running { MDQueryStop(q) }
            return s.generation
        }
        queue.async { [self] in
            // A newer query was asked for while this one waited: skip it.
            let cancelled = { self.state.withLockUnchecked { $0.generation != generation } }
            guard !cancelled() else { return }
            guard let q = MDQueryCreate(kCFAllocatorDefault, spotlight as CFString, nil, nil) else {
                done([], cancelled)
                return
            }
            MDQuerySetSearchScope(q, scopes as CFArray, 0)
            MDQuerySetMaxCount(q, fetch)
            state.withLockUnchecked { $0.running = q }
            MDQueryExecute(q, CFOptionFlags(kMDQuerySynchronous.rawValue))
            let current = state.withLockUnchecked { s -> Bool in
                if s.running === q { s.running = nil }
                return s.generation == generation
            }
            guard current else { return }
            var hits: [FileSearch.Hit] = []
            let n = MDQueryGetResultCount(q)
            hits.reserveCapacity(n)
            for i in 0..<n {
                guard let raw = MDQueryGetResultAtIndex(q, i) else { continue }
                let item = unsafeBitCast(raw, to: MDItem.self)
                guard let path = MDItemCopyAttribute(item, kMDItemPath) as? String else { continue }
                hits.append(FileSearch.Hit(path: path, lastUsed: MDItemCopyAttribute(item, kMDItemLastUsedDate) as? Date,
                                           modified: MDItemCopyAttribute(item, kMDItemContentModificationDate) as? Date))
            }
            done(hits, cancelled)
        }
    }
}
