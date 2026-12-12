import Foundation

public struct ScriptCommand: Equatable, Sendable {
    public static let prefix = "script:"

    public enum Output: String, CaseIterable, Sendable {
        case silent, copy, paste, show, notify
    }

    public let name: String
    public let run: String
    public let symbol: String?
    public let argument: String?
    public let output: Output
    public let cwd: String?
    public let timeout: TimeInterval
    public let confirm: Bool
    public internal(set) var executablePath: String? = nil

    /// Quotes the expansion as one shell word. The query itself stays out of the shell source.
    var shellCommand: String { run.replacingOccurrences(of: "{query}", with: "\"${RAYMARCH_QUERY}\"") }

    static func parse(_ value: TOMLValue?) throws -> [String: ScriptCommand] {
        guard let value else { return [:] }
        guard let scripts = value.table else { throw ConfigError("'scripts' must be a table") }
        var commands: [String: ScriptCommand] = [:]
        for id in scripts.keys.sorted() {
            let path = "scripts.\(id)"
            guard !id.isEmpty, id.utf8.allSatisfy({
                (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
            }) else {
                throw ConfigError("'\(path)' has an invalid id. Use letters, digits, '_' or '-'")
            }
            guard let table = scripts[id]?.table else { throw ConfigError("'\(path)' must be a table") }

            let keys: Set<String> = ["name", "run", "symbol", "argument", "output", "cwd", "timeout", "confirm"]
            if let unknown = table.keys.sorted().first(where: { !keys.contains($0) }) {
                throw ConfigError("unknown script setting '\(path).\(unknown)'")
            }

            func read<T>(_ key: String, as field: KeyPath<TOMLValue, T?>, expected: String) throws -> T? {
                guard let value = table[key] else { return nil }
                guard let result = value[keyPath: field] else {
                    throw ConfigError("'\(path).\(key)' must be \(expected)")
                }
                return result
            }

            func string(_ key: String) throws -> String? {
                guard let value = try read(key, as: \.string, expected: "a string") else { return nil }
                guard !value.contains("\0"), !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw ConfigError("'\(path).\(key)' must be a non-empty string without null characters")
                }
                return value
            }

            guard let run = try string("run") else { throw ConfigError("missing '\(path).run'") }
            let outputName = try string("output") ?? "silent"
            guard let output = Output(rawValue: outputName) else {
                let choices = Output.allCases.map(\.rawValue).joined(separator: ", ")
                throw ConfigError("'\(path).output' must be one of \(choices)")
            }
            let timeout = try read("timeout", as: \.double, expected: "a number of seconds") ?? 30
            guard timeout.isFinite, timeout > 0 else {
                throw ConfigError("'\(path).timeout' must be a finite number greater than zero")
            }

            commands[id] = try ScriptCommand(name: string("name") ?? id, run: run, symbol: string("symbol"),
                                             argument: string("argument"), output: output, cwd: string("cwd"),
                                             timeout: timeout, confirm: read("confirm", as: \.bool, expected: "a boolean") ?? false)
        }
        return commands
    }
}
