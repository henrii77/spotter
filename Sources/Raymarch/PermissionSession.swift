import AppKit
import AVFoundation
import Carbon

/// Owns only interruptions of the currently visible launcher session.
@MainActor
final class PermissionSession {
    static let shared = PermissionSession()
    weak var panel: LauncherPanel?
    private var pending: Set<UUID> = []
    private var interrupted = false
    private var originalLevel: NSWindow.Level?
    private var selection: NSRange?
    private var field: NSTextField?
    private var settingsCheck: (() -> Void)?
    private var status: String?
    var visitingSettings: Bool { settingsCheck != nil }
    var active: Bool { !pending.isEmpty }

    func begin() -> UUID? {
        guard let panel, panel.isVisible else { return nil }
        if !active {
            field = panel.overlay == .actions && panel.config.appearance.actionsSearch ? panel.menuField : panel.input
            selection = (field?.currentEditor() as? NSTextView)?.selectedRange()
        }
        let token = UUID()
        pending.insert(token)
        return token
    }

    func contains(_ token: UUID?) -> Bool { token.map(pending.contains) ?? false }

    func resigned() -> Bool {
        guard active else { return false }
        if !interrupted, let panel {
            originalLevel = panel.level
            panel.level = .normal
            selection = (field?.currentEditor() as? NSTextView)?.selectedRange() ?? selection
        }
        interrupted = true
        return true
    }

    func cancel() {
        if let originalLevel { panel?.level = originalLevel }
        originalLevel = nil
        pending.removeAll()
        interrupted = false
        field = nil
        selection = nil
        settingsCheck = nil
        status = nil
    }

    /// TCC can deliver its decision before the alert has resigned key and macOS has
    /// reactivated the previous app. Keep the session protected through that handoff.
    func dialogFinished(_ token: UUID?, _ message: String? = nil, then: @escaping () -> Void = {}) {
        guard contains(token) else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            guard let self, contains(token) else { return }
            finish(token, message)
            then()
        }
    }

    func finish(_ token: UUID?, _ message: String? = nil) {
        guard let token, pending.remove(token) != nil else { return }
        if let message { status = message }
        guard !active, let panel, panel.isVisible else { return }
        let shouldFocus = interrupted
        let editor = field, range = selection, notice = status
        cancel()
        if shouldFocus {
            panel.refocus()
            if let editor {
                panel.makeFirstResponder(editor)
                if let text = editor.currentEditor() as? NSTextView, let range,
                   NSMaxRange(range) <= (text.string as NSString).length { text.setSelectedRange(range) }
            }
        }
        if shouldFocus || notice != nil { panel.updateResults() }
        if let notice { panel.showStatus(notice) }
    }

    func returnedFromSettings() {
        guard interrupted else { return }
        let check = settingsCheck
        settingsCheck = nil
        check?()
    }

    func settings(_ pane: String, check: @escaping () -> String) {
        let token = begin()
        let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?" + pane)!
        guard let token else { NSWorkspace.shared.open(url); return }
        if settingsCheck != nil { finish(token); return }
        settingsCheck = { [weak self] in
            let message = check()
            self?.finish(token, message)
        }
        if !NSWorkspace.shared.open(url) {
            settingsCheck = nil
            finish(token, "Couldn’t open System Settings")
        }
    }

    /// The caller retries the command after changing a grant. Never replay its side effects.
    func accessibility() -> Bool {
        if AXIsProcessTrusted() { return true }
        if panel?.isVisible == true {
            settings("Privacy_Accessibility") {
                AXIsProcessTrusted() ? "Accessibility enabled · Retry the action" : "Accessibility access is off"
            }
        } else {
            let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(options)
        }
        return false
    }

    func screenCapture() -> Bool {
        if CGPreflightScreenCaptureAccess() { return true }
        if !askedForScreenCapture {
            askedForScreenCapture = true
            let token = begin()
            let granted = CGRequestScreenCaptureAccess()
            if !granted, NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.systempreferences" {
                settingsCheck = { [weak self] in self?.finish(token, Self.screenStatus()) }
            } else {
                finish(token, granted ? "Screen Recording enabled · Retry the action" : Self.screenStatus())
            }
            return false
        }
        settings("Privacy_ScreenCapture", check: Self.screenStatus)
        return false
    }

    private var askedForScreenCapture = false
    private static func screenStatus() -> String {
        CGPreflightScreenCaptureAccess() ? "Screen Recording enabled · Retry the action" :
            "If Screen Recording is enabled, relaunch Spotter"
    }

    func microphone() -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return true
        case .notDetermined:
            let token = begin()
            AVCaptureDevice.requestAccess(for: .audio) { allowed in
                Task { @MainActor in self.dialogFinished(token, allowed ? "Microphone enabled · Start recording again" : "Microphone access is off") }
            }
        default:
            settings("Privacy_Microphone") {
                AVCaptureDevice.authorizationStatus(for: .audio) == .authorized ? "Microphone enabled · Start recording again" : "Microphone access is off"
            }
        }
        return false
    }

    func automation(_ bundle: String) -> Bool {
        let app = NSAppleEventDescriptor(bundleIdentifier: bundle)
        let status = AEDeterminePermissionToAutomateTarget(app.aeDesc, typeWildCard, typeWildCard, false)
        if status == noErr { return true }
        if status == errAEEventNotPermitted {
            settings("Privacy_Automation") {
                let target = NSAppleEventDescriptor(bundleIdentifier: bundle)
                return AEDeterminePermissionToAutomateTarget(target.aeDesc, typeWildCard, typeWildCard, false) == noErr
                    ? "Automation enabled · Retry the action" : "Automation access is off"
            }
            return false
        }
        let token = begin()
        Task {
            if status == procNotFound, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) {
                let config = NSWorkspace.OpenConfiguration()
                config.activates = false
                _ = try? await NSWorkspace.shared.openApplication(at: url, configuration: config)
            }
            if let token, !contains(token) { return }
            guard NSRunningApplication.runningApplications(withBundleIdentifier: bundle).isEmpty == false else {
                finish(token, "Automation target unavailable")
                return
            }
            let allowed = await Task.detached {
                let app = NSAppleEventDescriptor(bundleIdentifier: bundle)
                return AEDeterminePermissionToAutomateTarget(app.aeDesc, typeWildCard, typeWildCard, true) == noErr
            }.value
            dialogFinished(token, allowed ? "Automation enabled · Retry the action" : "Automation access unavailable")
        }
        return false
    }

    func ready(for id: String) -> Bool {
        switch id {
        case "clipboard:typewrite", "menu_bar:search", "transcribe:paste_last": return accessibility()
        case "screenshot:screen", "screenshot:ocr", "screenshot:area": return screenCapture()
        case "transcribe:record", "transcribe:record_send": return microphone()
        case "spotify:play_pause": return automation("com.spotify.client")
        case "macos:empty_trash": return automation("com.apple.finder")
        case "airdrop:send", "taildrop:send":
            if (panel?.previousApp ?? NSWorkspace.shared.frontmostApplication)?.bundleIdentifier == "com.apple.finder" {
                return automation("com.apple.finder")
            }
            return true
        default: return true
        }
    }
}
