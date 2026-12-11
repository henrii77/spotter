import AppKit
import RaymarchCore
#if canImport(VaultKit)
import VaultKit

// A browser started this program as the host of the passwords extension (its origin is the argument):
// pass its messages to the running Raymarch and exit. No app starts.
if NativeHost.isCall(CommandLine.arguments) { NativeHost.run() }
#endif

let args = CommandLine.arguments.dropFirst()

// macOS AutoFill (passwords, one-time codes) keeps a window of its own under every focused text field.
// When it shows over the search field, it is a blank rounded rectangle on top of the rows. Raymarch has
// no field AutoFill can fill, so AppKit's AutoFill heuristics are off for the whole app. AppKit reads
// this once, so it is set before the app starts.
UserDefaults.standard.register(defaults: ["NSAutoFillHeuristicsEnabled": false])

if args.contains("--help") {
    print("usage: raymarch [--check | --show | --snapshot FILE | --bench | --index-words | --icon FILE | --icon-sheet FILE | --iconset DIR]\n  --check       validate the config and exit\n  --show        open the launcher immediately\n  --snapshot    render the launcher to a PNG and exit\n  --bench       time searching, typing, moving the selection and opening, then exit\n  --index-words make the word index of dictionary:reverse and exit\n  --icon        render the configured app icon to a 1024px PNG and exit\n  --icon-sheet  render every icon style to one PNG and exit\n  --iconset     write the configured icon as an .iconset directory (for iconutil) and exit")
    exit(0)
}

/// The configured icon; a broken config falls back to the defaults so building the app never fails on it.
func configuredIcon() -> Config.Icon {
    do { return try Config.load(from: ConfigLocation.url).icon } catch {
        if FileManager.default.fileExists(atPath: ConfigLocation.url.path) {
            FileHandle.standardError.write("config error, using the default icon: \(error)\n".data(using: .utf8)!)
        }
        return Config.standard.icon
    }
}

for flag in ["--icon", "--icon-sheet", "--iconset"] {
    guard let i = args.firstIndex(of: flag) else { continue }
    guard args.index(after: i) < args.endIndex else {
        FileHandle.standardError.write("\(flag) needs a path\n".data(using: .utf8)!)
        exit(2)
    }
    let url = URL(fileURLWithPath: args[args.index(after: i)])
    do {
        let icon = configuredIcon()
        switch flag {
        case "--icon": try AppIcon.writePNG(AppIcon.image(icon, pixels: 1024), to: url)
        case "--icon-sheet": try AppIcon.writePNG(AppIcon.sheet(icon), to: url)
        default: try AppIcon.writeIconset(icon, to: url)
        }
        exit(0)
    } catch {
        FileHandle.standardError.write("\(error)\n".data(using: .utf8)!)
        exit(1)
    }
}

// Makes the word index of dictionary:reverse and exits; the running Raymarch reads it when it next needs it.
if args.contains("--index-words") { WordIndexer.runFromCommandLine() }

if args.contains("--check") {
    do {
        let url = try ConfigLocation.ensureExists()
        let c = try Config.load(from: url)
        print("config ok: \(url.path)")
        print("hotkey: \(c.hotkey)")
        let apps = AppIndex.scan(paths: c.search.paths, maxDepth: c.search.maxDepth)
        print("apps indexed: \(apps.count)")
        let shortcuts = ShortcutImport.resolve(ShortcutImport.load(paths: c.shortcutImports), manual: c.appShortcuts,
                                               apps: apps) { Bundle(path: $0)?.bundleIdentifier }
        print("app shortcuts: \(shortcuts.count)")
        for app in apps where shortcuts[app.path] != nil {
            print("  \(app.name): \(shortcuts[app.path]!.joined(separator: " "))")
        }
        exit(0)
    } catch {
        FileHandle.standardError.write("config error: \(error)\n".data(using: .utf8)!)
        exit(1)
    }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    withExtendedLifetime(delegate) { app.run() }
}
