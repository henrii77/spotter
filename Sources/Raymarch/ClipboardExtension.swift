import AppKit
import RaymarchCore

/// Clipboard history: copied text is remembered while enabled; clipboard:history browses it, and
/// choosing an entry copies it again (and pastes it, with paste = true; then the copy keybind, ⌘C, only copies). clipboard:typewrite types the
/// clipboard key by key, for fields that refuse a paste.
@MainActor
final class ClipboardExtension: LauncherExtension {
    static let id = "clipboard"
    private let host: ExtensionHost
    let monitor = ClipboardMonitor()
    private var paste = true
    private var placeholder = ""
    private var typewriteDelay = 8
    private var typing: Task<Void, Never>?
    /// Escape, taken from every app while the typing goes on; it stops the typing.
    private var escape: HotKey?

    init(host: ExtensionHost) {
        self.host = host
        monitor.onThumbnail = { host.refresh("clipboard") }
    }

    func apply(_ s: ExtensionSettings) throws {
        let settings = try ClipboardSettings(s)
        paste = settings.paste
        placeholder = settings.placeholder
        typewriteDelay = settings.typewriteDelay
        monitor.apply(settings)
    }

    func disable() { stopTyping(); monitor.apply(nil) }

    var commands: [Command] {
        [Command(id: "history", title: "history", keepsOpen: true) { [unowned self] in
            host.present(mode, "")
            monitor.retryPersistenceIfNeeded()
            host.refresh(mode.name)
         },
         Command(id: "typewrite", title: "typewrite") { [unowned self] in typewrite() }]
    }

    private func stopTyping() {
        typing?.cancel()
        typing = nil
        escape = nil
    }

    /// Types the clipboard's text into the frontmost app as key presses. While it types, Escape or a second run stops it.
    private func typewrite() {
        if typing != nil { stopTyping(); return }
        let strokes = Typewrite.strokes(NSPasteboard.general.string(forType: .string) ?? "")
        guard !strokes.isEmpty else { return }
        guard PermissionSession.shared.accessibility() else {
            NSLog("raymarch: grant Accessibility permission to typewrite the clipboard")
            return
        }
        let delay = typewriteDelay
        escape = HotKey(combo: KeyCombo(keyCode: 53, modifiers: [])) { [weak self] in self?.stopTyping() }
        typing = Task { [weak self] in
            // From a hotkey the keys are still held, and held modifiers would turn the text into shortcuts.
            if await HotKey.keysReleased(within: 3) { try? await Task.sleep(for: .milliseconds(50)) }
            let src = CGEventSource(stateID: .combinedSessionState)
            for stroke in strokes {
                if Task.isCancelled { return }
                for down in [true, false] {
                    let e: CGEvent?
                    switch stroke {
                    case .key(let code): e = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: down)
                    case .text(let s):
                        e = CGEvent(keyboardEventSource: src, virtualKey: 0, keyDown: down)
                        let units = Array(s.utf16)
                        e?.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
                    }
                    e?.flags = []
                    e?.post(tap: .cghidEventTap)
                }
                try? await Task.sleep(for: .milliseconds(delay))
            }
            if !Task.isCancelled { self?.stopTyping() }
        }
    }

    /// Entries beside a detail pane: the text, or the image, above where and when it was copied.
    var mode: PanelMode {
        PanelMode(name: "clipboard", placeholder: placeholder, search: { [unowned self] q in
            let found = monitor.history.search(q, limit: .max)
            let points = (host.iconPoints)()
            return PanelResults(count: found.count) { [unowned self] i in
                let entry = found[i]
                let thumb = entry.image.flatMap { monitor.thumbnail($0, points: points) }
                return PanelItem(title: entry.preview, iconPath: nil, symbol: thumb != nil ? nil : entry.image == nil ? "doc.text" : "photo", image: thumb,
                                 requiresPasteAccess: paste, detail: { [unowned self] in detail(entry) },
                                 copy: paste ? ("Copy", { [unowned self] in monitor.copy(entry) }) : nil,
                                 launchTitle: paste ? "Paste" : "Copy") { [unowned self] in
                    monitor.copy(entry)
                    if paste { host.paste() }
                }
            }
        }, onClose: { [unowned self] in
            host.root("")
        }, showsDetail: true)
    }

    private static let copiedFormat: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short
        f.doesRelativeDateFormatting = true
        return f
    }()

    private func detail(_ entry: ClipEntry) -> PanelDetail {
        let preview: PanelDetail.Preview = entry.image.map { .image(monitor.imageURL($0), decrypt: monitor.imageDecryptor()) } ?? .text(entry.text)
        var info = entry.information
        info.append(("Copied", Self.copiedFormat.string(from: entry.date), nil))
        return PanelDetail(id: entry.identity + "\u{1}" + entry.date.description, preview: preview, information: info)
    }
}
