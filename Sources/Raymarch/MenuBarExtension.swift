import AppKit
@preconcurrency import ApplicationServices
import RaymarchCore

/// menu_bar:search lists every menu item of the app in front, each with its menus and its shortcut,
/// and chooses the one picked, as a click on it would. Reads the menus through Accessibility.
@MainActor
final class MenuBarExtension: LauncherExtension {
    static let id = "menu_bar"
    private static let modeName = "menu-bar"
    private let host: ExtensionHost
    private var appleMenu = false
    private var listDisabled = false
    private var placeholder = ""
    private let me = ProcessInfo.processInfo.processIdentifier
    /// The last app that came to the front other than Raymarch: the open launcher is in front itself.
    private var lastApp: NSRunningApplication?
    private var observer: NSObjectProtocol?
    /// The app whose menus are listed.
    private var target: NSRunningApplication?
    private var index: MenuItems.Index?
    /// The menu item of each entry of the index.
    private var elements: [AXUIElement] = []
    /// Shown in place of the list, e.g. when permission is missing.
    private var message: String?
    /// Counts readings, so an old one that ends late is dropped.
    private var reading = 0

    init(host: ExtensionHost) {
        self.host = host
        let me = me
        let front = NSWorkspace.shared.frontmostApplication
        if front?.processIdentifier != me { lastApp = front }
        observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  app.processIdentifier != me else { return }
            MainActor.assumeIsolated { self?.lastApp = app }
        }
    }

    func apply(_ s: ExtensionSettings) throws {
        appleMenu = try s.bool("apple_menu")
        listDisabled = try s.bool("disabled")
        placeholder = try s.string("placeholder")
    }

    func disable() {
        reading += 1
        index = nil
        elements = []
    }

    var commands: [Command] {
        [Command(id: "search", title: "search", withText: { [unowned self] in
            read()
            host.show(mode, $0)
        }) { [unowned self] in
            read()
            host.present(mode, "")
        }]
    }

    /// Reads the menus of the app in front, off the main thread: a big app has thousands of items.
    private func read() {
        reading += 1
        let generation = reading
        index = nil
        elements = []
        message = nil
        let front = NSWorkspace.shared.frontmostApplication
        target = front.flatMap { $0.processIdentifier != me ? $0 : nil } ?? lastApp
        guard let target, !target.isTerminated else { message = "No app is in front"; return }
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        guard AXIsProcessTrustedWithOptions(options) else {
            message = "Give Spotter Accessibility permission to read menus"
            return
        }
        let pid = target.processIdentifier, apple = appleMenu, disabled = listDisabled
        DispatchQueue.global(qos: .userInitiated).async {
            let found = MenuReader.read(pid: pid, appleMenu: apple, disabled: disabled)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard self.reading == generation else { return }
                    self.index = MenuItems.Index(found.map(\.entry))
                    self.elements = found.map(\.element)
                    self.host.refresh(Self.modeName)
                }
            }
        }
    }

    private var mode: PanelMode {
        let name = target?.localizedName ?? ""
        let text = placeholder.replacingOccurrences(of: "{app}", with: name).trimmingCharacters(in: .whitespaces)
        return PanelMode(name: Self.modeName, placeholder: text, search: { [unowned self] q in
            if let message { return note(message, symbol: "exclamationmark.triangle") }
            guard let index, let target else { return note("Reading menus…", busy: true) }
            if index.entries.isEmpty { return note("\(name) has no menus to read", symbol: "menubar.rectangle") }
            let found = index.search(q), elements = elements
            let icon = target.bundleURL?.path
            return PanelResults(count: found.count) { [unowned self] i in
                let entry = index.entries[found[i]], element = elements[found[i]]
                return PanelItem(title: entry.title, iconPath: icon, symbol: "menubar.rectangle",
                                 kind: ItemKind(label: entry.location),
                                 shortcut: entry.shortcut.isEmpty ? nil : entry.shortcut,
                                 restoresFocus: false) { [unowned self] in press(element, in: target) }
            }
        }, onClose: { [unowned self] in host.root("") })
    }

    private func note(_ text: String, symbol: String? = nil, busy: Bool = false) -> PanelResults {
        PanelResults([PanelItem(title: text, iconPath: nil, symbol: symbol, keepsOpen: true, busy: busy) {}])
    }

    /// Brings the app back to the front, then presses the item: an item such as Paste acts on the
    /// window that has the keyboard, so the app must have it first.
    private func press(_ element: AXUIElement, in app: NSRunningApplication) {
        guard !app.isTerminated else { return }
        let pid = app.processIdentifier
        app.activate(options: [])
        let ax = AXUIElementCreateApplication(pid)
        AXUIElementSetAttributeValue(ax, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        var window: CFTypeRef?
        if AXUIElementCopyAttributeValue(ax, kAXFocusedWindowAttribute as CFString, &window) == .success,
           let window, CFGetTypeID(window) == AXUIElementGetTypeID() {
            AXUIElementSetAttributeValue(window as! AXUIElement, kAXMainAttribute as CFString, kCFBooleanTrue)
        }
        whenFront(pid, tries: 30) {
            // Off the main thread: an item that opens a dialog answers only when the dialog closes.
            DispatchQueue.global(qos: .userInitiated).async {
                let result = AXUIElementPerformAction(element, kAXPressAction as CFString)
                if result != .success && result != .cannotComplete {
                    NSLog("raymarch: menu item was not pressed: \(result.rawValue)")
                }
            }
        }
    }

    /// Runs the closure once the app is in front, or after 0.6 s whether it is or not.
    private func whenFront(_ pid: pid_t, tries: Int, then: @escaping @MainActor @Sendable () -> Void) {
        if tries == 0 || NSWorkspace.shared.frontmostApplication?.processIdentifier == pid {
            // A moment more, for the app's window to take the keyboard.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: then)
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { [weak self] in
                MainActor.assumeIsolated { self?.whenFront(pid, tries: tries - 1, then: then) }
            }
        }
    }
}

/// Walks an app's menu bar through Accessibility. Called off the main thread.
enum MenuReader {
    struct Found {
        let entry: MenuItems.Entry
        let element: AXUIElement
    }

    private static let attributes = [
        kAXTitleAttribute, kAXEnabledAttribute, kAXChildrenAttribute, kAXMenuItemCmdCharAttribute,
        kAXMenuItemCmdModifiersAttribute, kAXMenuItemCmdGlyphAttribute, kAXMenuItemCmdVirtualKeyAttribute,
    ] as CFArray
    private static let maxDepth = 6, maxItems = 5000

    /// Every item that can be chosen, in menu order; submenus are walked and not listed themselves.
    /// Stops after 4 seconds with what it has, for an app that answers slowly.
    static func read(pid: pid_t, appleMenu: Bool, disabled: Bool) -> [Found] {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 2)
        var bar: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXMenuBarAttribute as CFString, &bar) == .success,
              let bar, CFGetTypeID(bar) == AXUIElementGetTypeID() else { return [] }
        var out: [Found] = []
        let deadline = Date().addingTimeInterval(4)

        func walk(_ element: AXUIElement, _ path: [String], top: Int?) {
            guard out.count < maxItems, Date() < deadline else { return }
            var values: CFArray?
            guard AXUIElementCopyMultipleAttributeValues(element, attributes, AXCopyMultipleAttributeOptions(rawValue: 0), &values) == .success,
                  let v = (values as NSArray?) as? [AnyObject], v.count == 7 else { return }
            let title = (v[0] as? String)?.trimmingCharacters(in: .whitespaces) ?? ""
            // The Apple menu is the first one.
            if top == 0, !appleMenu, title == "Apple" { return }
            let enabled = (v[1] as? NSNumber)?.boolValue ?? true
            guard !title.isEmpty, enabled || disabled else { return }
            let menus = children(v[2])
            if menus.isEmpty {
                guard top == nil else { return }
                let keys = MenuItems.shortcut(char: v[3] as? String, modifiers: (v[4] as? NSNumber)?.intValue,
                                              glyph: (v[5] as? NSNumber)?.intValue, virtualKey: (v[6] as? NSNumber)?.intValue)
                out.append(Found(entry: MenuItems.Entry(title: title, path: path, shortcut: keys), element: element))
            } else if path.count < maxDepth {
                for menu in menus {
                    var items: CFTypeRef?
                    guard AXUIElementCopyAttributeValue(menu, kAXChildrenAttribute as CFString, &items) == .success, let items else { continue }
                    for item in children(items) { walk(item, path + [title], top: nil) }
                }
            }
        }

        var tops: CFTypeRef?
        guard AXUIElementCopyAttributeValue(bar as! AXUIElement, kAXChildrenAttribute as CFString, &tops) == .success, let tops else { return [] }
        for (n, top) in children(tops).enumerated() { walk(top, [], top: n) }
        return out
    }

    private static func children(_ value: AnyObject) -> [AXUIElement] {
        guard CFGetTypeID(value) == CFArrayGetTypeID() else { return [] }
        return (value as? [AnyObject] ?? []).filter { CFGetTypeID($0) == AXUIElementGetTypeID() }.map { $0 as! AXUIElement }
    }
}
