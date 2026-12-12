import AppKit
import ApplicationServices

/// Reads the text selected in the frontmost app.
@MainActor
enum SelectedText {
    /// Asks Accessibility first; when the app doesn't expose its selection and `allowCopy` is set,
    /// sends cmd+c and restores the pasteboard afterwards.
    static func read(allowCopy: Bool) -> String? {
        guard PermissionSession.shared.accessibility() else { return nil }
        if let s = viaAccessibility(), !s.isEmpty { return s }
        return allowCopy ? viaCopy() : nil
    }

    /// A selection short and single-line enough to be a search query.
    static func word(allowCopy: Bool) -> String {
        guard let s = read(allowCopy: allowCopy)?.trimmingCharacters(in: .whitespacesAndNewlines),
              s.count <= 100, !s.contains(where: \.isNewline) else { return "" }
        return s
    }

    private static func viaAccessibility() -> String? {
        let system = AXUIElementCreateSystemWide()
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let focused, CFGetTypeID(focused) == AXUIElementGetTypeID() else { return nil }
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(focused as! AXUIElement, kAXSelectedTextAttribute as CFString, &value) == .success
        else { return nil }
        return value as? String
    }

    private static func viaCopy() -> String? {
        let pb = NSPasteboard.general
        let saved: [NSPasteboardItem] = (pb.pasteboardItems ?? []).map { item in
            let copy = NSPasteboardItem()
            for t in item.types { if let d = item.data(forType: t) { copy.setData(d, forType: t) } }
            return copy
        }
        let before = pb.changeCount
        let src = CGEventSource(stateID: .combinedSessionState)
        for down in [true, false] {
            let e = CGEvent(keyboardEventSource: src, virtualKey: 8, keyDown: down) // 'c'
            e?.flags = .maskCommand
            e?.post(tap: .cghidEventTap)
        }
        let deadline = Date().addingTimeInterval(0.25)
        while pb.changeCount == before && Date() < deadline { usleep(10_000) }
        guard pb.changeCount != before else { return nil }
        let text = pb.string(forType: .string)
        pb.clearContents()
        if !saved.isEmpty { pb.writeObjects(saved) }
        return text
    }
}
