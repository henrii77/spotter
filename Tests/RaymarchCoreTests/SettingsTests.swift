import Testing
@testable import RaymarchCore

@Suite struct SettingsTests {
    @Test func listsDefaultsInOrderWithDocs() throws {
        let s = try SettingsCatalog.list(user: "[appearance]\nfont_size = 20\n[hotkeys.apps]\nSafari = \"alt+s\"")
        #expect(s.first?.path == "hotkey")
        let size = try #require(s.first { $0.path == "appearance.font_size" })
        #expect(size.value == .int(20) && size.defaultValue == .int(14) && size.isSet)
        let expanded = try #require(s.first { $0.path == "search.expanded" })
        #expect(expanded.doc.contains("list every app") && !expanded.isSet)
        #expect(s.first { $0.path == "appearance.font" }?.doc.contains("system font") == true)
        #expect(s.contains { $0.path == "hotkeys.apps.Safari" && $0.defaultValue == nil })
        #expect(s.first { $0.path == "search.paths" }?.typeName == "list of text")
    }

    @Test func parsesTypedValues() {
        #expect(SettingsCatalog.parse("Menlo", like: .string("x")) == .string("Menlo"))
        #expect(SettingsCatalog.parse("18", like: .double(16)) == .double(18))
        #expect(SettingsCatalog.parse("big", like: .int(1)) == nil)
        #expect(SettingsCatalog.parse("[\"~\", \"/tmp\"]", like: .array([])) == .array([.string("~"), .string("/tmp")]))
        #expect(SettingsCatalog.literal(.array([.string("a"), .int(2)])) == "[\"a\", 2]")
    }

    @Test func describesKindsOfValues() throws {
        let s = try SettingsCatalog.list(user: "")
        func find(_ p: String) throws -> Setting { try #require(s.first { $0.path == p }) }
        #expect(try find("appearance.actions_menu").choices == ["left", "right"])
        #expect(try find("icon.style").choices?.contains("eye_dark") == true)
        #expect(try find("search.paths").items?.contains("~/Applications") == true)
        #expect(try find("appearance.accent").isColor && find("appearance.symbols").isColor)
        #expect(try !find("appearance.font").isColor)
        #expect(SettingsCatalog.display(.array([.string("a"), .string("b")])) == "a, b")
        #expect(SettingsCatalog.display(.string("")) == "(empty)")
        #expect(SettingsCatalog.editText(.string("")) == "")
        // Every choice's default is one of its choices.
        for (path, options) in SettingsCatalog.choices {
            #expect(options.contains(try find(path).value.string ?? ""), "\(path)")
        }
    }

    @Test func applyRejectsWhatWouldNotLoad() throws {
        let s = try SettingsCatalog.list(user: "")
        let accent = try #require(s.first { $0.path == "appearance.accent" })
        #expect(throws: (any Error).self) { try SettingsCatalog.apply("", accent, literal: "\"#12\"") }
        let text = try SettingsCatalog.apply("", accent, literal: "\"#112233\"")
        #expect(try TOMLParser.parse(text)["appearance"]?["accent"] == .string("#112233"))
        let menu = try #require(s.first { $0.path == "appearance.actions_menu" })
        #expect(throws: (any Error).self) { try SettingsCatalog.apply("", menu, literal: "\"up\"") }
    }

    /// Writing any setting back, flipped or as it is, into a config like the defaults keeps it loading.
    @Test func everyDefaultSettingWritesCleanly() throws {
        let base = Config.defaultTOML
        for s in try SettingsCatalog.list(user: base) {
            let literal = s.value.bool.map { $0 ? "false" : "true" } ?? SettingsCatalog.literal(s.value)
            let text = ConfigWriter.set(base, table: s.header, key: s.key, literal: literal)
            let back = try SettingsCatalog.list(user: text).first { $0.path == s.path }
            #expect(back?.value == (s.value.bool.map { .bool(!$0) } ?? s.value), "\(s.path)")
            _ = try TOMLParser.parse(ConfigWriter.set(base, table: s.header, key: s.key, literal: nil))
        }
    }

    @Test func writerHandlesRootAndMultilineValues() throws {
        let text = "# top\nhotkey = \"alt+space\"\n\n[search]\npaths = [\n  \"/A\",\n  \"/B\",\n]\nmax_depth = 2\n"
        let a = ConfigWriter.set(text, table: "search", key: "paths", literal: "[\"~\"]")
        #expect(try TOMLParser.parse(a)["search"]?["paths"] == .array([.string("~")]))
        #expect(try TOMLParser.parse(a)["search"]?["max_depth"] == .int(2))
        let b = ConfigWriter.set(text, table: nil, key: "launch_at_login", literal: "false")
        #expect(try TOMLParser.parse(b)["launch_at_login"] == .bool(false))
        let c = ConfigWriter.set(text, table: nil, key: "hotkey", literal: "\"cmd+space\"")
        #expect(try TOMLParser.parse(c)["hotkey"] == .string("cmd+space"))
        let d = ConfigWriter.set(text, table: "search", key: "paths", literal: nil)
        #expect(try TOMLParser.parse(d)["search"]?["paths"] == nil)
        let e = ConfigWriter.set("", table: nil, key: "hotkey", literal: "\"x\"")
        #expect(try TOMLParser.parse(e)["hotkey"] == .string("x"))
    }
}
