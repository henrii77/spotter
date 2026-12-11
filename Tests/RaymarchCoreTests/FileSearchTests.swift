import Foundation
import Testing
@testable import RaymarchCore

@Suite struct FileSearchTests {
    @Test func queries() {
        #expect(FileSearch.query(for: "  ") == nil)
        #expect(FileSearch.query(for: "inv 2024") ==
            "kMDItemFSName == \"inv*\"cdw && kMDItemFSName == \"2024*\"cdw && kMDItemContentType != \"com.apple.application-bundle\"")
        #expect(FileSearch.escape("a\"b*c") == "a\\\"b\\*c")
    }

    @Test func noise() {
        let ex: Set = ["Library", "node_modules"]
        #expect(FileSearch.isNoise("/Users/me/Library/Caches/x.txt", excluded: ex))
        #expect(FileSearch.isNoise("/Users/me/p/.build/x.o", excluded: ex))
        #expect(FileSearch.isNoise("/Users/me/p/node_modules/a/README.md", excluded: ex))
        #expect(!FileSearch.isNoise("/Users/me/Documents/README.md", excluded: ex))
    }

    @Test func unindexedFolders() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        for path in ["Notes/Invoice-2024.pdf", "Library/Invoice-2024.pdf", ".private/Invoice-2024.pdf"] {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data().write(to: url)
        }
        let scopes = [root.path, root.appendingPathComponent("Notes").path]
        let matches = FileSearch.scan(for: "inv 2024", scopes: scopes, excluded: ["Library"], limit: 8) { false }
        #expect(matches.count == 1)
        #expect(matches.first?.path.hasSuffix("/" + root.lastPathComponent + "/Notes/Invoice-2024.pdf") == true)
        #expect(FileSearch.scan(for: "inv", scopes: scopes, excluded: [], limit: 8) { true }.isEmpty)
    }

    @Test func ranking() {
        let old = Date(timeIntervalSince1970: 0), new = Date()
        let hits = [FileSearch.Hit(path: "/a/my-report.pdf", lastUsed: new, modified: new),
                    FileSearch.Hit(path: "/a/report-old.pdf", lastUsed: old, modified: old),
                    FileSearch.Hit(path: "/a/report.pdf", lastUsed: old, modified: old)]
        #expect(FileSearch.rank(hits, for: "rep").map(\.name) == ["report.pdf", "report-old.pdf", "my-report.pdf"])
    }

    @Test func wordStarts() {
        #expect(FileSearch.matches("Invoice-2024.pdf", "inv 2024"))
        #expect(FileSearch.matches("my-report.pdf", "rep"))
        #expect(FileSearch.matches("ScreenshotExtension.swift", "screen"))
        #expect(FileSearch.matches("ScreenshotExtension.swift", "ext"))
        #expect(!FileSearch.matches("prepare.txt", "rep"))
        #expect(FileSearch.folder(of: "/Users/me/Documents/a.txt", home: "/Users/me") == "~/Documents")
        #expect(FileSearch.folder(of: "/tmp/a.txt", home: "/Users/me") == "/tmp")
    }
}
