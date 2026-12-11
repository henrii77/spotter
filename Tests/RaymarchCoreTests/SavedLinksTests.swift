import Foundation
import Testing
@testable import RaymarchCore

@Suite struct SavedLinksTests {
    @Test func addsNewestFirstWithoutDuplicates() {
        var links = SavedLinks()
        links.add("https://example.com")
        links.add("https://github.com/apple/swift")
        links.add("https://example.com")
        #expect(links.entries == ["https://example.com", "https://github.com/apple/swift"])
        #expect(links.contains("https://example.com"))
        links.remove("https://example.com")
        #expect(links.entries == ["https://github.com/apple/swift"])
    }

    @Test func matchesTypedText() {
        let links = SavedLinks(entries: ["https://www.example.com/docs", "https://github.com/apple/swift", "http://localhost:3000"])
        #expect(links.matching("git") == ["https://github.com/apple/swift"])
        #expect(links.matching("exam") == ["https://www.example.com/docs"])
        #expect(links.matching("swift") == ["https://github.com/apple/swift"])
        #expect(links.matching("").isEmpty)
        #expect(links.matching("zzzz").isEmpty)
    }

    @Test func savesAndLoads() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("raymarch-links-\(UUID().uuidString)/links.json")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        #expect(try SavedLinks.load(from: url).entries.isEmpty)
        var links = SavedLinks()
        links.add("https://example.com")
        try links.save(to: url)
        #expect(try SavedLinks.load(from: url).entries == ["https://example.com"])
    }

    @Test func aliases() throws {
        var links = SavedLinks()
        links.add("https://github.com", alias: "gh")
        links.add("https://example.com")
        #expect(links.aliases == ["https://github.com": "gh"])
        #expect(links.link(aliased: "GH ") == "https://github.com")
        #expect(links.link(aliased: "g") == nil)
        #expect(links.matching("gh") == ["https://github.com"])
        links.add("https://example.com", alias: "zz")
        #expect(links.matching("zz") == ["https://example.com"])
        #expect(links.matching("zz", aliases: false).isEmpty)
        // A plain add keeps the alias; an alias moves from the link that had it.
        links.add("https://github.com")
        #expect(links.aliases["https://github.com"] == "gh")
        links.add("https://example.com", alias: "Gh")
        #expect(links.aliases == ["https://example.com": "Gh"])
        links.remove("https://example.com")
        #expect(links.aliases.isEmpty)
    }

    @Test func exactAliasIsFirst() {
        var links = SavedLinks()
        links.add("https://mail.example.com", alias: "m")
        links.add("https://maps.example.com")
        #expect(links.matching("m").first == "https://mail.example.com")
        #expect(links.matching("m").count == 2)
    }

    @Test func aliasedText() {
        #expect(SavedLinks.aliased(from: "gh github.com")?.alias == "gh")
        #expect(SavedLinks.aliased(from: "gh github.com")?.url.absoluteString == "https://github.com")
        #expect(SavedLinks.aliased(from: " my mail  https://mail.example.com ")?.alias == "my mail")
        #expect(SavedLinks.aliased(from: "github.com") == nil)
        #expect(SavedLinks.aliased(from: "gh hub") == nil)
    }

    @Test func aliasesPersist() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("raymarch-links-\(UUID().uuidString)/links.json")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        var links = SavedLinks()
        links.add("https://example.com")
        links.add("https://github.com", alias: "gh")
        try links.save(to: url)
        let loaded = try SavedLinks.load(from: url)
        #expect(loaded.entries == ["https://github.com", "https://example.com"])
        #expect(loaded.aliases == ["https://github.com": "gh"])
        // The file without aliases, as older versions wrote it, still loads.
        try Data(#"["https://a.com","https://b.com"]"#.utf8).write(to: url)
        #expect(try SavedLinks.load(from: url).entries == ["https://a.com", "https://b.com"])
        #expect(try Config.parse("").search.linkAliases)
        #expect(try !Config.parse("[search]\nlink_aliases = false").search.linkAliases)
    }

    @Test func clearKeybind() throws {
        #expect(Config.standard.keybinds.clear.isEmpty)
        #expect(Config.standard.keybinds.back.isEmpty)
        #expect(try Config.parse("[keybinds]\nback = [\"escape\"]").keybinds.back == [try KeyCombo(parsing: "escape")])
        #expect(try Config.parse("[keybinds]\nclear = [\"escape\"]").keybinds.clear == [try KeyCombo(parsing: "escape")])
    }

    @Test func setAlias() throws {
        var links = SavedLinks(entries: ["https://a.com", "https://b.com"])
        links.setAlias("b", for: "https://b.com")
        #expect(links.entries == ["https://a.com", "https://b.com"])
        #expect(links.link(aliased: "b") == "https://b.com")
        links.setAlias("B", for: "https://a.com")
        #expect(links.aliases == ["https://a.com": "B"])
        links.setAlias(" ", for: "https://a.com")
        links.setAlias("x", for: "https://none.com")
        #expect(links.aliases.isEmpty)
        #expect(Config.standard.keybinds.setAlias == [try KeyCombo(parsing: "cmd+e")])
        #expect(Config.standard.keybinds.copy == [try KeyCombo(parsing: "cmd+c")])
        // The look that the passwords browser extension gets.
        let theme = Config.standard.appearance.browserTheme(family: "Menlo")
        #expect(theme == ["bg": "#191d29ca", "fg": "#f1f2f6", "dim": "#afb5c2", "accent": "#a8bdf1", "sel": "#b7c9ec29", "border": "#888f9c80",
                          "bw": "1px", "radius": "12px", "size": "12px", "font": "Menlo"])
        #expect(Config.standard.appearance.browserTheme(family: "")["font"] == nil)
        #expect(try RGBA(hex: "#10203080").css == "#10203080")
    }

    @Test func disableCommands() throws {
        #expect(Config.standard.keybinds.disableCommand == [try KeyCombo(parsing: "cmd+d")])
        #expect(Config.standard.disabledCommands.isEmpty)
        // [commands] may come after [commands.symbols], as when Raymarch adds it to a file.
        let text = ConfigWriter.set("[commands.symbols]\npick_color = \"x\"\n", table: "commands", key: "disabled", literal: "[\"keepassxc:search\"]")
        let c = try Config.parse(text)
        #expect(c.disabledCommands == ["keepassxc:search"] && c.commandSymbols["pick_color"] == "x")
    }

    @Test func saveLinkKeybind() throws {
        #expect(Config.standard.keybinds.saveLink == [try KeyCombo(parsing: "cmd+d")])
    }
}
