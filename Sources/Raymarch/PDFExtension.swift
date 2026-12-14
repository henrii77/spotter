import AppKit
import RaymarchCore

/// pdf:open lists the PDFs under the configured folders, newest first, and opens the chosen one in the
/// configured app. The files extension opens PDFs from the root search through this too.
@MainActor
final class PDFExtension: LauncherExtension {
    static let id = "pdf"
    private static let modeName = "pdf"
    private let host: ExtensionHost
    private var folders: [String] = []
    private var application: URL?
    private var placeholder = ""
    private var docs: [PDFs.Doc] = []
    private var loaded = false
    /// Counts listings, so an old one that ends late is dropped.
    private var listing = 0
    private var active = false
    private let home = NSHomeDirectory()

    init(host: ExtensionHost) { self.host = host }

    func apply(_ s: ExtensionSettings) throws {
        let paths = try s.strings("paths").map { ($0 as NSString).expandingTildeInPath }
        if paths != folders { docs = []; loaded = false; listing += 1 }
        folders = paths
        application = Self.applicationURL(try s.string("app"))
        placeholder = try s.string("placeholder")
        active = true
    }

    func disable() { active = false }

    var commands: [Command] {
        [Command(id: "open", title: "open") { [unowned self] in
            load()
            host.present(mode, "")
        }]
    }

    /// Resolve the configured name or path on settings changes, off the launch path.
    static func applicationURL(_ name: String) -> URL? {
        guard !name.isEmpty else { return nil }
        let path = (name as NSString).expandingTildeInPath
        if path.hasPrefix("/") { return URL(fileURLWithPath: path, isDirectory: true) }
        // The setting accepts app names like "Preview", not just bundle identifiers.
        guard let resolved = NSWorkspace.shared.fullPath(forApplication: name) else { return nil }
        return URL(fileURLWithPath: resolved, isDirectory: true)
    }

    /// Return false for files the caller should handle itself.
    func open(_ path: String) -> Bool {
        guard active, PDFs.isPDF(path) else { return false }
        let url = URL(fileURLWithPath: path, isDirectory: false)
        guard let application else { FilesExtension.openDefault(url); return true }
        NSWorkspace.shared.open([url], withApplicationAt: application, configuration: .init()) { _, error in
            if error != nil { DispatchQueue.main.async { FilesExtension.openDefault(url) } }
        }
        return true
    }

    /// Lists the folders off the main thread; the last list stays on screen until the new one is ready.
    private func load() {
        listing += 1
        let folders = folders, generation = listing
        Task.detached(priority: .userInitiated) {
            let found = PDFs.list(in: folders)
            await MainActor.run { [weak self] in
                guard let self, self.listing == generation else { return }
                // The first listing always redraws: an empty one must replace the "Listing PDFs…" row too.
                let first = !self.loaded
                self.loaded = true
                if first || found != self.docs {
                    self.docs = found
                    self.host.refresh(Self.modeName)
                }
            }
        }
    }

    private var mode: PanelMode {
        PanelMode(name: Self.modeName, placeholder: placeholder) { [unowned self] q in
            if !loaded {
                return PanelResults([PanelItem(title: "Listing PDFs…", iconPath: nil, keepsOpen: true, busy: true) {}])
            }
            if docs.isEmpty {
                let places = folders.map { FileSearch.folder(of: $0 + "/x", home: home) }.joined(separator: ", ")
                return PanelResults([PanelItem(title: "No PDFs in \(places)", iconPath: nil, keepsOpen: true) {}])
            }
            let shown = PDFs.search(docs, q)
            return PanelResults(count: shown.count) { [unowned self] i in
                let doc = shown[i]
                var row = PanelItem(title: doc.name, iconPath: doc.path,
                                 kind: ItemKind(label: FileSearch.folder(of: doc.path, home: home), standalone: true),
                                 restoresFocus: false) { [unowned self] in _ = open(doc.path) }
                row.addFileActions(for: URL(fileURLWithPath: doc.path, isDirectory: false))
                return row
            }
        } onClose: { [unowned self] in
            host.root("")
        }
    }
}
