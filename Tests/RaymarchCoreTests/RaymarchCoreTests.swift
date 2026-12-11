import Foundation
import Testing
@testable import RaymarchCore

@Suite struct ConfigTests {
    @Test func defaultsParse() throws {
        let c = Config.standard
        #expect(try c.hotkey == KeyCombo(parsing: "option+space"))
        #expect(c.appearance.width == 750 && c.appearance.height == 474)
        #expect(c.search.expanded)
        #expect(c.search.agentsLast)
        #expect(!c.search.keepQuery)
        #expect(try Config.parse("[search]\nkeep_query = true").search.keepQuery)
        #expect(c.search.anyWordOrder)
        #expect(try !Config.parse("[search]\nany_word_order = false").search.anyWordOrder)
        #expect(c.appearance.font.isEmpty && !c.appearance.eye && !c.appearance.glass)
        #expect(c.search.fallbacks.isEmpty)
        #expect(try Config.parse("[search]\nfallbacks = [\"dictionary:search\"]").search.fallbacks == ["dictionary:search"])
        #expect(throws: (any Error).self) { try Config.parse("[search]\nfallbacks = [1]") }
    }

    @Test func userValuesOverrideDefaults() throws {
        let c = try Config.parse("""
        hotkey = "cmd+shift+k"
        [appearance]
        width = 800
        background = "#000000"
        """)
        #expect(c.hotkey.modifiers == [.command, .shift])
        #expect(c.appearance.width == 800)
        #expect(c.appearance.background.a == 1)
        #expect(c.appearance.fontSize == 14) // untouched default
    }

    @Test func badValuesThrow() {
        #expect(throws: (any Error).self) { try Config.parse("hotkey = \"hyper+x\"") }
        #expect(throws: (any Error).self) { try Config.parse("[appearance]\nwidth = \"wide\"") }
        #expect(throws: (any Error).self) { try Config.parse("[appearance]\nbackground = \"red\"") }
    }
}

@Suite struct SearchTests {
    @Test func scanListsAPathThatIsAnAppBundle() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let app = dir.appendingPathComponent("Finder.app")
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let found = AppIndex.scan(paths: [dir.path, app.path], maxDepth: 1)
        #expect(found.map(\.name) == ["Finder"])
    }

    let apps = ["Safari", "System Settings", "Slack", "Activity Monitor", "Terminal"]
        .map { AppEntry(name: $0, path: "/Applications/\($0).app") }

    @Test func ranking() {
        // A space in the query stands for any separator, or for nothing.
        #expect(Fuzzy.score("raymarch restart", "raymarch:restart") == 3000)
        #expect(Fuzzy.score("restart", "macos:restart") == 2000)
        #expect(Fuzzy.score("spot play", "spotify:play_pause") != nil)
        // Words that don't match in their order match in any order, below every other match.
        #expect(Fuzzy.score("import p", "passwords:import") == 201)
        #expect(Fuzzy.score("import p", "pdf:open") == nil)
        #expect(Fuzzy.score(characters: "import p", "passwords:import") == 201)
        #expect(Fuzzy.rank("import p", ["passwords:import", "Import Photos"], limit: 5) { $0 } == ["Import Photos", "passwords:import"])
        #expect(SearchIndex(names: ["pdf:open", "passwords:import"]).rank("import p") == [1])
        #expect(Fuzzy.rank("raymarch restart", ["Raymarch", "raymarch:restart", "macos:restart"], limit: 5) { $0 } == ["raymarch:restart"])
        #expect(AppIndex.search("s", in: apps, limit: 3).map(\.name) == ["Slack", "Safari", "System Settings"])
        #expect(AppIndex.search("set", in: apps, limit: 1).first?.name == "System Settings")
        #expect(AppIndex.search("actmon", in: apps, limit: 1).first?.name == "Activity Monitor")
        #expect(AppIndex.search("zzz", in: apps, limit: 5).isEmpty)
        #expect(AppIndex.search("", in: apps, limit: 5).isEmpty)
    }

    /// The prepared index ranks exactly as the generic ranking does, with and without boosts.
    @Test func indexMatchesRank() {
        let names = ["Safari", "System Settings", "Slack", "Activity Monitor", "Terminal", "Pokémon TCG", "Café",
                     "App Store", "Reset-Tool", "disk_utility", "a.b", "X", "", "Über", "QuickTime Player", "Notes"]
        let index = SearchIndex(names: names)
        let boosts = names.indices.map { ($0 * 37) % 200 }
        let queries = ["s", "S", " set ", "actmon", "zzz", "", "  ", "é", "caf", "café", "pok", "tcg", "tool", "b", ".b",
                       "utility", "ü", "über", "uber", "x", "xx", "tm", "e", "a", "ti", "sys set", "\tnot", "player notes"]
        for q in queries {
            for boosted in [false, true] {
                let want = Fuzzy.rank(q, Array(names.indices), limit: .max, name: { names[$0] },
                                      boost: { boosted ? boosts[$0] : 0 })
                let got = index.rank(q, boost: boosted ? boosts : [])
                // Equal score and length may come out in either order from the generic sort.
                func tiers(_ order: [Int]) -> [[Int]] {
                    var groups: [[Int]] = [], last: (Int, Int)? = nil
                    let lowered = q.trimmingCharacters(in: .whitespaces).lowercased()
                    for i in order {
                        let key = (Fuzzy.score(lowercased: lowered, names[i].lowercased())! + (boosted ? boosts[i] : 0),
                                   names[i].utf8.count)
                        if let last, last == key { groups[groups.count - 1].append(i) } else { groups.append([i]) }
                        last = key
                    }
                    return groups.map { $0.sorted() }
                }
                #expect(tiers(got) == tiers(want), "query \(q.debugDescription) boosted \(boosted)")
            }
        }
    }

    @Test func asciiScoreMatchesCharacterScore() {
        let names = ["safari", "system settings", "reset-tool", "disk_utility", "a.b", "activity monitor", "", "x", "aab aab"]
        for q in ["s", "set", "tool", "utility", "b", "actmon", "", "x", "xx", "ab", "aa", "ba", "system settingsx", "m", " "] {
            for c in names {
                #expect(Fuzzy.score(lowercased: q, c) == Fuzzy.score(characters: q, c), "\(q) in \(c)")
            }
        }
    }
}

@Suite struct ClipboardTests {
    @Test func configSection() throws {
        let c = try Config.parse("[extensions.clipboard]\npaste = false\n[hotkeys.commands]\n\"clipboard:history\" = \"cmd+shift+v\"")
        #expect(c.commandHotkeys["clipboard:history"]?.modifiers == [.command, .shift])
        let s = try ClipboardSettings(try #require(c.extensions["clipboard"]))
        #expect(!s.paste && s.maxItems == 200 && s.typewriteDelay == 8)
        #expect(Typewrite.strokes("a\tb\r\nc\n\n") == [.text("a"), .key(48), .text("b"), .key(36), .text("c")])
        #expect(Typewrite.strokes("\n").isEmpty)
        #expect(c.extensions["clipboard"]?.enabled == true)
        #expect(Config.standard.commandHotkeys["clipboard:history"]?.modifiers == [.option])
        // An empty string turns a default hotkey off.
        #expect(try Config.parse("[hotkeys.commands]\n\"clipboard:history\" = \"\"").commandHotkeys["clipboard:history"] == nil)
    }

    @Test func launcherHotkeys() throws {
        #expect(Config.standard.launcherHotkeys.isEmpty)
        let c = try Config.parse("[hotkeys.launcher]\n\"ai:self_modify\" = \"cmd+s\"")
        #expect(c.launcherHotkeys["ai:self_modify"]?.modifiers == [.command])
        #expect(c.commandHotkeys["ai:self_modify"] == nil)
    }
}

@Suite struct CommandTests {
    @Test func symbolsDefaultAndParse() throws {
        #expect(Config.standard.commandSymbols["raymarch:restart"] == "arrow.clockwise")
        let c = try Config.parse("[commands.symbols]\n\"raymarch:restart\" = \"↻\"")
        #expect(c.commandSymbols["raymarch:restart"] == "↻" && c.commandSymbols["pick_color"] == "eyedropper")
        #expect(throws: (any Error).self) { try Config.parse("[commands.symbols]\nreload_config = 1") }
    }

    @Test func rankMixesKinds() {
        let names = ["Reload Config", "Reminders", "Clipboard History"]
        #expect(Fuzzy.rank("rel", names, limit: 5) { $0 } == ["Reload Config"])
        #expect(Fuzzy.rank("", names, limit: 5) { $0 }.isEmpty)
    }
}

@Suite struct UsageTests {
    let t0 = Date(timeIntervalSince1970: 1_000_000)

    @Test func decaysAndAccumulates() {
        var u = UsageStats()
        u.record("a", at: t0); u.record("a", at: t0)
        #expect(u.value("a", at: t0) == 2)
        #expect(abs(u.value("a", at: t0 + UsageStats.halfLife) - 1) < 1e-9)
        #expect(u.value("missing", at: t0) == 0)
        u.prune(at: t0 + 30 * 24 * 3600)
        #expect(u.records.isEmpty)
    }

    @Test func countsStayAndOldFilesHaveNone() throws {
        var u = UsageStats()
        u.record("command:a", at: t0); u.record("command:a", at: t0); u.record("app:/b", at: t0)
        u.prune(at: t0 + 300 * 24 * 3600)
        #expect(u.records.isEmpty)
        #expect(u.count("command:a") == 2)
        #expect(u.count("app:/b") == 1)
        #expect(u.count("never") == 0)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("usage-\(UUID().uuidString).json")
        try u.save(to: url)
        #expect(try UsageStats.load(from: url).count("command:a") == 2)
        try Data(#"{"records":{}}"#.utf8).write(to: url)
        #expect(try UsageStats.load(from: url).counts.isEmpty)
    }

    @Test func frequentBeatsRareRecentBeatsOld() {
        var u = UsageStats()
        for _ in 0..<5 { u.record("often", at: t0) }
        u.record("old", at: t0 - 10 * 24 * 3600)
        u.record("recent", at: t0)
        let order = u.sorted(["never", "old", "recent", "often"], at: t0) { $0 }
        #expect(order == ["often", "recent", "old", "never"])
    }

    @Test func boostReordersWithinTierOnly() {
        var u = UsageStats()
        for _ in 0..<10 { u.record("Safari", at: t0) }
        let names = ["Slack", "Safari", "System Settings"]
        let ranked = Fuzzy.rank("s", names, limit: 3, name: { $0 }) { u.boost($0, at: t0) }
        #expect(ranked.first == "Safari")
        // An exact prefix still beats a heavily used substring match.
        let r2 = Fuzzy.rank("set", ["Settings", "Reset Tool"], limit: 2, name: { $0 }) { $0 == "Reset Tool" ? 899 : 0 }
        #expect(r2.first == "Settings")
    }
}

@Suite struct ColorTests {
    @Test func formats() {
        let c = PickedColor(r: 167 / 255, g: 192 / 255, b: 128 / 255)
        #expect(ColorFormat.hex.string(c) == "#A7C080")
        #expect(ColorFormat.rgb.string(c) == "rgb(167, 192, 128)")
        #expect(ColorFormat.hsl.string(c) == "hsl(83, 34%, 63%)")
        #expect(ColorFormat.hsl.string(PickedColor(r: 0, g: 0, b: 0)) == "hsl(0, 0%, 0%)")
    }

    @Test func historyDedupesNewestFirst() {
        var h = ColorHistory(limit: 2)
        let red = PickedColor(r: 1, g: 0, b: 0), blue = PickedColor(r: 0, g: 0, b: 1)
        h.add(red); h.add(blue); h.add(red)
        #expect(h.entries == [red, blue])
        h.add(PickedColor(r: 0, g: 1, b: 0))
        #expect(h.entries.count == 2 && h.entries[1] == red)
    }

    @Test func config() throws {
        #expect(Config.standard.colorPicker.hotkey == nil)
        let c = try Config.parse("[color_picker]\nhotkey = \"alt+c\"\nformat = \"RGB\"")
        #expect(c.colorPicker.format == .rgb && c.colorPicker.hotkey != nil)
        #expect(throws: (any Error).self) { try Config.parse("[color_picker]\nformat = \"cmyk\"") }
    }
}

@Suite struct DictionaryTextTests {
    let happy = "happy hap·py | ˈhapē | adjective (happier | ˈhapēər |) (, happiest | ˈhapēist |) 1 feeling or showing pleasure or contentment: Melissa came in looking happy | [with clause] : we're happy. • [attributive] used in greetings: happy birthday!. 2 (happy about) having a sense of confidence in or satisfaction with: I was never very happy about it. 3 [attributive] fortunate and convenient: he had the happy knack. PHRASES as happy as a clam extremely happy. ORIGIN Middle English: from the noun hap1 + -y1."

    @Test func definitions() {
        let d = DictionaryText.definitions(happy)
        #expect(d.map(\.text) == [
            "feeling or showing pleasure or contentment",
            "used in greetings",
            "(happy about) having a sense of confidence in or satisfaction with",
            "fortunate and convenient",
        ])
        #expect(d.allSatisfy { $0.partOfSpeech == "adjective" })
        #expect(DictionaryText.origin(happy) == "Middle English: from the noun hap1 + -y1")
    }

    @Test func unnumberedAndMultiplePartsOfSpeech() {
        let s = DictionaryText.definitions("serendipity ser·en·dip·i·ty | ˌserənˈdipədē | noun the occurrence of events by chance: a fortunate stroke. ORIGIN 1754: coined by Horace Walpole.")
        #expect(s == [Sense(partOfSpeech: "noun", text: "the occurrence of events by chance", examples: ["a fortunate stroke"])])
        let run = DictionaryText.definitions("run | rən | verb 1 move at a speed faster than a walk: he ran. 2 pass or slide: we ran the cable. noun 1 an act of running: a cross-country run.")
        #expect(run.map(\.partOfSpeech) == ["verb", "verb", "noun"])
    }

    @Test func examplesLabelsAndOutline() {
        let d = DictionaryText.definitions(happy)
        #expect(d[0].examples == ["Melissa came in looking happy", "we're happy"])
        #expect(d[1].examples == ["happy birthday!"])
        #expect(DictionaryText.label("adjective") == "adj." && DictionaryText.label("noun") == "n.")
        #expect(DictionaryText.label("odd") == "odd" && DictionaryText.label(nil) == nil)
        let run = DictionaryText.definitions("run | rən | verb 1 move at a speed faster than a walk: he ran. 2 pass or slide: we ran the cable. noun an act of running: a cross-country run.")
        #expect(DictionaryText.outline(run) == "verb\n1  move at a speed faster than a walk\n2  pass or slide\n\nnoun\nan act of running")
        #expect(DictionaryText.outline([]) == "")
    }

    @Test func synonyms() {
        let t = "happy adjective 1 Melissa came in looking happy. contented, content, cheerful; informal chirpy. ANTONYMS sad. 2 we will be happy to advise you. willing, glad, ready. ANTONYMS unwilling. "
        #expect(DictionaryText.synonyms(t).map(\.text) == ["contented, content, cheerful; informal chirpy", "willing, glad, ready"])
        let one = DictionaryText.synonyms("serendipity noun innovation may be the result of pure serendipity. chance, happy chance, fluke. ")
        #expect(one == [Sense(partOfSpeech: "noun", text: "chance, happy chance, fluke")])
    }
}

@Suite struct AppShortcutTests {
    @Test func parsesCaseInsensitively() throws {
        #expect(Config.standard.appShortcuts.isEmpty)
        let c = try Config.parse("[apps.shortcuts]\nHelium = \"⌥ W\"\n\"DaVinci Resolve\" = \"hyper V\"")
        #expect(c.appShortcuts == ["helium": "⌥ W", "davinci resolve": "hyper V"])
        #expect(throws: (any Error).self) { try Config.parse("[apps.shortcuts]\nHelium = 1") }
    }
}

@Suite struct ShortcutImportTests {
    @Test func aerospaceBindings() {
        let toml = """
        [mode.main.binding]
        alt-1 = 'workspace ONE'
        alt-a = 'exec-and-forget /bin/bash -lc "$HOME/scripts/home.sh --repair GHOSTTY dev.herdr.app"'
        alt-shift-slash = 'exec-and-forget open -a "Google Chrome"'
        cmd-alt-ctrl-shift-f = ['exec-and-forget open -b com.figma.Desktop', 'mode main']
        [mode.service.binding]
        s = 'exec-and-forget open -a Safari'
        [[on-window-detected]]
        if.app-id = 'com.apple.mail'
        """
        #expect(ShortcutImport.aerospace(toml) == [
            ImportedShortcut(target: .bundleID("dev.herdr.app"), keys: ["⌥", "A"], source: .aerospace),
            ImportedShortcut(target: .name("Google Chrome"), keys: ["⌥", "⇧", "/"], source: .aerospace),
            ImportedShortcut(target: .bundleID("com.figma.Desktop"), keys: ["Hyper", "F"], source: .aerospace),
        ])
    }

    @Test func skhdBindings() {
        let rc = "# comment\nalt - t : open -a Terminal\ncmd + shift - return : open -b com.mitchellh.ghostty\nalt - h : yabai -m window --focus west"
        #expect(ShortcutImport.skhd(rc) == [
            ImportedShortcut(target: .name("Terminal"), keys: ["⌥", "T"], source: .skhd),
            ImportedShortcut(target: .bundleID("com.mitchellh.ghostty"), keys: ["⇧", "⌘", "↩"], source: .skhd),
        ])
    }

    @Test func resolvePrefersManualThenNameThenBundle() {
        let apps = [AppEntry(name: "Herdr", path: "/A/Herdr.app"), AppEntry(name: "Safari", path: "/A/Safari.app"),
                    AppEntry(name: "Mail", path: "/A/Mail.app")]
        let imported = [ImportedShortcut(target: .bundleID("dev.herdr.app"), keys: ["⌥", "A"]),
                        ImportedShortcut(target: .name("safari"), keys: ["⌥", "S"]),
                        ImportedShortcut(target: .bundleID("com.apple.mail"), keys: ["⌥", "M"])]
        let ids = ["/A/Herdr.app": "dev.herdr.app", "/A/Mail.app": "com.apple.mail"]
        let r = ShortcutImport.resolve(imported, manual: ["mail": "hyper ⌃⌥ M"], apps: apps) { ids[$0] }
        #expect(r["/A/Herdr.app"] == ["⌥", "A"])
        #expect(r["/A/Safari.app"] == ["⌥", "S"])
        #expect(r["/A/Mail.app"] == ["Hyper", "⌃", "⌥", "M"])
        let s = ShortcutImport.suggestions(imported.map { var i = $0; i.source = .aerospace; return i },
                                           manual: ["mail": "hyper ⌃⌥ M"], apps: apps) { ids[$0] }
        #expect(s["/A/Safari.app"]?.source == .aerospace && s["/A/Mail.app"]?.source == .manual)
        #expect(ShortcutSource.aerospace.appBundleID == "bobko.aerospace" && ShortcutSource.manual.appBundleID == nil)
    }
}

@Suite struct AccentTests {
    @Test func accentAndDefaultSymbols() throws {
        let c = Config.standard
        #expect(c.commandSymbols["pick_color"] == "eyedropper" && c.commandSymbols["dictionary:search"] == "book")
        let user = try Config.parse("[appearance]\naccent = \"#ff0000\"\n[commands.symbols]\npick_color = \"🎨\"")
        #expect(user.appearance.accent.r == 1 && user.commandSymbols["pick_color"] == "🎨")
        #expect(user.commandSymbols["dictionary:search"] == "book")
    }

    @Test func symbolsColorFallsBackToAccent() throws {
        #expect(Config.standard.appearance.symbols == Config.standard.appearance.accent && Config.standard.liveReload)
        let user = try Config.parse("live_reload = false\n[appearance]\nsymbols = \"#ffffff\"")
        #expect(user.appearance.symbols == (try RGBA(hex: "#ffffff")) && !user.liveReload)
    }
}

@Suite struct HotkeyWritingTests {
    @Test func comboNamesAndSymbols() throws {
        let c = try KeyCombo(parsing: "cmd+shift+alt+k")
        #expect(c.configString == "alt+shift+cmd+k")
        #expect(c.symbols == ["⌥", "⇧", "⌘", "K"])
        #expect(try KeyCombo(parsing: "ctrl+enter").configString == "ctrl+return")
        #expect(try KeyCombo(parsing: "cmd+space").symbols == ["⌘", "Space"])
        #expect(try KeyCombo(parsing: "f5").isFunctionKey && !(try KeyCombo(parsing: "f").isFunctionKey))
    }

    @Test func writerAddsReplacesAndRemoves() throws {
        let base = "# top\nhotkey = \"cmd+space\"\n\n[hotkeys.apps]\nSafari = \"alt+s\"\n\n# next section\n[keybinds]\nclose = [\"escape\"]\n"
        let added = ConfigWriter.set(base, table: "hotkeys.apps", key: "Visual Studio Code", value: "alt+v")
        #expect(added.contains("Safari = \"alt+s\"\n\"Visual Studio Code\" = \"alt+v\"\n\n# next section"))
        let replaced = ConfigWriter.set(added, table: "hotkeys.apps", key: "Safari", value: "ctrl+s")
        #expect(replaced.contains("Safari = \"ctrl+s\"") && !replaced.contains("alt+s"))
        let removed = ConfigWriter.set(replaced, table: "hotkeys.apps", key: "Safari", value: nil)
        #expect(!removed.contains("Safari"))
        let c = try Config.parse(removed)
        #expect(c.appHotkeys["Visual Studio Code"] == (try KeyCombo(parsing: "alt+v")))
    }

    @Test func writerAppendsMissingTable() throws {
        let text = ConfigWriter.set("hotkey = \"alt+space\"", table: "hotkeys.commands", key: "pick_color", value: "alt+c")
        #expect(text == "hotkey = \"alt+space\"\n\n[hotkeys.commands]\npick_color = \"alt+c\"\n")
        #expect(try Config.parse(text).commandHotkeys["pick_color"] != nil)
    }

    @Test func actionKeybindDefaults() {
        let k = Config.standard.keybinds
        #expect(k.actions.first?.configString == "cmd+k" && k.setHotkey.first?.configString == "cmd+h")
        #expect(k.forceQuit.first?.configString == "cmd+f" && k.quit.first?.configString == "cmd+q")
        #expect(k.restart.first?.configString == "cmd+r")
        #expect(k.zoomIn.map(\.configString) == ["cmd+=", "shift+cmd+="])
        #expect(k.zoomOut.first?.configString == "cmd+-" && k.zoomReset.first?.configString == "cmd+0")
        #expect(Config.standard.appearance.actionsMenu == "right")
        #expect(Config.standard.appearance.actionsSearch)
    }

    @Test func actionSearch() {
        let titles = ["Open", "Set Hotkey", "Copy Password", "Quit", "Force Quit"]
        #expect(ActionSearch.matching("", in: titles) == [0, 1, 2, 3, 4])
        #expect(ActionSearch.matching("  ", in: titles) == [0, 1, 2, 3, 4])
        #expect(ActionSearch.matching("quit", in: titles) == [3, 4])
        #expect(ActionSearch.matching("hot", in: titles) == [1])
        #expect(ActionSearch.matching("zzz", in: titles).isEmpty)
    }
}

@Suite struct ReminderComboTests {
    @Test func capsToCombos() throws {
        #expect(ShortcutImport.combo(forKeys: ["⌥", "A"]) == KeyCombo(keyCode: 0, modifiers: [.option]))
        #expect(ShortcutImport.combo(forKeys: ["Hyper", "F"]) ==
                KeyCombo(keyCode: 3, modifiers: [.control, .option, .shift, .command]))
        #expect(ShortcutImport.combo(forKeys: ["⇧", "⌘", "↩"]) == KeyCombo(keyCode: 36, modifiers: [.shift, .command]))
        #expect(ShortcutImport.combo(forKeys: ["⌥", "/"])?.keyCode == 44)
        #expect(ShortcutImport.combo(forKeys: ["Fn", "A"]) == nil)
    }
}

@Suite struct BrewTests {
    @Test func installArgsFromQuery() {
        let wget = Brew.command(fromQuery: "brew install wget")
        #expect(wget?.action == .install && wget?.args == ["wget"])
        let cask = Brew.command(fromQuery: "Brew  Install --cask firefox ")
        #expect(cask?.args == ["--cask", "firefox"])
        #expect(Brew.command(fromQuery: "brew install ") == nil)
        #expect(Brew.command(fromQuery: "brew uninstall wget")?.action == .uninstall)
        #expect(Brew.command(fromQuery: "brew rm wget")?.action == .uninstall)
        #expect(Brew.command(fromQuery: "brew upgrade")?.action == .upgrade)
        #expect(Brew.command(fromQuery: "brew upgrade wget")?.args == ["wget"])
        #expect(Brew.command(fromQuery: "brew outdated") == nil)
        #expect(Brew.Action.uninstall.ongoing == "Uninstalling" && Brew.Action.install.past == "Installed")
        #expect(Brew.Action.upgrade.ongoing == "Upgrading" && Brew.Action.upgrade.past == "Upgraded")
    }

    @Test func statusLines() {
        #expect(Brew.status(forLine: "==> Downloading https://ghcr.io/v2/homebrew/core/wget/blobs/sha256:abc") == "Downloading wget")
        #expect(Brew.status(forLine: "==> Pouring wget--1.24.5.arm64_sonoma.bottle.tar.gz") == "Pouring wget")
        #expect(Brew.status(forLine: "🍺  /opt/homebrew/Cellar/wget/1.24.5: 92 files, 4.5MB") == "Installed wget 1.24.5 (92 files, 4.5MB)")
        #expect(Brew.status(forLine: "Error: No available formula with the name \"nope\".") == "No available formula with the name \"nope\".")
        #expect(Brew.status(forLine: "Uninstalling /opt/homebrew/Cellar/wget/1.24.5... (92 files, 4.5MB)") == "Removed wget 1.24.5 (92 files, 4.5MB)")
        #expect(Brew.isError("Error: x") && !Brew.isError("Warning: x"))
        #expect(Brew.status(forLine: "  some progress  ") == nil)
    }
}

@Suite struct HyperCapTests {
    @Test func allFourModifiersShowAsHyper() throws {
        #expect(try KeyCombo(parsing: "ctrl+alt+shift+cmd+f").symbols == ["Hyper", "F"])
    }
}
