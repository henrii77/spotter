import Foundation
import Testing
@testable import RaymarchCore

@Suite struct CodexAgentTests {
    private func thread(_ type: String, flags: [String] = []) -> [String: Any] {
        ["id": UUID().uuidString, "originator": "Codex Desktop", "name": " Fix search ",
         "cwd": "/projects/spotter", "status": ["type": type, "activeFlags": flags],
         "updatedAt": NSNumber(value: 1_800_000_000)]
    }

    @Test func recentsRequireAnIndexedDesktopChatWithATimestamp() throws {
        for type in ["idle", "notLoaded"] {
            var data = thread(type)
            #expect(CodexAgent(data) == nil)
            let chat = try #require(CodexAgent(data, includeRecent: true))
            #expect(chat.status == .recent(Date(timeIntervalSince1970: 1_800_000_000)))
            #expect(chat.title == "Fix search")
            #expect(chat.project == "spotter")
            data["updatedAt"] = nil
            #expect(CodexAgent(data, includeRecent: true) == nil)
        }
        var other = thread("idle")
        other["originator"] = "cli"
        #expect(CodexAgent(other, includeRecent: true) == nil)
    }

    @Test func activeAndUnreadThreadsTakePriorityOverRecents() {
        let state = ["firstUnread": ["type": "turn", "turnId": "turn-1"]]
        for include in [true, false] {
            #expect(CodexAgent(thread("idle"), readState: state, includeRecent: include)?.status == .unread)
            #expect(CodexAgent(thread("active"), includeRecent: include)?.status == .running)
            #expect(CodexAgent(thread("active", flags: ["approval"]), includeRecent: include)?.status == .waiting)
            #expect(CodexAgent(thread("notLoaded"), externalTurn: true, includeRecent: include)?.status == .running)
        }
    }
}
