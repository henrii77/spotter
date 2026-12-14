import Foundation

/// Spotlight queries for file names, and the ranking of what comes back.
public enum FileSearch {
    /// A Spotlight query matching names with a word starting with each typed word, e.g. "inv 2024" finds
    /// "Invoice-2024.pdf". Word-start matching uses Spotlight's index, unlike a substring match, so it
    /// answers in milliseconds. Apps are left out: the launcher lists those already. nil when nothing is typed.
    public static func query(for text: String) -> String? {
        let words = text.split(whereSeparator: \.isWhitespace).map { escape(String($0)) }.filter { !$0.isEmpty }
        guard !words.isEmpty else { return nil }
        let names = words.map { "kMDItemFSName == \"\($0)*\"cdw" }
        return (names + ["kMDItemContentType != \"com.apple.application-bundle\""]).joined(separator: " && ")
    }

    /// Backslashes the characters Spotlight treats specially inside a quoted value.
    static func escape(_ word: String) -> String {
        var out = ""
        for ch in word {
            if ch == "\"" || ch == "\\" || ch == "*" || ch == "?" { out.append("\\") }
            out.append(ch)
        }
        return out
    }

    /// Whether a path is somewhere people don't keep their own files: hidden folders (and files),
    /// or under a folder named in `excluded` (e.g. "Library", "node_modules").
    public static func isNoise(_ path: String, excluded: Set<String>) -> Bool {
        for part in path.split(separator: "/") where part.hasPrefix(".") || excluded.contains(String(part)) { return true }
        return false
    }

    public struct Hit: Equatable, Sendable {
        public let path: String
        public let lastUsed: Date?
        public let modified: Date?
        public let isDirectory: Bool
        public init(path: String, lastUsed: Date?, modified: Date?, isDirectory: Bool = false) {
            self.isDirectory = isDirectory
            self.path = path
            self.lastUsed = lastUsed
            self.modified = modified
        }
        public var name: String { (path as NSString).lastPathComponent }
    }

    /// Best first: names that start with what was typed, then ones opened most recently, then ones
    /// changed most recently, then shorter names.
    public static func rank(_ hits: [Hit], for text: String) -> [Hit] {
        let typed = text.trimmingCharacters(in: .whitespaces).lowercased()
        guard hits.count > 1 else { return hits }
        let ranked = hits.map { hit in
            let name = hit.name
            return (hit: hit, prefix: name.lowercased().hasPrefix(typed), used: hit.lastUsed ?? .distantPast,
                    modified: hit.modified ?? .distantPast, length: name.count)
        }
        return ranked.sorted { a, b in
            if a.prefix != b.prefix { return a.prefix }
            if a.used != b.used { return a.used > b.used }
            if a.modified != b.modified { return a.modified > b.modified }
            return a.length < b.length
        }.map { $0.hit }
    }

    /// Earlier results are filtered while a new query runs, so the list never blinks.
    public static func matches(_ name: String, _ text: String) -> Bool {
        Query(text).matches(name: name)
    }

    public static func matches(_ hit: Hit, _ text: String, roots: [String]) -> Bool {
        Query(text, roots: roots).matches(name: hit.name, path: hit.path)
    }

    /// Index camel-case and letter/digit boundaries while keeping whole-word prefixes.
    static func indexedWords(_ name: String) -> String {
        var split = ""
        var previous: Character?
        for character in name {
            if let previous, (previous.isLowercase && character.isUppercase) ||
                previous.isNumber != character.isNumber {
                split.append(" ")
            }
            split.append(character)
            previous = character
        }
        return split == name ? name : name + " " + split
    }

    struct Query {
        let terms: [Substring]
        private let foldedTerms: [Substring]
        private let rootPrefixes: [String]

        init(_ text: String, roots: [String] = []) {
            terms = Self.words(text)
            foldedTerms = terms.map { Self.fold(String($0))[...] }
            rootPrefixes = roots.sorted().map { $0.hasSuffix("/") ? $0 : $0 + "/" }
        }

        var searchesFolders: Bool { (2...8).contains(terms.count) }

        func matches(name: String, path: String? = nil) -> Bool {
            let nameWords = Self.words(Self.fold(FileSearch.indexedWords(name)))
            let missing = foldedTerms.filter { term in !nameWords.contains { $0.hasPrefix(term) } }
            if missing.isEmpty { return true }
            guard searchesFolders, missing.count < terms.count, let path,
                  let root = rootPrefixes.first(where: { path.hasPrefix($0) }) else { return false }
            let ancestors = path.dropFirst(root.count).split(separator: "/").dropLast()
            let folderWords = ancestors.flatMap { Self.words(Self.fold(FileSearch.indexedWords(String($0)))) }
            return missing.allSatisfy { term in folderWords.contains { $0.hasPrefix(term) } }
        }

        private static func words(_ text: String) -> [Substring] {
            text.split { !$0.isLetter && !$0.isNumber }
        }

        private static func fold(_ text: String) -> String {
            text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        }
    }

    /// Searches readable folders off the main thread when Spotlight has no usable matches.
    public static func scan(for text: String, scopes: [String], excluded: Set<String>, limit: Int,
                            onProgress: ([Hit]) -> Void = { _ in }, cancelled: () -> Bool) -> [Hit] {
        var hits: [Hit] = []
        var seen = Set<String>()
        var lastProgress = Date.distantPast
        let fm = FileManager.default
        for scope in scopes {
            guard !cancelled(), hits.count < limit else { break }
            let root = URL(fileURLWithPath: scope, isDirectory: true).standardizedFileURL
            guard !isNoise(root.path, excluded: excluded),
                  let entries = fm.enumerator(at: root, includingPropertiesForKeys: [.contentModificationDateKey],
                                              options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
            for case let url as URL in entries {
                if cancelled() { return [] }
                let name = url.lastPathComponent
                if excluded.contains(name) || url.pathExtension.lowercased() == "app" {
                    entries.skipDescendants()
                    continue
                }
                guard matches(name, text), seen.insert(url.path).inserted else { continue }
                let modified = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
                hits.append(Hit(path: url.path, lastUsed: nil, modified: modified))
                if Date().timeIntervalSince(lastProgress) >= 0.2 {
                    onProgress(hits)
                    lastProgress = Date()
                }
                if hits.count == limit { break }
            }
        }
        return hits
    }

    /// The folder a file is in, with the home folder shown as "~".
    public static func folder(of path: String, home: String) -> String {
        let dir = (path as NSString).deletingLastPathComponent
        if dir == home { return "~" }
        return dir.hasPrefix(home + "/") ? "~" + dir.dropFirst(home.count) : dir
    }
}
