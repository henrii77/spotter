import Foundation
import Testing
@testable import RaymarchCore

@Suite struct CodexSessionIndexTests {
    private let first = UUID(), second = UUID()

    private func entry(_ id: UUID, _ name: String) -> String {
        "{\"id\":\"\(id)\",\"thread_name\":\"\(name)\"}\n"
    }

    @Test func exactTitleBeforeSessionSuffix() throws {
        let index = entry(first, "Work") + entry(second, "Work | spotter")
        #expect(try CodexSessionIndex.lookup("Work | spotter", sessionLabel: "spotter", in: Data(index.utf8)) == second)
    }

    @Test func usesLatestNameAndMatchingSuffix() throws {
        let index = Data((entry(first, "Old") + entry(first, "Work")).utf8)
        #expect(try CodexSessionIndex.lookup("Work | spotter", sessionLabel: "spotter", in: index) == first)
        #expect(try CodexSessionIndex.lookup("Old", sessionLabel: "spotter", in: index) == nil)
        #expect(try CodexSessionIndex.lookup("Work | elsewhere", sessionLabel: "spotter", in: index) == nil)
    }

    @Test func folderCanDifferFromRexSession() throws {
        let index = Data(entry(first, "Commit and push Spotter changes").utf8)
        let title = "Commit and push Spotter changes | plate-ocr"
        #expect(try CodexSessionIndex.lookup(title, sessionLabel: "iomni", cwd: "/projects/plate-ocr", in: index) == first)
        #expect(try CodexSessionIndex.lookup(title, sessionLabel: "iomni", cwd: "/projects/other", in: index) == nil)
    }

    @Test func rejectsDuplicateFolderMatches() {
        let index = Data((entry(first, "Work") + entry(second, "Work")).utf8)
        #expect(throws: CodexSessionIndex.LookupError.ambiguous) {
            try CodexSessionIndex.lookup("Work | plate-ocr", sessionLabel: "iomni", cwd: "/projects/plate-ocr", in: index)
        }
    }

    @Test func rejectsSharedTitle() {
        let index = Data((entry(first, "Work") + entry(second, "Work")).utf8)
        #expect(throws: CodexSessionIndex.LookupError.ambiguous) {
            try CodexSessionIndex.lookup("Work | spotter", sessionLabel: "spotter", in: index)
        }
    }
}
