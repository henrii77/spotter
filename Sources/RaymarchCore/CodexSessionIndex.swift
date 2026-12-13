import Foundation

public enum CodexSessionIndex {
    public enum LookupError: Error { case ambiguous }

    public static func lookup(_ name: String, sessionLabel: String, cwd: String? = nil, in data: Data) throws -> UUID? {
        struct Entry: Decodable { let id: UUID; let thread_name: String }
        var names: [UUID: String] = [:]
        let decoder = JSONDecoder()
        for line in data.split(separator: 10) {
            if let entry = try? decoder.decode(Entry.self, from: line) { names[entry.id] = entry.thread_name }
        }
        var candidates = [name]
        let folder = cwd.map { URL(fileURLWithPath: $0).lastPathComponent }
        for label in [folder, sessionLabel].compactMap({ $0 }) where !label.isEmpty {
            let suffix = " | " + label
            if name.hasSuffix(suffix) {
                candidates.append(String(name.dropLast(suffix.count)))
                break
            }
        }
        for candidate in candidates {
            let matches = names.filter { $0.value == candidate }
            if matches.count > 1 { throw LookupError.ambiguous }
            if let match = matches.first { return match.key }
        }
        return nil
    }
}
