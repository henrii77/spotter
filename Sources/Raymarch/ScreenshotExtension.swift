import AppKit
import Vision

/// Screen captures to the clipboard: screenshot:screen (every display), screenshot:area (drag a region,
/// solid border) and screenshot:ocr (drag a region, dashed border, copy the text in it). The border has the
/// accent color. All need Screen Recording permission;
/// macOS asks the first time.
@MainActor
final class ScreenshotExtension: LauncherExtension {
    static let id = "screenshot"

    /// appearance.accent, the color of the selection border.
    private let accent: () -> NSColor

    init(accent: @escaping () -> NSColor) { self.accent = accent }

    var commands: [Command] {
        [Command(id: "screen", title: "screen") { [unowned self] in screen() },
         Command(id: "area", title: "area") { [unowned self] in area() },
         Command(id: "ocr", title: "ocr") { [unowned self] in ocr() }]
    }

    /// An image of every display, put on the clipboard by screencapture itself.
    private func screen() {
        guard !running, PermissionSession.shared.screenCapture() else { return }
        running = true
        // Give the launcher a moment to fade out so it isn't in the picture.
        // -c: to the clipboard; -x: no sound.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [self] in shoot(["-c", "-x"]) {} }
    }

    private var running = false
    private let selector = RegionSelector()

    /// Drag a region (solid border); its image goes to the clipboard.
    private func area() {
        region(.solid) { [self] rect in shoot(["-c", "-x", "-R", rect]) {} }
    }

    /// Drag a region (dashed border); the text Vision recognizes in it is copied.
    private func ocr() {
        region(.dashed) { [self] rect in
            let file = FileManager.default.temporaryDirectory.appendingPathComponent("raymarch-ocr-\(UUID().uuidString).png")
            shoot(["-x", "-R", rect, file.path]) {
                let text = Self.recognize(file)
                try? FileManager.default.removeItem(at: file)
                DispatchQueue.main.async { MainActor.assumeIsolated { self.finish(text) } }
            }
        }
    }

    /// The dragged rectangle, as the value of screencapture -R. Nothing runs after a cancel.
    private func region(_ border: RegionSelector.Border, then: @escaping (String) -> Void) {
        guard !running, PermissionSession.shared.screenCapture() else { return }
        running = true
        selector.begin(border: border, color: accent()) { [self] rect in
            guard let rect else { running = false; return }
            let value = [rect.minX, rect.minY, rect.width, rect.height].map { String(Int($0)) }.joined(separator: ",")
            // Give the selection a moment to go off the screen so it isn't in the picture.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { then(value) }
        }
    }

    /// Runs screencapture; `then` runs off the main thread after it ends.
    private func shoot(_ arguments: [String], then: @escaping @Sendable () -> Void) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        process.arguments = arguments
        process.terminationHandler = { _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self.running = false } }
            then()
        }
        do { try process.run() } catch {
            running = false
            NSLog("raymarch: could not start screencapture: \(error)")
        }
    }

    private func finish(_ text: String?) {
        guard let text else { return } // cancelled
        guard !text.isEmpty else { NSSound.beep(); return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    /// The recognized lines in reading order; nil when there is no image (the capture was cancelled).
    nonisolated private static func recognize(_ file: URL) -> String? {
        guard let image = NSImage(contentsOf: file)?.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = true
        do { try VNImageRequestHandler(cgImage: image).perform([request]) } catch {
            NSLog("raymarch: text recognition failed: \(error)")
            return ""
        }
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
    }
}
