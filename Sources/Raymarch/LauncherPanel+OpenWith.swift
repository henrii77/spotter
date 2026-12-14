import AppKit
import RaymarchCore
import UniformTypeIdentifiers

extension LauncherPanel {
    static let openWithKey = KeyCombo(keyCode: KeyCombo.keyCodes["o"]!, modifiers: .command)

    func chooseApplication(for file: URL) {
        let previous = mode, previousQuery = query
        let workspace = NSWorkspace.shared
        let preferred = workspace.urlForApplication(toOpen: file)
        var apps = Set(workspace.urlsForApplications(toOpen: file))
        if let preferred { apps.insert(preferred) }
        let items = apps.map { app in
            let name = (FileManager.default.displayName(atPath: app.path) as NSString).deletingPathExtension
            return PanelItem(title: name, iconPath: app.path, sourceLabel: app == preferred ? "Default" : "",
                             restoresFocus: false, opensFile: true, launchTitle: "Open With") {
                Self.open(file, with: app)
            }
        }.sorted {
            if $0.sourceLabel != $1.sourceLabel { return !$0.sourceLabel.isEmpty }
            return $0.title.localizedStandardCompare($1.title) == .orderedAscending
        }
        let other = PanelItem(title: "Choose Another Application…", iconPath: nil, symbol: "folder",
                              restoresFocus: false) {
            let picker = NSOpenPanel()
            picker.title = "Open " + file.lastPathComponent + " With"
            picker.prompt = "Open With"
            picker.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
            picker.allowedContentTypes = [.applicationBundle]
            if picker.runModal() == .OK, let app = picker.url { Self.open(file, with: app) }
        }
        present(PanelMode(name: "open-with", placeholder: "Open " + file.lastPathComponent + " with…") { query in
            PanelResults(items.filter { query.isEmpty || $0.title.localizedCaseInsensitiveContains(query) } + [other])
        } onClose: { [unowned self] in present(previous, query: previousQuery, selectQuery: false) })
    }

    private static func open(_ file: URL, with app: URL) {
        NSWorkspace.shared.open([file], withApplicationAt: app, configuration: .init()) { _, error in
            if let error { DispatchQueue.main.async { NSAlert(error: error).runModal() } }
        }
    }
}
