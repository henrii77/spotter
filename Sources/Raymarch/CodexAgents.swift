import Foundation
import CryptoKit

/// Read thread metadata from the desktop daemon. Never start a separate server.
struct CodexAgent: Sendable {
    let id: String
    let title: String
    enum Status: String, Sendable {
        case running = "Running", waiting = "Waiting", unread = "Unread"
    }
    let status: Status
    let project: String

    static func scan() async -> [Self] {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(returning: (try? CodexSocket().agents()) ?? [])
            }
        }
    }

    // A separate desktop server owns some turns. The shared daemon synthesizes
    // "interrupted" for them until a completion or cancellation is recorded.
    static func unfinished(_ turn: [String: Any]) -> Bool {
        guard let status = turn["status"] as? String,
              status == "inProgress" || status == "interrupted",
              turn["startedAt"] is NSNumber,
              turn["completedAt"] is NSNull, turn["durationMs"] is NSNull else { return false }
        return true
    }

    init?(_ thread: [String: Any], readState: [String: Any]? = nil, externalTurn: Bool = false) {
        guard thread["originator"] as? String == "Codex Desktop",
              let id = thread["id"] as? String, UUID(uuidString: id) != nil,
              let state = thread["status"] as? [String: Any], let type = state["type"] as? String else { return nil }
        if type == "active" {
            status = (state["activeFlags"] as? [String] ?? []).isEmpty ? .running : .waiting
        } else if type == "notLoaded" && externalTurn {
            status = .running
        } else {
            // Only a completed turn counts. A manual threadStart mark can even be an empty chat.
            guard type == "idle" || type == "notLoaded",
                  let marker = readState?["firstUnread"] as? [String: Any],
                  marker["type"] as? String == "turn",
                  let turn = marker["turnId"] as? String, !turn.isEmpty else { return nil }
            status = .unread
        }
        project = (thread["cwd"] as? NSString)?.lastPathComponent ?? ""
        self.id = id
        let name = (thread["name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        title = name.isEmpty ? "Codex · " + String(id.prefix(8)) : name
    }
}

/// URLSession cannot target a Unix socket. Use the daemon's local WebSocket upgrade
/// and small masked JSON requests, with a single time budget for the entire scan.
private final class CodexSocket {
    private let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    private let deadline = ProcessInfo.processInfo.systemUptime + 1.5
    private var buffer = Data()
    private var sequence = 0
    private enum Failure: Error { case unavailable }

    deinit { if fd >= 0 { close(fd) } }

    func agents() throws -> [CodexAgent] {
        let home = ProcessInfo.processInfo.environment["CODEX_HOME"] ?? NSHomeDirectory() + "/.codex"
        let path = (home + "/app-server-control/app-server-control.sock").utf8CString.map { UInt8(bitPattern: $0) }
        var address = sockaddr_un()
        guard fd >= 0, path.count <= MemoryLayout.size(ofValue: address.sun_path) else { throw Failure.unavailable }
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path) }
        var one: Int32 = 1
        guard setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, 4) == 0,
              fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else { throw Failure.unavailable }
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard connected == 0 || errno == EINPROGRESS else { throw Failure.unavailable }
        let key = Data((0..<16).map { _ in UInt8.random(in: 0...255) }).base64EncodedString()
        let request = "GET / HTTP/1.1\r\nHost: localhost\r\nConnection: Upgrade\r\nUpgrade: websocket\r\nSec-WebSocket-Version: 13\r\nSec-WebSocket-Key: \(key)\r\n\r\n"
        try writeAll(Data(request.utf8))
        let end = Data("\r\n\r\n".utf8)
        while buffer.range(of: end) == nil {
            guard buffer.count < 8192 else { throw Failure.unavailable }
            try receive()
        }
        let header = String(decoding: try take(buffer.range(of: end)!.upperBound), as: UTF8.self)
        let accept = Data(Insecure.SHA1.hash(data: Data((key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").utf8))).base64EncodedString()
        guard header.hasPrefix("HTTP/1.1 101 "), header.contains(accept) else { throw Failure.unavailable }
        _ = try call("initialize", ["clientInfo": ["name": "spotter", "version": "1"],
                                    "capabilities": ["experimentalApi": true]])
        try sendJSON(["method": "initialized", "params": [:] as [String: String]])
        var agents: [CodexAgent] = []
        var seen = Set<String>()
        // Loaded threads include active work that may not be indexed yet.
        var params: [String: Any] = [:]
        repeat {
            let loaded = try call("thread/loaded/list", params)
            for id in loaded["data"] as? [String] ?? [] where !seen.contains(id) {
                let result = try call("thread/read", ["threadId": id, "includeTurns": false])
                if let thread = result["thread"] as? [String: Any],
                   let agent = CodexAgent(thread, readState: result["readState"] as? [String: Any]) {
                    agents.append(agent)
                    seen.insert(agent.id)
                }
            }
            guard let cursor = loaded["nextCursor"] as? String, !cursor.isEmpty else { break }
            params["cursor"] = cursor
        } while true

        // Unloaded completions remain unread. Use the local index, never scan rollout files.
        params = ["limit": 100, "useStateDbOnly": true, "archived": false]
        repeat {
            guard let page = try? call("thread/list", params) else { break }
            let states = page["readStates"] as? [String: Any] ?? [:]
            for thread in page["data"] as? [[String: Any]] ?? [] {
                guard thread["originator"] as? String == "Codex Desktop",
                      let id = thread["id"] as? String, UUID(uuidString: id) != nil, !seen.contains(id) else { continue }
                let state = thread["status"] as? [String: Any]
                let external = state?["type"] as? String == "notLoaded" && hasExternalTurn(id, home: home)
                guard let agent = CodexAgent(thread, readState: states[id] as? [String: Any],
                                             externalTurn: external) else { continue }
                agents.append(agent)
                seen.insert(id)
            }
            guard let cursor = page["nextCursor"] as? String, !cursor.isEmpty else { break }
            params["cursor"] = cursor
        } while true
        return agents.sorted {
            if ($0.status == .unread) != ($1.status == .unread) { return $0.status == .unread }
            return $0.id > $1.id
        }
    }

    private func hasExternalTurn(_ id: String, home: String) -> Bool {
        // A stale unfinished turn after a crash has no writer. Probe the existing
        // writer lock without creating a file or waiting for the desktop app.
        let lock = open(home + "/thread-writer-locks/" + id + ".lock",
                        O_RDONLY | O_SHLOCK | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW)
        if lock >= 0 { close(lock); return false }
        guard errno == EWOULDBLOCK else { return false }
        let params: [String: Any] = ["threadId": id, "limit": 1, "sortDirection": "desc",
                                     "itemsView": "notLoaded"]
        guard let result = try? call("thread/turns/list", params),
              let turn = (result["data"] as? [[String: Any]])?.first else { return false }
        return CodexAgent.unfinished(turn)
    }

    private func call(_ method: String, _ params: [String: Any]) throws -> [String: Any] {
        sequence += 1
        try sendJSON(["id": sequence, "method": method, "params": params])
        while true {
            let frame = try take(2)
            guard frame.first == 0x81, let n = frame.last, n < 128 else { throw Failure.unavailable }
            let size = n < 126 ? UInt64(n) : try take(n == 126 ? 2 : 8).reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
            guard size <= 4_194_304 else { throw Failure.unavailable }
            let object = try JSONSerialization.jsonObject(with: take(Int(size))) as? [String: Any]
            if object?["id"] as? Int == sequence { return object?["result"] as? [String: Any] ?? [:] }
        }
    }

    private func sendJSON(_ object: [String: Any]) throws {
        let payload = try JSONSerialization.data(withJSONObject: object)
        guard payload.count < 65536 else { throw Failure.unavailable }
        let mask = (0..<4).map { _ in UInt8.random(in: 0...255) }
        var frame = Data([0x81])
        if payload.count < 126 { frame.append(128 + UInt8(payload.count)) }
        else { frame.append(contentsOf: [254, UInt8(payload.count >> 8), UInt8(payload.count & 255)]) }
        frame.append(contentsOf: mask)
        for (i, byte) in payload.enumerated() { frame.append(byte ^ mask[i % 4]) }
        try writeAll(frame)
    }

    private func wait(_ events: Int32) throws {
        var item = pollfd(fd: fd, events: Int16(events), revents: 0)
        let remaining = Int32((deadline - ProcessInfo.processInfo.systemUptime) * 1000)
        guard remaining > 0, poll(&item, 1, remaining) > 0 else { throw Failure.unavailable }
    }

    private func writeAll(_ data: Data) throws {
        var sent = 0
        while sent < data.count {
            try wait(POLLOUT)
            let count = data.withUnsafeBytes { write(fd, $0.baseAddress! + sent, data.count - sent) }
            guard count > 0 else { throw Failure.unavailable }
            sent += count
        }
    }

    private func receive() throws {
        try wait(POLLIN)
        var bytes = [UInt8](repeating: 0, count: 8192)
        let count = read(fd, &bytes, bytes.count)
        guard count > 0 else { throw Failure.unavailable }
        buffer.append(contentsOf: bytes.prefix(count))
    }

    private func take(_ count: Int) throws -> Data {
        while buffer.count < count { try receive() }
        defer { buffer.removeFirst(count) }
        return buffer.prefix(count)
    }
}
