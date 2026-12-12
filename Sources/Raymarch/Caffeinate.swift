import AppKit
import IOKit.pwr_mgt

/// Keeps the Mac and its display awake, as `caffeinate -di` does, until turned off or Raymarch quits.
/// While on, a cup shows in the menu bar; a click on it turns it off.
@MainActor
enum Caffeinate {
    private static var assertion: IOPMAssertionID = 0
    private static var statusItem: NSStatusItem?
    private static let target = Target()

    static var isOn: Bool { assertion != 0 }

    static func toggle() { isOn ? off() : on() }

    static func on() {
        guard !isOn else { return }
        var id: IOPMAssertionID = 0
        let result = IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
                                                 IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                                 "Spotter: macos:caffeinate" as CFString, &id)
        guard result == kIOReturnSuccess else {
            NSLog("raymarch: caffeinate failed: \(result)")
            return
        }
        assertion = id
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.image = NSImage(systemSymbolName: "cup.and.saucer.fill", accessibilityDescription: "Caffeinate on")
        item.button?.toolTip = "Mac stays awake. Click to stop."
        item.button?.target = target
        item.button?.action = #selector(Target.clicked)
        statusItem = item
    }

    static func off() {
        guard isOn else { return }
        IOPMAssertionRelease(assertion)
        assertion = 0
        if let statusItem { NSStatusBar.system.removeStatusItem(statusItem) }
        statusItem = nil
    }

    private final class Target: NSObject {
        @MainActor @objc func clicked() { Caffeinate.off() }
    }
}
