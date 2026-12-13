import Foundation

enum RexUnreadState {
    static func isUnread(session: String, block: String, completion: String?) -> Bool {
        let app = "com.superlogical.rex" as CFString
        guard CFPreferencesAppSynchronize(app) else { return false }
        let marks = CFPreferencesCopyAppValue("Workspace.unreadMarks" as CFString, app) as? [[String: Any]]
        if marks?.contains(where: { $0["session"] as? String == session && $0["block"] as? String == block }) == true {
            return true
        }

        // Automatic completion alerts have a separate receipt keyed by the pane and status timestamp.
        guard let completion,
              let activity = CFPreferencesCopyAppValue("Workspace.programActivitySeen" as CFString, app) as? [String: [[String: Any]]],
              let alerts = activity["alerted"], let receipts = activity["receipts"] else { return false }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var timestamp = formatter.date(from: completion)
        if timestamp == nil {
            formatter.formatOptions = [.withInternetDateTime]
            timestamp = formatter.date(from: completion)
        }
        guard let timestamp else { return false }
        func matches(_ entry: [String: Any]) -> Bool {
            guard entry["block"] as? String == block, let date = entry["date"] as? Date else { return false }
            // Rex persists milliseconds; its CLI can return additional fractional digits.
            return abs(date.timeIntervalSince(timestamp)) < 0.001
        }
        return alerts.contains(where: matches) && !receipts.contains(where: matches)
    }
}
