import Foundation
import SQLite3
import os

/// A WAL reader can search committed directories while the background writer updates the next ones.
public final class FilenameIndex: @unchecked Sendable {
    public struct Policy: Codable, Equatable, Sendable {
        public let roots: [String]
        public let excluded: [String]
        public init(roots: [String], excluded: [String]) { self.roots = roots; self.excluded = excluded }
    }
    private let policy: Policy
    private let excluded: Set<String>
    private let url: URL
    private let cachePath: String
    private let writeQueue = DispatchQueue(label: "raymarch.files.index", qos: .utility)
    private let readQueue = DispatchQueue(label: "raymarch.files.search", qos: .userInitiated)
    private let stopped = OSAllocatedUnfairLock(initialState: false)
    private struct Pending {
        var paths = Set<String>()
        var full = false
        var scheduled = false
    }
    private let pending = OSAllocatedUnfairLock(initialState: Pending())
    private var writer: FileDatabase?
    private var reader: FileDatabase?
    private var lastPublish = Date.distantPast
    private var dirty = false
    private let changed: @Sendable (Bool) -> Void

    public init(policy: Policy, url: URL, changed: @escaping @Sendable (Bool) -> Void) {
        self.policy = policy
        self.excluded = Set(policy.excluded)
        self.url = url
        self.cachePath = url.deletingLastPathComponent().path
        self.changed = changed
    }

    public func stop() { stopped.withLock { $0 = true } }
    private var cancelled: Bool { stopped.withLock { $0 } }

    public func start() {
        writeQueue.async { [self] in
            guard !cancelled else { return }
            do {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                        attributes: [.posixPermissions: 0o700])
                let db = try FileDatabase(url, writer: true)
                writer = db
                changed(false) // A previous launch's index is immediately searchable.
                try synchronize(policy.roots, recursive: true, db: db)
                if !cancelled { changed(true) }
            } catch {
                guard !cancelled else { return }
                NSLog("Spotter file index: %@", error.localizedDescription)
                changed(true)
            }
        }
    }

    public func update(_ directories: [String], recursive: Bool) {
        let schedule = pending.withLock { batch in
            batch.paths.formUnion(directories)
            batch.full = batch.full || recursive
            if batch.scheduled { return false }
            batch.scheduled = true
            return true
        }
        guard schedule else { return }
        writeQueue.async { [self] in
            let batch = pending.withLock { current in
                let batch = current
                current = Pending()
                return batch
            }
            guard !cancelled, let writer else { return }
            do {
                // Events inside skipped packages or symlink targets must not introduce new scopes.
                let paths = try batch.paths.filter { path in
                    if policy.roots.contains(path) { return true }
                    return try writer.containsDirectory(path)
                }
                try synchronize(batch.full ? policy.roots : Array(paths), recursive: batch.full, db: writer)
            } catch { NSLog("Spotter file update: %@", error.localizedDescription) }
        }
    }

    public func search(_ text: String, limit: Int, cancelled: @escaping @Sendable () -> Bool,
                completion: @escaping @Sendable ([FileSearch.Hit]) -> Void) {
        readQueue.async { [self] in
            guard !self.cancelled, !cancelled() else { return }
            do {
                if reader == nil { reader = try FileDatabase(url, writer: false) }
                let found = try reader!.search(text, roots: policy.roots, limit: limit, cancelled: cancelled)
                if !cancelled() { completion(found) }
            } catch {
                if !cancelled() { completion([]) }
            }
        }
    }

    private static let keys: Set<URLResourceKey> = [.isDirectoryKey, .isPackageKey, .isSymbolicLinkKey,
                                                     .contentModificationDateKey, .contentAccessDateKey]
    private func synchronize(_ paths: [String], recursive: Bool, db: FileDatabase) throws {
        let fm = FileManager.default
        var pending = paths.map { ($0, recursive) }
        var visited = Set<String>()
        var cursor = 0
        while cursor < pending.count {
            if cancelled { return }
            let (path, deep) = pending[cursor]
            cursor += 1
            guard visited.insert(path).inserted, !FileSearch.isNoise(path, excluded: excluded),
                  policy.roots.contains(where: { path == $0 || path.hasPrefix($0 == "/" ? "/" : $0 + "/") }) else { continue }
            let folder = URL(fileURLWithPath: path, isDirectory: true)
            let children: [URL]
            do {
                children = try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(Self.keys),
                                                      options: [.skipsHiddenFiles])
            } catch {
                if !fm.fileExists(atPath: path) { dirty = try db.removeTree(path) || dirty }
                continue
            }
            var old = try db.children(path)
            try db.execute("BEGIN IMMEDIATE")
            do {
                for child in children {
                    if cancelled { try db.execute("ROLLBACK"); return }
                    let name = child.lastPathComponent
                    // Enumeration may resolve a symlink in the scope (e.g. /var -> /private/var).
                    // Store paths relative to the configured spelling for consistent parent lookups.
                    let childPath = (path as NSString).appendingPathComponent(name)
                    if childPath == cachePath { continue }
                    guard !excluded.contains(name), child.pathExtension.lowercased() != "app",
                          let v = try? child.resourceValues(forKeys: Self.keys) else { continue }
                    let record = FileDatabase.Entry(directory: v.isDirectory == true && v.isSymbolicLink != true && v.isPackage != true,
                                                    modified: Int64(v.contentModificationDate?.timeIntervalSince1970 ?? 0),
                                                    accessed: v.isDirectory == true ? 0 : Int64(v.contentAccessDate?.timeIntervalSince1970 ?? 0))
                    let previous = old.removeValue(forKey: childPath)
                    if previous != record {
                        if previous?.directory == true && !record.directory { _ = try db.removeTree(childPath) }
                        try db.store(childPath, parent: path, name: name, record)
                        dirty = true
                    }
                    if record.directory && (deep || previous?.directory != true) { pending.append((childPath, true)) }
                }
                for missing in old.keys { _ = try db.removeTree(missing); dirty = true }
                try db.execute("COMMIT")
            } catch { try? db.execute("ROLLBACK"); throw error }
            if dirty && Date().timeIntervalSince(lastPublish) > 0.5 { publish() }
        }
        if dirty { publish() }
    }

    private func publish() { dirty = false; lastPublish = Date(); changed(false) }
}

private final class FileDatabase {
    struct Entry: Equatable { let directory: Bool; let modified: Int64; let accessed: Int64 }
    private var db: OpaquePointer?
    private var statements: [String: OpaquePointer] = [:]
    private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    init(_ url: URL, writer: Bool) throws {
        let flags = writer ? SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE : SQLITE_OPEN_READONLY
        guard sqlite3_open_v2(url.path, &db, flags, nil) == SQLITE_OK else { throw failure() }
        sqlite3_busy_timeout(db, 1000)
        if writer {
            try execute("""
            PRAGMA journal_mode=WAL;
            PRAGMA synchronous=NORMAL;
            CREATE TABLE IF NOT EXISTS files(id INTEGER PRIMARY KEY,path TEXT UNIQUE,parent TEXT,name TEXT,dir INTEGER,mtime INTEGER,atime INTEGER);
            CREATE INDEX IF NOT EXISTS by_parent ON files(parent);
            CREATE VIRTUAL TABLE IF NOT EXISTS names USING fts5(words, prefix='2 3');
            CREATE TRIGGER IF NOT EXISTS remove_name AFTER DELETE ON files BEGIN DELETE FROM names WHERE rowid=old.id; END;
            """)
        }
    }
    deinit { for s in statements.values { sqlite3_finalize(s) }; sqlite3_close(db) }
    private func failure() -> NSError {
        NSError(domain: "Raymarch.FileIndex", code: Int(sqlite3_errcode(db)),
                userInfo: [NSLocalizedDescriptionKey: String(cString: sqlite3_errmsg(db))])
    }
    func execute(_ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw failure() }
    }
    private func statement(_ sql: String, _ strings: [String]) throws -> OpaquePointer {
        let s: OpaquePointer
        if let existing = statements[sql] { s = existing }
        else {
            var prepared: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &prepared, nil) == SQLITE_OK, let prepared else { throw failure() }
            statements[sql] = prepared; s = prepared
        }
        sqlite3_reset(s)
        for (i, string) in strings.enumerated() { sqlite3_bind_text(s, Int32(i + 1), string, -1, transient) }
        return s
    }
    private func finish(_ s: OpaquePointer) throws {
        guard sqlite3_step(s) == SQLITE_DONE else { throw failure() }
    }
    func containsDirectory(_ path: String) throws -> Bool {
        let s = try statement("SELECT dir FROM files WHERE path=?", [path])
        defer { sqlite3_reset(s) }
        return sqlite3_step(s) == SQLITE_ROW && sqlite3_column_int(s, 0) != 0
    }

    func children(_ path: String) throws -> [String: Entry] {
        let s = try statement("SELECT path,dir,mtime,atime FROM files WHERE parent=?", [path])
        var rows: [String: Entry] = [:]
        var rc = sqlite3_step(s)
        while rc == SQLITE_ROW {
            rows[String(cString: sqlite3_column_text(s, 0))] = Entry(directory: sqlite3_column_int(s, 1) != 0,
                modified: sqlite3_column_int64(s, 2), accessed: sqlite3_column_int64(s, 3))
            rc = sqlite3_step(s)
        }
        guard rc == SQLITE_DONE else { throw failure() }
        return rows
    }
    func removeTree(_ path: String) throws -> Bool {
        let s = try statement("DELETE FROM files WHERE path=? OR (path>=? AND path<?)", [path,path + "/",path + "0"])
        try finish(s)
        return sqlite3_changes(db) > 0
    }
    func store(_ path: String, parent: String, name: String, _ entry: Entry) throws {
        let insert = try statement("INSERT OR IGNORE INTO files(path,parent,name,dir,mtime,atime) VALUES(?,?,?,?,?,?)", [path,parent,name])
        sqlite3_bind_int(insert, 4, entry.directory ? 1 : 0)
        sqlite3_bind_int64(insert, 5, entry.modified); sqlite3_bind_int64(insert, 6, entry.accessed)
        try finish(insert)
        if sqlite3_changes(db) == 0 {
            let update = try statement("UPDATE files SET dir=?,mtime=?,atime=? WHERE path=?", [])
            sqlite3_bind_int(update, 1, entry.directory ? 1 : 0)
            sqlite3_bind_int64(update, 2, entry.modified); sqlite3_bind_int64(update, 3, entry.accessed)
            sqlite3_bind_text(update, 4, path, -1, transient); try finish(update)
        } else {
            let id = sqlite3_last_insert_rowid(db)
            let index = try statement("INSERT INTO names(words,rowid) VALUES(?,?)", [FileSearch.indexedWords(name)])
            sqlite3_bind_int64(index, 2, id); try finish(index)
        }
    }
    func search(_ text: String, roots: [String], limit: Int,
                cancelled: @escaping () -> Bool) throws -> [FileSearch.Hit] {
        let query = FileSearch.Query(text, roots: roots)
        guard !query.terms.isEmpty, limit > 0 else { return [] }
        let terms = query.terms.map { "\"" + $0 + "\"*" }
        // Let a newer keystroke interrupt either pass, including broad prefix lookups.
        let check = Cancellation(cancelled)
        sqlite3_progress_handler(db, 512, { raw in
            Unmanaged<Cancellation>.fromOpaque(raw!).takeUnretainedValue().test() ? 1 : 0
        }, Unmanaged.passUnretained(check).toOpaque())
        defer {
            sqlite3_progress_handler(db, 0, nil, nil)
            withExtendedLifetime(check) {}
        }

        let direct = try searchNames(terms.joined(separator: " AND "), text: text, limit: limit, cancelled: cancelled)
        guard query.searchesFolders, direct.count < limit, !cancelled() else { return direct }

        // Terms with no matching folder must be in the item's own name. This keeps a broad prefix
        // from searching lots of unrelated paths when typed alongside a rare or mistyped term.
        var required: [String] = []
        for term in terms {
            if cancelled() { return direct }
            if try !hasMatchingFolder(term) { required.append(term) }
        }
        guard required.count < terms.count else { return direct }
        let candidates = required.isEmpty ? terms.joined(separator: " OR ") : required.joined(separator: " AND ")
        let directPaths = Set(direct.map(\.path))
        let alongPath = try searchNames(candidates, text: text, limit: limit - direct.count, cancelled: cancelled) { path in
            !directPaths.contains(path) && query.matches(name: (path as NSString).lastPathComponent, path: path)
        }
        return direct + alongPath
    }

    private func hasMatchingFolder(_ term: String) throws -> Bool {
        let s = try statement("SELECT 1 FROM names JOIN files ON files.id=names.rowid WHERE names MATCH ? AND dir=1 LIMIT 1",
                              [term])
        defer { sqlite3_reset(s) }
        let result = sqlite3_step(s)
        guard result == SQLITE_ROW || result == SQLITE_DONE || result == SQLITE_INTERRUPT else { throw failure() }
        return result == SQLITE_ROW
    }

    private func searchNames(_ query: String, text: String, limit: Int, cancelled: @escaping () -> Bool,
                             accept: ((String) -> Bool)? = nil) throws -> [FileSearch.Hit] {
        let sql = """
        SELECT path,mtime,atime,dir FROM names JOIN files ON files.id=names.rowid WHERE names MATCH ?
        ORDER BY (name=? COLLATE NOCASE) DESC, (instr(lower(name),lower(?))=1) DESC,
                 atime DESC, mtime DESC, length(name), path LIMIT ?
        """
        let s = try statement(sql, [query,text,text])
        defer { sqlite3_reset(s) }
        sqlite3_bind_int64(s, 4, accept == nil ? Int64(limit) : -1)
        var rows: [FileSearch.Hit] = []
        var rc = sqlite3_step(s)
        while rc == SQLITE_ROW {
            if cancelled() { return [] }
            let path = String(cString: sqlite3_column_text(s, 0))
            if accept?(path) == false {
                rc = sqlite3_step(s)
                continue
            }
            rows.append(FileSearch.Hit(path: path,
                                       lastUsed: Date(timeIntervalSince1970: sqlite3_column_double(s, 2)),
                                       modified: Date(timeIntervalSince1970: sqlite3_column_double(s, 1)),
                                       isDirectory: sqlite3_column_int(s, 3) != 0))
            if rows.count == limit { return rows }
            rc = sqlite3_step(s)
        }
        guard rc == SQLITE_DONE || rc == SQLITE_INTERRUPT else { throw failure() }
        return rows
    }
    private final class Cancellation {
        let test: () -> Bool
        init(_ test: @escaping () -> Bool) { self.test = test }
    }
}
