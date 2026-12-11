import Foundation
import Testing
@testable import RaymarchCore

@Suite struct FilenameIndexTests {
    @Test func indexesAndReconcilesConfiguredFolders() async throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let root = base.appendingPathComponent("Files"), cache = base.appendingPathComponent("Cache/index.sqlite")
        let ignored = root.appendingPathComponent("Library")
        try fm.createDirectory(at: ignored, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: base) }
        let nested = root.appendingPathComponent("Notes")
        try fm.createDirectory(at: nested, withIntermediateDirectories: true)
        let original = nested.appendingPathComponent("MyInvoice2024.pdf")
        try Data().write(to: original)
        try Data().write(to: ignored.appendingPathComponent(original.lastPathComponent))
        let policy = FilenameIndex.Policy(roots: [root.standardizedFileURL.path], excluded: ["Library"])
        let stream = AsyncStream<Bool>.makeStream()
        let index = FilenameIndex(policy: policy, url: cache) { stream.continuation.yield($0) }
        defer { index.stop(); stream.continuation.finish() }
        index.start()
        for await ready in stream.stream where ready { break }
        func find(_ query: String) async -> [String] {
            await withCheckedContinuation { continuation in
                index.search(query, limit: 8, cancelled: { false }) { continuation.resume(returning: $0.map(\.name)) }
            }
        }
        #expect(await find("inv 2024") == [original.lastPathComponent])
        let newName = root.appendingPathComponent("MonthlyStatement.txt")
        try fm.moveItem(at: original, to: newName)
        index.update(policy.roots + [nested.path], recursive: false)
        // Scope updates are asynchronous. Wait for the published index to contain the new path.
        for _ in 0..<100 where await find("statement").isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        #expect(await find("statement") == [newName.lastPathComponent])
        #expect(await find("invoice").isEmpty)
    }
}
