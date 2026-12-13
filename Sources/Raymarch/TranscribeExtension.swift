import AppKit
import RaymarchCore

/// Speech to text with NVIDIA Parakeet, run on device by raymarch-transcribe, a separate tool.
/// transcribe:record records while its hotkey is held; letting go transcribes, copies the text and pastes
/// it into the frontmost app. Run from the launcher it starts, and its row at the top stops it.
/// transcribe:record_send does the same, then presses Return, so the text is sent at once. While recording,
/// pressing Hyper turns it into record_send; letting go turns it back.
/// While a record hotkey is held, cancel_key (Escape) stops and discards the recording, and copy_key (C)
/// stops, transcribes and only copies the text.
/// transcribe:history lists past transcriptions; transcribe:paste_last pastes the newest one.
/// raymarch-transcribe fetches its models the first time. Until they are ready nothing records: a record
/// command opens transcribe:models, which lists each model and how far its download is. A row at the top
/// of the root search and the menu bar (menu_bar_progress) show the progress too.
@MainActor
final class TranscribeExtension: LauncherExtension {
    static let id = "transcribe"
    private static let modeName = "transcribe"
    private static let modelsModeName = "transcribe-models"

    private let host: ExtensionHost
    private var cli = "", placeholder = "", device = "", soundDevice = ""
    private var paste = true, sounds = true, keepOpen = true, caretEffect = true, warmMic = true
    /// vocabulary as raymarch-transcribe takes it: {"words":[…]}.
    private var vocabulary = ""
    /// remove_fillers, and what the running server has: raymarch-transcribe removes fillers unless told
    /// to keep them, so nothing is sent while both are true (an older raymarch-transcribe has no such line).
    private var removeFillers = true, serverRemovesFillers = true
    /// The recording was started by transcribe:record_send: press Return after pasting.
    private var submit = false
    /// cancel_key and copy_key: only the key counts; the modifiers are those held at the time.
    private var cancelKey: KeyCombo?, copyKey: KeyCombo?
    /// The recording was started by a hotkey that is held, so cancel_key and copy_key work.
    private var heldStart = false
    /// The recording was stopped by copy_key: copy the text, no paste.
    private var copyOnly = false
    /// cancel_key and copy_key as global hotkeys while recording, with the modifiers held then
    /// (heldKeyMods; nil = not registered): Carbon matches modifiers exactly, and Hyper can come and go.
    private var heldKeys: [HotKey] = []
    private var heldKeyMods: Modifiers?

    /// pasting: the text is here and on its way into the app; the hexagon stays until the keys are out.
    private enum Recording { case idle, starting, recording, transcribing, pasting }
    private var recording = Recording.idle {
        didSet { updateHalo(); watchHyper(); if (oldValue == .idle) != (recording == .idle) { BusyMarker.set(recording != .idle) } }
    }
    /// While recording, pressing Hyper (⌃⌥⇧⌘) turns it into record_send and letting go turns it back,
    /// so Hyper can come after F5. Polled: a held Carbon hotkey sees no modifier changes.
    private var hyperTimer: Timer?
    private var hyperHeld = false
    /// When Hyper last turned record_send off. Hyper and F5 are rarely let go at the same instant; a stop
    /// within `releaseGrace` of it still sends.
    private var unsentAt: CFTimeInterval?
    private static let releaseGrace: CFTimeInterval = 0.4
    /// The clipboard as it was when the hotkey was let go, read while raymarch-transcribe works, so the
    /// paste does not wait for it. Used only if the clipboard has not changed since (`count`).
    private var savedClipboard: (count: Int, items: [NSPasteboardItem])?
    /// When the hotkey was let go, for the log.
    private var stoppedAt: CFTimeInterval = 0
    /// The hexagon around the pointer while recording and transcribing (caret_effect).
    private lazy var halo = CursorHalo()
    /// `raymarch-transcribe serve`, kept running with the models loaded and the microphone set up, so
    /// recording starts as soon as the hotkey goes down. Started when the extension is applied.
    private var server: Process?
    private var serverInput: FileHandle?
    private var serverArgs: [String] = []
    /// Why the last recording failed, shown at the top of the root search until the panel closes.
    private var failure: String?
    /// The models as raymarch-transcribe last gave them; empty before it has (an older one never does).
    private var models: [Transcripts.Model] = []
    /// A model on its way: nothing records until it is ready.
    private var waiting: Transcripts.Model? { models.first(where: \.busy) }
    /// The download's progress in the menu bar while there is one (menu_bar_progress).
    private var menuBarProgress = true
    private var statusItem: NSStatusItem?
    /// When a record command last opened transcribe:models instead; a held hotkey repeats.
    private var refusedAt: CFTimeInterval = 0

    private enum History { case loading, loaded([Transcript]), failed(String) }
    private var history = History.loading

    init(host: ExtensionHost) { self.host = host }

    func apply(_ s: ExtensionSettings) throws {
        cli = try s.path("cli")
        paste = try s.bool("paste")
        sounds = try s.bool("sounds")
        soundDevice = try s.string("sound_device")
        keepOpen = try s.bool("keep_open")
        caretEffect = try s.bool("caret_effect")
        if caretEffect { DispatchQueue.main.async { [weak self] in self?.halo.prepare() } }
        updateHalo()
        device = try s.string("device")
        warmMic = try s.bool("warm_mic")
        placeholder = try s.string("placeholder")
        let json = (try? JSONSerialization.data(withJSONObject: ["words": try s.strings("vocabulary")], options: [.sortedKeys]))
            .map { String(decoding: $0, as: UTF8.self) } ?? ""
        let vocabularyChanged = json != vocabulary
        vocabulary = json
        removeFillers = try s.bool("remove_fillers")
        cancelKey = try Self.key(s.string("cancel_key"))
        copyKey = try Self.key(s.string("copy_key"))
        menuBarProgress = try s.bool("menu_bar_progress")
        updateStatusItem()
        if sounds { for name in Self.soundNames { _ = NSSound(named: name) } }   // loaded now, not on the first press
        if let exe = executable, [exe] + serveArgs != serverArgs { stopServer() }
        if server != nil, vocabularyChanged { sendVocabulary() }   // no restart: the models stay loaded
        sendFillers()
        startServer()
    }

    private static func key(_ name: String) throws -> KeyCombo? {
        name.trimmingCharacters(in: .whitespaces).isEmpty ? nil : try KeyCombo(parsing: name)
    }

    private func sendVocabulary() { _ = send("vocabulary " + vocabulary) }

    private func sendFillers() {
        guard server != nil, removeFillers != serverRemovesFillers else { return }
        if send("fillers " + (removeFillers ? "remove" : "keep")) { serverRemovesFillers = removeFillers }
    }

    func disable() {
        stopServer()
        recording = .idle
        halo.hide(now: true)
        updateStatusItem()
    }

    func panelDidClose() { failure = nil }

    var commands: [Command] {
        [Command(id: "record", title: "record", keepsOpen: keepOpen, release: { [unowned self] in release() }) { [unowned self] in toggle() },
         Command(id: "record_send", title: "record_send", keepsOpen: keepOpen, release: { [unowned self] in release() }) { [unowned self] in toggle(submit: true) },
         Command(id: "history", title: "history") { [unowned self] in openHistory() },
         Command(id: "paste_last", title: "paste_last") { [unowned self] in pasteLast() },
         Command(id: "models", title: "models") { [unowned self] in host.present(modelsMode, "") }]
    }

    /// raymarch-transcribe: the configured path, else ~/.local/bin, /opt/homebrew/bin or /usr/local/bin.
    private var executable: String? {
        if !cli.isEmpty { return FileManager.default.isExecutableFile(atPath: cli) ? cli : nil }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return [home + "/.local/bin", "/opt/homebrew/bin", "/usr/local/bin"]
            .map { $0 + "/raymarch-transcribe" }
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    private static let missing = "raymarch-transcribe not found: brew install sylvanfranklin/raymarch/raymarch-transcribe, or set extensions.transcribe.cli"

    // MARK: Recording

    private func toggle(submit: Bool = false) {
        switch recording {
        case .idle: self.submit = submit; unsentAt = nil; heldStart = HotKey.anyHeld; start()
        // The other of record and record_send while recording: a key repeat after Hyper went down or up.
        case .starting, .recording: if submit != self.submit { setSubmit(submit) } else { stop() }
        case .transcribing, .pasting: break
        }
    }

    private func setSubmit(_ on: Bool) {
        guard on != submit else { return }
        submit = on
        unsentAt = on ? nil : CACurrentMediaTime()
        updateHalo()
        if on { play("Blow") }   // upgraded to record_send
    }

    private static var hyperDown: Bool {
        NSEvent.modifierFlags.intersection(.deviceIndependentFlagsMask).isSuperset(of: [.control, .option, .shift, .command])
    }

    /// Follows Hyper while recording; only its changes count, so record_send from the launcher stays on.
    private func watchHyper() {
        switch recording {
        case .starting, .recording:
            guard hyperTimer == nil else { return }
            hyperHeld = Self.hyperDown
            watchHeldKeys()
            hyperTimer = Timer.scheduledTimer(withTimeInterval: 0.03, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.watchHeldKeys()
                    let down = Self.hyperDown
                    if down != self.hyperHeld { self.hyperHeld = down; self.setSubmit(down) }
                }
            }
        case .idle, .transcribing, .pasting:
            hyperTimer?.invalidate()
            hyperTimer = nil
            heldKeys = []
            heldKeyMods = nil
        }
    }

    /// Registers cancel_key and copy_key with the modifiers held now, again when those change.
    private func watchHeldKeys() {
        guard heldStart, cancelKey != nil || copyKey != nil else { return }
        let flags = NSEvent.modifierFlags
        var mods: Modifiers = []
        if flags.contains(.command) { mods.insert(.command) }
        if flags.contains(.option) { mods.insert(.option) }
        if flags.contains(.control) { mods.insert(.control) }
        if flags.contains(.shift) { mods.insert(.shift) }
        guard mods != heldKeyMods else { return }
        heldKeyMods = mods
        heldKeys = []
        if let k = cancelKey, let hk = HotKey(combo: KeyCombo(keyCode: k.keyCode, modifiers: mods), action: { [weak self] in self?.cancel() }) {
            heldKeys.append(hk)
        }
        if let k = copyKey, let hk = HotKey(combo: KeyCombo(keyCode: k.keyCode, modifiers: mods), action: { [weak self] in self?.stopAndCopy() }) {
            heldKeys.append(hk)
        }
    }

    /// cancel_key: stops and discards the recording.
    private func cancel() {
        guard recording == .starting || recording == .recording else { return }
        _ = send("cancel")
        unsentAt = nil
        recording = .idle
        host.refresh("apps")
        play("Funk")
    }

    /// copy_key: stops and transcribes; the text is only copied.
    private func stopAndCopy() {
        guard recording == .starting || recording == .recording else { return }
        copyOnly = true
        submit = false
        unsentAt = nil
        stop()
    }

    /// The record hotkey was let go.
    private func release() {
        switch recording {
        case .starting, .recording: stop()
        case .idle, .transcribing, .pasting: break
        }
    }

    private func pasteLast() {
        guard let exe = executable else { fail(Self.missing); return }
        Task { [weak self] in
            let reply = await Subprocess.run(exe, ["last"])
            guard let self else { return }
            let text = String(decoding: reply.data, as: UTF8.self).trimmingCharacters(in: .newlines)
            guard reply.ok, !text.isEmpty else { fail("no transcriptions yet"); return }
            // From a hotkey the keys are still held, and the held modifiers join the cmd+v that pastes
            // (alt+shift+v made it cmd+alt+shift+v, which pastes nothing). Wait until they are let go.
            if await HotKey.keysReleased(within: 3) { try? await Task.sleep(for: .milliseconds(50)) }
            copyAndPaste(text)
        }
    }

    /// Pastes `text` through the clipboard, then puts back what the clipboard held, so transcriptions stay
    /// in the history only. Marked transient and concealed (nspasteboard.org) so clipboard managers skip it.
    /// With paste = false the text is only copied, and stays. `saved`: a snapshot taken before, if any.
    @discardableResult
    private func copyAndPaste(_ text: String, saved before: (count: Int, items: [NSPasteboardItem])? = nil) -> Bool {
        let pb = NSPasteboard.general
        let canPaste = paste && CGPreflightPostEventAccess()
        let saved = !canPaste ? [] : before.flatMap { $0.count == pb.changeCount ? $0.items : nil } ?? Self.snapshot(pb)
        pb.clearContents()
        pb.setString(text, forType: .string)
        guard canPaste else {
            if paste {
                failure = "Transcript copied · Press ⌘V to paste"
                host.refresh("apps")
            }
            return false
        }
        for marker in ["org.nspasteboard.TransientType", "org.nspasteboard.ConcealedType", "org.nspasteboard.AutoGeneratedType"] {
            pb.setData(Data(), forType: NSPasteboard.PasteboardType(marker))
        }
        let ours = pb.changeCount
        AppDelegate.sendPasteShortcut()
        // cmd+v goes out after 0.05 s; give the app time to read the clipboard first.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            guard pb.changeCount == ours else { return } // something else wrote it since: leave that
            pb.clearContents()
            if !saved.isEmpty { pb.writeObjects(saved) }
        }
        return true
    }

    /// A copy of every item on the clipboard, in every type it holds.
    private static func snapshot(_ pb: NSPasteboard) -> [NSPasteboardItem] {
        (pb.pasteboardItems ?? []).map { item in
            let copy = NSPasteboardItem()
            for type in item.types { if let data = item.data(forType: type) { copy.setData(data, forType: type) } }
            return copy
        }
    }

    /// Return after the paste (the shortcut sends cmd+v 0.05 s later), with no modifiers even if some are held.
    private func pressReturn() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            let src = CGEventSource(stateID: .combinedSessionState)
            for down in [true, false] {
                let e = CGEvent(keyboardEventSource: src, virtualKey: 36, keyDown: down) // return
                e?.flags = []
                e?.post(tap: .cghidEventTap)
            }
        }
    }

    private func startServer() {
        guard server == nil, let exe = executable else { return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = serveArgs
        let input = Pipe(), out = Pipe()
        p.standardInput = input
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        let lines = LineBuffer()
        out.fileHandleForReading.readabilityHandler = { [weak self] h in
            let chunk = h.availableData
            guard !chunk.isEmpty else { h.readabilityHandler = nil; return }
            for line in lines.add(chunk) {
                guard let event = Transcripts.event(line) else { continue }
                Task { @MainActor [weak self] in self?.handle(event) }
            }
        }
        p.terminationHandler = { [weak self] p in
            Task { @MainActor [weak self] in
                guard let self, server === p else { return }
                server = nil
                serverInput = nil
                serverArgs = []
                // It stopped in the middle of a download: say so, and Enter in transcribe:models tries again.
                models = models.map { var m = $0; if m.busy { m.state = "failed" }; return m }
                modelsChanged()
                if recording != .idle { fail("raymarch-transcribe stopped") }
            }
        }
        do { try p.run() } catch { NSLog("raymarch: transcribe: could not start \(exe): \(error)"); return }
        server = p
        serverInput = input.fileHandleForWriting
        serverArgs = [exe] + serveArgs
        sendVocabulary()
        serverRemovesFillers = true
        sendFillers()
    }

    private var serveArgs: [String] { ["serve", "--device", device] + (warmMic ? ["--warm"] : []) }

    private func stopServer() {
        try? serverInput?.close()
        server?.terminate()
        server = nil
        serverInput = nil
        serverArgs = []
        // Not at launch, when there is no panel yet to refresh.
        if !models.isEmpty { models = []; modelsChanged() }
    }

    private func send(_ command: String) -> Bool {
        guard let serverInput else { return false }
        do { try serverInput.write(contentsOf: Data((command + "\n").utf8)); return true } catch { return false }
    }

    private func start() {
        guard executable != nil else { fail(Self.missing); return }
        guard PermissionSession.shared.microphone() else { return }
        startServer()
        guard waiting == nil else { refuse(); return }
        guard send("start") else { fail("could not start raymarch-transcribe"); return }
        failure = nil
        copyOnly = false
        recording = .starting
        host.refresh("apps")
    }

    private func stop() {
        if let t = unsentAt, CACurrentMediaTime() - t < Self.releaseGrace { submit = true }
        unsentAt = nil
        guard send("stop") else { fail("raymarch-transcribe stopped"); return }
        stoppedAt = CACurrentMediaTime()
        recording = .transcribing
        play("Pop")
        host.refresh("apps")
        // After the stop is sent: reading a large clipboard runs beside the transcription, not after it.
        let pb = NSPasteboard.general
        savedClipboard = paste && !copyOnly ? (pb.changeCount, Self.snapshot(pb)) : nil
    }

    /// A model is not ready: no recording, no hexagon. Shows the models and their progress instead.
    private func refuse() {
        let now = CACurrentMediaTime()
        guard now - refusedAt > 1 else { return }
        refusedAt = now
        play("Basso")
        host.show(modelsMode, "")
    }

    private func modelsChanged() {
        updateStatusItem()
        host.refresh("apps")
        host.refresh(Self.modelsModeName)
    }

    private func updateStatusItem() {
        guard menuBarProgress, let text = Transcripts.progress(models) else {
            if let statusItem { NSStatusBar.system.removeStatusItem(statusItem) }
            statusItem = nil
            return
        }
        let item = statusItem ?? NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem = item
        if let button = item.button {
            if button.image == nil {
                button.image = NSImage(systemSymbolName: "arrow.down.circle", accessibilityDescription: "Transcription models")
                button.imagePosition = .imageLeading
                button.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
            }
            button.title = " " + text
            button.toolTip = "Spotter: transcription models"
        }
        let lines = ["Spotter transcription models"] + models.map { "\($0.name): \($0.status)" }
        let menu = item.menu ?? NSMenu()
        item.menu = menu
        menu.autoenablesItems = false
        while menu.items.count > lines.count { menu.removeItem(at: menu.items.count - 1) }
        for (i, line) in lines.enumerated() {
            if i < menu.items.count { menu.items[i].title = line; continue }
            let entry = NSMenuItem(title: line, action: nil, keyEquivalent: "")
            entry.isEnabled = false
            menu.addItem(entry)
        }
    }

    private func handle(_ e: Transcripts.ServerEvent) {
        switch e.event {
        case "models":
            guard let list = e.models, list != models else { return }
            models = list
            // A download began after the key went down (a vocabulary was just set): give the recording up.
            if waiting != nil, recording == .starting || recording == .recording {
                _ = send("cancel")
                unsentAt = nil
                recording = .idle
                refuse()
            }
            modelsChanged()
        case "live":
            guard recording != .idle else { return }   // cancelled before the microphone was live
            if recording == .starting { recording = .recording; host.refresh("apps") }
            play("Tink")
        case "done":
            guard recording == .transcribing else { return }
            let saved = savedClipboard
            savedClipboard = nil
            let heard = CACurrentMediaTime()
            guard let text = e.entry?.text, !text.isEmpty else {
                recording = .idle
                host.refresh("apps")
                NSLog("raymarch: transcribe heard nothing")
                return
            }
            if case .loaded = history { history = .loading }
            if copyOnly {
                copyOnly = false
                recording = .idle
                host.refresh("apps")
                let pb = NSPasteboard.general
                pb.clearContents()
                pb.setString(text, forType: .string)
                return
            }
            // The hexagon stays until the keys are out (cmd+v 0.05 s after the paste, Return 0.15 s), then
            // fades while the app shows the text: no gap between the two.
            recording = paste ? .pasting : .idle
            host.refresh("apps")
            let sentPaste = copyAndPaste(text, saved: saved)
            if submit && sentPaste { pressReturn() }
            NSLog("raymarch: transcribe: %d ms from stop to text, %d ms to paste",
                  Int((heard - stoppedAt) * 1000), Int((CACurrentMediaTime() - heard) * 1000))
            guard paste else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + (submit ? 0.15 : 0.05)) { [weak self] in
                guard let self, recording == .pasting else { return }
                recording = .idle
                host.refresh("apps")
            }
        case "error":
            fail(e.message ?? "transcription failed")
        default: break
        }
    }

    private func fail(_ message: String) {
        savedClipboard = nil
        recording = .idle
        failure = message
        host.refresh("apps")
        NSLog("raymarch: transcribe: \(message)")
        play("Basso")
    }

    private func updateHalo() {
        EyeView.state = recording == .idle ? .idle : submit ? .sending : .recording
        guard caretEffect else { halo.hide(now: true); return }
        switch recording {
        case .starting, .recording: halo.show(busy: false, send: submit)
        case .transcribing, .pasting: halo.show(busy: true, send: submit)
        case .idle: halo.hide()
        }
    }

    private static let soundNames = ["Tink", "Pop", "Blow", "Basso", "Funk"]

    private func play(_ sound: String) {
        guard sounds, let s = NSSound(named: sound)?.copy() as? NSSound else { return }
        // Only the output: the microphone stays on `device`, so AirPods keep full quality.
        s.playbackDeviceIdentifier = AudioOutput.uid(matching: soundDevice)
        s.play()
    }

    /// While recording or transcribing, a row at the top of the root search says so; Enter stops.
    /// A model on its way has a row there too, with its progress; Enter lists the models.
    func lead(for query: String) -> [PanelItem] {
        guard query.isEmpty else { return [] }
        let kind = ItemKind(label: "Transcribe", standalone: true)
        return models.filter(\.busy).map { m in
            PanelItem(title: m.progressTitle, iconPath: nil, kind: kind, keepsOpen: true, working: true) { [unowned self] in
                host.show(modelsMode, "")
            }
        } + state(kind)
    }

    private func state(_ kind: ItemKind) -> [PanelItem] {
        switch recording {
        // The microphone is live ~40 ms after start: show recording at once, not a spinner.
        case .starting, .recording:
            return [PanelItem(title: "Recording… Enter stops and transcribes", iconPath: nil,
                              symbol: host.symbol(Self.qualified("record"), "mic"), kind: kind) { [unowned self] in toggle() }]
        case .transcribing, .pasting:
            return [PanelItem(title: "Transcribing…", iconPath: nil, kind: kind, keepsOpen: true, busy: true) {}]
        case .idle:
            guard let failure else { return [] }
            return [PanelItem(title: failure, iconPath: nil, symbol: "xmark.octagon", kind: kind, keepsOpen: true) {}]
        }
    }

    // MARK: Models

    private static func symbol(_ m: Transcripts.Model) -> String {
        switch m.state {
        case "installed": return "checkmark.circle"
        case "downloading", "preparing": return "arrow.down.circle"
        case "failed": return "xmark.octagon"
        default: return m.needed ? "arrow.down.circle.dotted" : "circle.dashed"
        }
    }

    /// Each model and where it is. Enter starts raymarch-transcribe again if it stopped, which tries a failed download again.
    private var modelsMode: PanelMode {
        PanelMode(name: Self.modelsModeName, placeholder: "transcription models", search: { [unowned self] _ in
            let restart: () -> Void = { [unowned self] in
                guard server == nil else { return }
                startServer()
                host.refresh(Self.modelsModeName)
            }
            guard executable != nil else {
                return PanelResults([PanelItem(title: Self.missing, iconPath: nil, symbol: "xmark.octagon", keepsOpen: true) {}])
            }
            guard !models.isEmpty else {
                let title = server == nil ? "raymarch-transcribe is not running: Enter starts it"
                    : "No model list yet: needs raymarch-transcribe 0.2.0 or later"
                return PanelResults([PanelItem(title: title, iconPath: nil, symbol: "questionmark.circle", keepsOpen: true, action: restart)])
            }
            return PanelResults(models.map { m in
                let title = m.state == "failed" && server == nil ? m.name + ": Enter tries again" : m.name
                return PanelItem(title: title, iconPath: nil, symbol: Self.symbol(m), kind: ItemKind(label: m.status, standalone: true),
                                 keepsOpen: true, working: m.busy, action: restart)
            })
        }, onClose: { [unowned self] in
            host.root("")
        })
    }

    // MARK: History

    private func openHistory() {
        history = .loading
        host.present(mode, "")
        guard let exe = executable else { history = .failed(Self.missing); host.refresh(Self.modeName); return }
        Task { [weak self] in
            let reply = await Subprocess.run(exe, ["history", "--json"], errors: true)
            guard let self else { return }
            history = reply.ok ? .loaded(Transcripts.history(reply.data))
                : .failed(String(decoding: reply.data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
            host.refresh(Self.modeName)
        }
    }

    private static let dateFormat: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short
        f.doesRelativeDateFormatting = true
        return f
    }()

    private var mode: PanelMode {
        PanelMode(name: Self.modeName, placeholder: placeholder, search: { [unowned self] q in
            switch history {
            case .loading:
                return PanelResults([PanelItem(title: "Loading transcriptions…", iconPath: nil, keepsOpen: true, busy: true) {}])
            case .failed(let message):
                return PanelResults([PanelItem(title: message.isEmpty ? "raymarch-transcribe failed" : message, iconPath: nil,
                                               symbol: "xmark.octagon", keepsOpen: true) {}])
            case .loaded(let all):
                let shown = q.trimmingCharacters(in: .whitespaces).isEmpty ? all
                    : Fuzzy.rank(q, all, limit: .max, name: { $0.text })
                let symbol = host.symbol(Self.qualified("history"), "text.quote")
                return PanelResults(count: shown.count) { [unowned self] i in
                    let t = shown[i]
                    let title = t.text.replacingOccurrences(of: "\n", with: " ")
                    return PanelItem(title: title, iconPath: nil, symbol: symbol, detail: {
                        PanelDetail(id: t.id, preview: .text(t.text), information: [
                            ("Recorded", Self.dateFormat.string(from: t.date), nil),
                            ("Length", Transcripts.duration(t.duration), nil),
                            ("Words", String(t.text.split(whereSeparator: \.isWhitespace).count), nil),
                        ])
                    }) { [unowned self] in
                        copyAndPaste(t.text)
                    }
                }
            }
        }, onClose: { [unowned self] in
            host.root("")
        }, showsDetail: true)
    }
}

/// Splits a stream into lines; used only from one file handle's serial readability handler.
private final class LineBuffer: @unchecked Sendable {
    private var pending = Data()

    func add(_ chunk: Data) -> [Data] {
        pending.append(chunk)
        var lines: [Data] = []
        while let nl = pending.firstIndex(of: 0x0A) {
            lines.append(Data(pending[pending.startIndex..<nl]))
            pending.removeSubrange(pending.startIndex...nl)
        }
        return lines
    }
}
