import AppKit
import RaymarchCore

class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

extension NSColor {
    convenience init(_ c: RGBA) { self.init(srgbRed: c.r, green: c.g, blue: c.b, alpha: c.a) }
}

extension Modifiers {
    init(_ flags: NSEvent.ModifierFlags) {
        self = []
        if flags.contains(.command) { insert(.command) }
        if flags.contains(.option) { insert(.option) }
        if flags.contains(.control) { insert(.control) }
        if flags.contains(.shift) { insert(.shift) }
    }
}

/// A row of the actions menu.
final class MenuRow: FlippedView {
    let label = NSTextField(labelWithString: "")
    let shortcut = KeycapsView()
}

final class LauncherPanel: NSPanel, NSTextFieldDelegate, NSWindowDelegate {
    var mode = PanelMode(name: "", placeholder: "", search: { _ in .empty })

    /// The config as written; `config` is this with the zoom applied to sizes.
    var baseConfig: Config
    var config: Config
    /// Scale for text, rows and padding, changed with the zoom keybinds and remembered between launches.
    var zoom: Double = {
        let z = UserDefaults.standard.double(forKey: "zoom")
        return z > 0 ? z : 1
    }()
    var font = NSFont.systemFont(ofSize: NSFont.systemFontSize)
    let field = EditorAlignedCell.field()
    /// Takes the typing in place of the search field while a mode asks for a secret: it shows dots, and
    /// macOS keeps other apps from reading the keys.
    let secretField = NSSecureTextField()
    /// The field that takes the typing in the current mode.
    var input: NSTextField { mode.secret ? secretField : field }

    /// Shows the field of the current mode. The other one is emptied, so a secret does not stay behind.
    func chooseInput() {
        guard field.isHidden != mode.secret else { return }
        field.isHidden = mode.secret
        secretField.isHidden = !mode.secret
        field.stringValue = ""
        secretField.stringValue = ""
        query = ""
    }
    /// The search field's editor with macOS's typing aids off: autocomplete, inline predictions, Writing
    /// Tools and AutoFill each pop a window of their own over the field, which in this borderless panel
    /// shows up as a large blank rectangle.
    private lazy var searchEditor: NSTextView = {
        let editor = NSTextView()
        editor.isFieldEditor = true
        editor.isAutomaticTextCompletionEnabled = false
        editor.isAutomaticSpellingCorrectionEnabled = false
        editor.isContinuousSpellCheckingEnabled = false
        editor.isAutomaticTextReplacementEnabled = false
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isGrammarCheckingEnabled = false
        editor.enabledTextCheckingTypes = 0
        if #available(macOS 14.0, *) { editor.inlinePredictionType = .no }
        if #available(macOS 15.0, *) { editor.writingToolsBehavior = .none }
        return editor
    }()

    override func fieldEditor(_ createFlag: Bool, for object: Any?) -> NSText? {
        if let object = object as? NSTextField, object === field { return searchEditor }
        return super.fieldEditor(createFlag, for: object)
    }
    /// Drawn behind the empty field instead of its own placeholder, which AppKit lays out with the
    /// default font's line metrics and so clips the top of larger fonts.
    let placeholder = NSTextField(labelWithString: "")
    /// At the right of the search bar with appearance.eye on.
    let eye = EyeView()
    var groupLabels: [NSTextField] = []
    let sectionLabel = NSTextField(labelWithString: "")
    var rows: [RowView] = []
    var style: RowStyle!
    /// Sits behind the selected row. Moving the selection moves this and draws nothing.
    let selectionView = NSView()
    let detailView = DetailView()
    let gridView = PanelGridView(frame: .zero)
    var results = PanelResults.empty
    /// The search text as last searched for. Asking the field for it makes it check with its editor each
    /// time, so everything but the search itself reads this.
    var query = ""
    /// The root search text when the panel last closed, for search.keep_query.
    var keptQuery = ""
    var selected = 0
    /// Index of the first result shown; the visible rows are a window onto `results`.
    var offset = 0
    var keyMonitor: Any?
    /// Trackpad scroll distance not yet turned into whole rows.
    var scrollRemainder: CGFloat = 0
    /// Symbols and ready-made images (color swatches) as pixels at icon size, made once each.
    var symbolCache: [String: CGImage] = [:]
    var readyImages: [ObjectIdentifier: (source: NSImage, pixels: CGImage)] = [:]
    /// Text metrics measured once per build rather than on every keystroke: the search field's and a
    /// row label's height, and the footer's.
    var fieldHeight: CGFloat = 0
    var rowLabelHeight: CGFloat = 0
    var footerHeight: CGFloat = 0
    /// What the footer was last laid out for; while it holds, the footer is left alone.
    struct FooterState: Equatable {
        struct Hint: Equatable {
            let title: String
            let keys: [String]
        }
        let height: CGFloat
        let status: String
        let hints: [Hint]
        let back: Bool
    }
    var footerState: FooterState?
    /// The message in the footer.
    var statusText = "" {
        didSet { if statusText != oldValue { status.stringValue = statusText } }
    }

    /// Hotkey plumbing, provided by the app delegate. Setting and removing return a message for the footer.
    var onSetHotkey: (HotkeyTarget, KeyCombo) -> String = { _, _ in "" }
    var onRemoveHotkey: (HotkeyTarget) -> String = { _ in "" }
    /// The toggle_agents keybind: shows or hides coding agents in the root search; returns a footer message.
    var onToggleAgents: () -> String = { "" }
    var hotkeyFor: (HotkeyTarget) -> KeyCombo? = { _ in nil }
    /// [hotkeys.launcher]: runs the command bound to the keys, if any; returns whether one ran.
    var onSearchScope: (SearchScope) -> Void = { _ in }
    var onLauncherHotkey: (KeyCombo) -> Bool = { _ in false }
    /// Called with true when recording starts, so global hotkeys can be paused, and false when it ends.
    var onRecording: (Bool) -> Void = { _ in }

    enum Overlay: Equatable {
        case none
        case actions
        case recording(HotkeyTarget, title: String)
    }
    var overlay = Overlay.none {
        didSet {
            guard (overlay == .actions) != (oldValue == .actions) else { return }
            if overlay == .actions { focusMenu(clear: true) } else { leaveMenu() }
        }
    }
    let menuHeading = NSTextField(labelWithString: "")
    var menuFirst = 0
    var menuSelected = 0
    /// The search field of the actions menu (appearance.actions_search) and its text.
    let menuField = NSTextField()
    let menuFieldLine = NSView()
    var menuQuery = ""
    var menuFieldHeight: CGFloat = 0
    /// Second line of the recorder popup: the prompt, or why the last keys were refused.
    var recordingHint = "Press a shortcut"
    let launcherShadow = LauncherShadow()
    let footer = FlippedView()
    let footerPressHighlight = NSView()
    var pressedFooterLabel: NSTextField?
    let footerLine = NSView()
    let footerActionDivider = NSView()
    let status = NSTextField(labelWithString: "")
    let actionsLabel = NSTextField(labelWithString: "Actions")
    /// Shown at the footer's left in sub-views such as clipboard history: the close key goes back up.
    let backKeys = KeycapsView()
    let backLabel = NSTextField(labelWithString: "Back")
    let actionsKeys = KeycapsView()
    /// Commands from the actions menu shown in the footer, left of "Actions", as many as fit.
    var footerHints: [(label: NSTextField, keys: KeycapsView, run: () -> Void)] = []
    /// Every hint the footer has shown since it was built, by title and keys.
    var hintViews: [String: (label: NSTextField, keys: KeycapsView)] = [:]
    let actionsMenuView = FlippedView()
    var menuRows: [MenuRow] = []
    var statusClear: DispatchWorkItem?

    struct MenuEntry {
        let title: String
        let keys: [String]
        /// Also offered in the footer; false for ones too obvious to hint, like Open.
        var inFooter = true
        let run: () -> Void
    }

    init(config: Config) {
        self.config = config
        self.baseConfig = config
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: true)
        isFloatingPanel = true
        level = .floating
        hidesOnDeactivate = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        delegate = self
        field.delegate = self
        secretField.delegate = self
        menuField.delegate = self
        apply(config: config)
    }

    override var canBecomeKey: Bool { true }

    /// Raymarch has no main menu, so the standard Edit menu key equivalents (⌘V, ⌘C, ⌘X, ⌘A, ⌘Z, ⇧⌘Z)
    /// reach nothing. Send their actions to the first responder here. Dictation apps such as Hex paste with ⌘V.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.capsLock, .numericPad, .function])
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
        let action: Selector?
        switch (mods, key) {
        case (.command, "v"): action = #selector(NSText.paste(_:))
        case (.command, "c"): action = #selector(NSText.copy(_:))
        case (.command, "x"): action = #selector(NSText.cut(_:))
        case (.command, "a"): action = #selector(NSText.selectAll(_:))
        case (.command, "z"): action = Selector(("undo:"))
        case ([.command, .shift], "z"): action = Selector(("redo:"))
        default: action = nil
        }
        if let action, NSApp.sendAction(action, to: nil, from: self) { return true }
        return super.performKeyEquivalent(with: event)
    }

    /// Told when the panel opens (true) and closes (false).
    var onVisibilityChange: (Bool) -> Void = { _ in }
    /// The app that was in front when the panel opened; it gets keyboard focus back on close.
    var previousApp: NSRunningApplication?
}
