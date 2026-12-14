import AppKit
import RaymarchCore

extension LauncherPanel {
    // MARK: Showing

    /// Shows the panel in `mode`, starting with `query` typed (and selected, so typing replaces it).
    /// `selectQuery` false leaves the caret after a prefilled query instead, e.g. "brew install ".
    func present(_ mode: PanelMode, query: String = "", selectQuery: Bool = true) {
        PermissionSession.shared.cancel()
        cancelFooterPress()
        if isVisible { self.mode.onLeave?() }
        self.mode = mode
        chooseInput()
        setPlaceholder()
        let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main
        // A panel got ready while hidden already has this text, and its editor is left alone.
        if self.query != query { input.stringValue = query }
        self.query = query
        results = mode.search(query)
        selected = 0
        offset = 0
        scrollRemainder = 0
        overlay = .none
        statusText = ""
        if let f = screen?.frame {
            // Same spot as Raycast: centered horizontally, top edge a fixed distance below the screen top.
            // Opening where it last was moves nothing, so the window keeps its size and its drawn contents.
            let top = f.maxY - config.appearance.topOffset, width = config.appearance.width
            let x = (f.midX - width / 2).rounded(), height = max(1, frame.height)
            let target = NSRect(x: x, y: top - height, width: width, height: height)
            if target != frame { setFrame(target, display: false) }
        }
        refresh()
        let opening = !isVisible
        let panelAnimation = animationBehavior
        let shadowAnimation = launcherShadow.animationBehavior
        if opening {
            let front = NSWorkspace.shared.frontmostApplication
            previousApp = front?.processIdentifier == ProcessInfo.processInfo.processIdentifier ? nil : front
            onVisibilityChange(true)
            watchApps(true)
            // Show the panel and its shadow together, then restore their normal dismissal behavior.
            animationBehavior = .none
            launcherShadow.animationBehavior = .none
        }
        makeKeyAndOrderFront(nil)
        launcherShadow.attach(to: self)
        if opening {
            animationBehavior = panelAnimation
            launcherShadow.animationBehavior = shadowAnimation
        }
        eye.setActive(config.appearance.eye)
        // Raymarch becomes the frontmost app while the panel is open. Dictation apps such as Hex send
        // their paste (⌘V) to the frontmost app, which would otherwise be the one behind the panel.
        // Closing hands focus back to that app.
        // macOS lets an app take activation only cooperatively, which a hotkey doesn't count as, so
        // Accessibility makes Raymarch frontmost when plain activation is refused.
        if !NSApp.isActive {
            NSApp.activate(ignoringOtherApps: true)
            if AXIsProcessTrusted() {
                let me = AXUIElementCreateApplication(ProcessInfo.processInfo.processIdentifier)
                AXUIElementSetAttributeValue(me, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                let front = NSWorkspace.shared.frontmostApplication
                NSLog("raymarch: frontmost after opening: \(front?.localizedName ?? "none")")
            }
        }
        makeFirstResponder(input)
        if selectQuery { input.currentEditor()?.selectAll(nil) }
        else { (input.currentEditor() as? NSTextView)?.selectedRange = NSRange(location: (query as NSString).length, length: 0) }
        (input.currentEditor() as? NSTextView)?.insertionPointColor = NSColor(config.appearance.foreground)
        if keyMonitor == nil {
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
                guard let self else { return e }
                return self.handle(e)
            }
        }
    }

    /// How many result rows have been drawn since launch, for --bench.
    static var rowsDrawn: Int { RowView.draws }

    /// Redraws while open when apps launch or quit, keeping running-app colors and Quit actions current.
    private func watchApps(_ on: Bool) {
        RunningApps.shared.onChange = on ? { [weak self] in if self?.isVisible == true { self?.refresh() } } : {}
    }

    /// True while a hotkey is being recorded, when every key press belongs to the recorder.
    var isRecordingHotkey: Bool { if case .recording = overlay { return true }; return false }

    /// Closes the panel. `restoreFocus` hands keyboard focus back to the app that was in front, so typing
    /// (or dictation) continues there; pass false when focus is deliberately moving elsewhere.
    func dismiss(restoreFocus: Bool = true) {
        cancelFooterPress()
        PermissionSession.shared.cancel()
        let wasVisible = isVisible
        if wasVisible && mode.name == "apps" { keptQuery = query }
        if wasVisible { mode.onLeave?(); onVisibilityChange(false); watchApps(false) }
        if case .recording = overlay { onRecording(false) }
        overlay = .none
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        eye.setActive(false)
        if launcherShadow.parent === self { removeChildWindow(launcherShadow) }
        launcherShadow.orderOut(nil)
        orderOut(nil)
        if wasVisible && restoreFocus, let app = previousApp { refocus(app) }
        previousApp = nil
    }

    /// Re-activates the app and makes its focused window key again. The panel made Raymarch the active
    /// app; Accessibility is what reliably gives the window key status back, with plain activation as
    /// the fallback.
    private func refocus(_ app: NSRunningApplication) {
        DispatchQueue.main.async { [weak self] in
            // The panel reopened (e.g. switching modes) or the app quit: leave focus alone.
            guard self?.isVisible != true, !app.isTerminated else { return }
            app.activate(options: [])
            guard AXIsProcessTrusted() else { return }
            let ax = AXUIElementCreateApplication(app.processIdentifier)
            // An app that does not answer holds each call until the time limit, 6 s by default, and the
            // launcher with it.
            AXUIElementSetMessagingTimeout(ax, 0.5)
            AXUIElementSetAttributeValue(ax, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
            var window: CFTypeRef?
            if AXUIElementCopyAttributeValue(ax, kAXFocusedWindowAttribute as CFString, &window) == .success,
               let window, CFGetTypeID(window) == AXUIElementGetTypeID() {
                let w = window as! AXUIElement
                AXUIElementSetAttributeValue(w, kAXMainAttribute as CFString, kCFBooleanTrue)
                AXUIElementPerformAction(w, kAXRaiseAction as CFString)
            }
        }
    }

    func windowDidBecomeKey(_ notification: Notification) { PermissionSession.shared.returnedFromSettings() }

    func windowDidResize(_ notification: Notification) {
        if launcherShadow.parent === self { launcherShadow.fit(self) }
    }

    // Another window took key (a click elsewhere, a window manager switch): focus is already moving.
    func windowDidResignKey(_ notification: Notification) {
        cancelFooterPress()
        if PermissionSession.shared.resigned() { return }
        if config.closeOnFocusLoss, !mode.staysOpen { dismiss(restoreFocus: false) }
    }

    /// Open but another window has focus: only with close_on_focus_loss off.
    var lostFocus: Bool { isVisible && !(isKeyWindow && NSApp.isActive) }

    /// Gives focus back to the open panel.
    func refocus() {
        makeKeyAndOrderFront(nil)
        launcherShadow.attach(to: self)
        NSApp.activate(ignoringOtherApps: true)
        if AXIsProcessTrusted() {
            let me = AXUIElementCreateApplication(ProcessInfo.processInfo.processIdentifier)
            AXUIElementSetAttributeValue(me, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        }
    }
}
