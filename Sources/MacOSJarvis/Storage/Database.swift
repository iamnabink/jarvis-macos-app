import Foundation
import SQLite3

/// SQLite3 C API needs this; the Swift overlay does not export it.
private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// Thin SQLite wrapper serialised behind an actor.
///
/// Four tables — memories, tasks, notes, dispatches — each mirrored into an FTS5
/// index so spoken queries can be matched against them.
actor Database {
    static let shared = Database()

    private var handle: OpaquePointer?

    private init() {
        let url = Config.supportDirectory.appendingPathComponent("jarvis.db")

        var opened: OpaquePointer?
        guard sqlite3_open(url.path, &opened) == SQLITE_OK, let opened else {
            let message = opened.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "unknown"
            Log.storage.error("Could not open \(url.path, privacy: .public): \(message, privacy: .public)")
            return
        }
        handle = opened

        // Applied inline rather than through `exec` — an actor's init cannot call
        // its own isolated methods.
        for statement in Self.schema {
            var error: UnsafeMutablePointer<CChar>?
            if sqlite3_exec(opened, statement, nil, nil, &error) != SQLITE_OK {
                Log.storage.error("schema: \(error.map { String(cString: $0) } ?? "unknown", privacy: .public)")
                sqlite3_free(error)
            }
        }
        Log.storage.info("Database ready at \(url.path, privacy: .public)")
    }

    private var lastError: String {
        handle.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "no database handle"
    }

    // MARK: - Schema

    nonisolated static let schema: [String] = [
            "PRAGMA journal_mode=WAL;",
            "PRAGMA foreign_keys=ON;",
            """
            CREATE TABLE IF NOT EXISTS memories (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                type TEXT NOT NULL,
                content TEXT NOT NULL,
                source TEXT DEFAULT '',
                importance INTEGER DEFAULT 5,
                created_at REAL NOT NULL,
                last_accessed REAL,
                access_count INTEGER DEFAULT 0
            );
            """,
            """
            CREATE TABLE IF NOT EXISTS tasks (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                title TEXT NOT NULL,
                description TEXT DEFAULT '',
                priority TEXT DEFAULT 'medium',
                status TEXT DEFAULT 'open',
                due_date TEXT,
                due_time TEXT,
                project TEXT DEFAULT '',
                tags TEXT DEFAULT '[]',
                notes TEXT DEFAULT '',
                created_at REAL NOT NULL,
                completed_at REAL
            );
            """,
            """
            CREATE TABLE IF NOT EXISTS notes (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                title TEXT DEFAULT '',
                content TEXT NOT NULL,
                topic TEXT DEFAULT '',
                tags TEXT DEFAULT '[]',
                created_at REAL NOT NULL,
                updated_at REAL
            );
            """,
            """
            CREATE TABLE IF NOT EXISTS dispatches (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                project_name TEXT NOT NULL,
                project_path TEXT NOT NULL,
                original_prompt TEXT NOT NULL,
                refined_prompt TEXT DEFAULT '',
                status TEXT DEFAULT 'pending',
                claude_response TEXT DEFAULT '',
                summary TEXT DEFAULT '',
                created_at REAL NOT NULL,
                updated_at REAL NOT NULL,
                completed_at REAL
            );
            """,
            "CREATE INDEX IF NOT EXISTS idx_dispatch_status ON dispatches(status);",
            "CREATE INDEX IF NOT EXISTS idx_dispatch_updated ON dispatches(updated_at DESC);",
            "CREATE VIRTUAL TABLE IF NOT EXISTS memory_fts USING fts5(content, content='memories', content_rowid='id');",
            "CREATE VIRTUAL TABLE IF NOT EXISTS task_fts USING fts5(title, description, content='tasks', content_rowid='id');",
            "CREATE VIRTUAL TABLE IF NOT EXISTS note_fts USING fts5(title, content, content='notes', content_rowid='id');",
    ]

    // MARK: - Primitives

    @discardableResult
    func exec(_ sql: String) -> Bool {
        guard let handle else { return false }
        var error: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(handle, sql, nil, nil, &error) != SQLITE_OK {
            let message = error.map { String(cString: $0) } ?? "unknown"
            sqlite3_free(error)
            Log.storage.error("exec failed: \(message, privacy: .public)")
            return false
        }
        return true
    }

    /// Run a write and return the inserted rowid (0 when nothing was inserted).
    @discardableResult
    func write(_ sql: String, _ bindings: [Value] = []) -> Int64 {
        guard let handle, let statement = prepare(sql, bindings) else { return 0 }
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_DONE else {
            Log.storage.error("write failed: \(self.lastError, privacy: .public)")
            return 0
        }
        return sqlite3_last_insert_rowid(handle)
    }

    /// Run a query and map each row.
    func query<T>(_ sql: String, _ bindings: [Value] = [], row: (Row) -> T) -> [T] {
        guard let statement = prepare(sql, bindings) else { return [] }
        defer { sqlite3_finalize(statement) }
        var results: [T] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            results.append(row(Row(statement: statement)))
        }
        return results
    }

    private func prepare(_ sql: String, _ bindings: [Value]) -> OpaquePointer? {
        guard let handle else { return nil }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK else {
            Log.storage.error("prepare failed for \(sql, privacy: .public): \(self.lastError, privacy: .public)")
            return nil
        }
        for (offset, value) in bindings.enumerated() {
            let index = Int32(offset + 1)
            switch value {
            case .text(let string):
                sqlite3_bind_text(statement, index, string, -1, SQLITE_TRANSIENT)
            case .int(let number):
                sqlite3_bind_int64(statement, index, number)
            case .double(let number):
                sqlite3_bind_double(statement, index, number)
            case .null:
                sqlite3_bind_null(statement, index)
            }
        }
        return statement
    }

    enum Value {
        case text(String)
        case int(Int64)
        case double(Double)
        case null
    }

    struct Row {
        let statement: OpaquePointer

        func string(_ index: Int32) -> String {
            guard let pointer = sqlite3_column_text(statement, index) else { return "" }
            return String(cString: pointer)
        }
        func int(_ index: Int32) -> Int { Int(sqlite3_column_int64(statement, index)) }
        func double(_ index: Int32) -> Double { sqlite3_column_double(statement, index) }
    }

    /// FTS5 treats bare punctuation as syntax; quote each term so free-form
    /// speech ("what's the plan?") cannot produce a malformed MATCH query.
    nonisolated static func ftsQuery(_ text: String) -> String {
        let terms = text
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { $0.count > 1 }
        guard !terms.isEmpty else { return "" }
        return terms.map { "\"\($0)\"" }.joined(separator: " OR ")
    }
}
