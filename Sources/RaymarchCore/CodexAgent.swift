import Foundation

public struct CodexAgent: Sendable {
    public let id: String
    public let title: String
    public enum Status: Equatable, Sendable {
        case running, waiting, unread, recent(Date)
    }
    public let status: Status
    public let project: String

    // A separate desktop server owns some turns. The shared daemon synthesizes
    // "interrupted" for them until a completion or cancellation is recorded.
    public static func unfinished(_ turn: [String: Any]) -> Bool {
        guard let status = turn["status"] as? String,
              status == "inProgress" || status == "interrupted",
              turn["startedAt"] is NSNumber,
              turn["completedAt"] is NSNull, turn["durationMs"] is NSNull else { return false }
        return true
    }

    public init?(_ thread: [String: Any], readState: [String: Any]? = nil, externalTurn: Bool = false, includeRecent: Bool = false) {
        guard thread["originator"] as? String == "Codex Desktop",
              let id = thread["id"] as? String, UUID(uuidString: id) != nil,
              let state = thread["status"] as? [String: Any], let type = state["type"] as? String else { return nil }
        if type == "active" {
            status = (state["activeFlags"] as? [String] ?? []).isEmpty ? .running : .waiting
        } else if type == "notLoaded" && externalTurn {
            status = .running
        } else {
            guard type == "idle" || type == "notLoaded" else { return nil }
            // A threadStart marker alone does not indicate an unread turn.
            if let marker = readState?["firstUnread"] as? [String: Any],
               marker["type"] as? String == "turn",
               let turn = marker["turnId"] as? String, !turn.isEmpty {
                status = .unread
            } else if includeRecent, let seconds = thread["updatedAt"] as? Double, seconds > 0 {
                status = .recent(Date(timeIntervalSince1970: seconds))
            } else { return nil }
        }
        project = (thread["cwd"] as? NSString)?.lastPathComponent ?? ""
        self.id = id
        let name = (thread["name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        title = name.isEmpty ? "Codex · " + String(id.prefix(8)) : name
    }
}
