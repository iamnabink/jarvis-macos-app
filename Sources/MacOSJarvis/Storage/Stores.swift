import Foundation

// MARK: - Memory

struct MemoryItem: Identifiable {
    let id: Int
    let type: String
    let content: String
    let importance: Int
    let createdAt: Date
}

/// Long-term recall — the SQLite + FTS5 store behind [ACTION:REMEMBER].
enum MemoryStore {

    static func remember(_ content: String, type: String = "fact", importance: Int = 5, source: String = "voice") async {
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let db = Database.shared
        let id = await db.write(
            "INSERT INTO memories (type, content, source, importance, created_at) VALUES (?, ?, ?, ?, ?);",
            [.text(type), .text(trimmed), .text(source), .int(Int64(importance)), .double(Date().timeIntervalSince1970)]
        )
        guard id > 0 else { return }
        await db.write("INSERT INTO memory_fts (rowid, content) VALUES (?, ?);", [.int(id), .text(trimmed)])
        Log.storage.info("Remembered: \(trimmed, privacy: .private)")
    }

    static func search(_ text: String, limit: Int = 5) async -> [MemoryItem] {
        let match = Database.ftsQuery(text)
        guard !match.isEmpty else { return [] }
        return await Database.shared.query(
            """
            SELECT m.id, m.type, m.content, m.importance, m.created_at
            FROM memory_fts f JOIN memories m ON m.id = f.rowid
            WHERE memory_fts MATCH ? ORDER BY m.importance DESC, m.created_at DESC LIMIT ?;
            """,
            [.text(match), .int(Int64(limit))]
        ) { row in
            MemoryItem(id: row.int(0), type: row.string(1), content: row.string(2),
                       importance: row.int(3), createdAt: Date(timeIntervalSince1970: row.double(4)))
        }
    }

    static func recent(limit: Int = 8) async -> [MemoryItem] {
        await Database.shared.query(
            "SELECT id, type, content, importance, created_at FROM memories ORDER BY importance DESC, created_at DESC LIMIT ?;",
            [.int(Int64(limit))]
        ) { row in
            MemoryItem(id: row.int(0), type: row.string(1), content: row.string(2),
                       importance: row.int(3), createdAt: Date(timeIntervalSince1970: row.double(4)))
        }
    }

    /// The MEMORIES block injected into the system prompt.
    ///
    /// Recall is searched against what he just said, not merely the newest facts.
    /// A topic-blind block is how the assistant lost the thread: the one memory
    /// that mattered was rarely among the eight most recent. Search hits lead;
    /// the recent list follows as a baseline, with the hits filtered out of it so
    /// nothing appears twice.
    static func promptBlock(matching text: String = "") async -> String {
        let relevant = text.count > 5 ? await search(text, limit: 3) : []
        let hits = Set(relevant.map(\.id))
        let background = await recent().filter { !hits.contains($0.id) }
        let notes = text.count > 5 ? await NoteStore.search(text, limit: 2) : []

        var block = ""
        if !relevant.isEmpty {
            block += "\nRELEVANT TO WHAT HE JUST SAID:\n"
                + relevant.map { "- \($0.content)" }.joined(separator: "\n") + "\n"
        }
        if !notes.isEmpty {
            block += "\nHIS NOTES ON THIS:\n"
                + notes.map { "- \($0.prefix(200))" }.joined(separator: "\n") + "\n"
        }
        if !background.isEmpty {
            block += "\nWHAT YOU REMEMBER ABOUT HIM:\n"
                + background.map { "- \($0.content)" }.joined(separator: "\n") + "\n"
        }
        return block
    }
}

// MARK: - Tasks

struct TaskItem: Identifiable {
    let id: Int
    let title: String
    let detail: String
    let priority: String
    let status: String
    let dueDate: String
}

enum TaskStore {

    static func add(title: String, detail: String = "", priority: String = "medium", dueDate: String = "") async {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let db = Database.shared
        let id = await db.write(
            "INSERT INTO tasks (title, description, priority, status, due_date, created_at) VALUES (?, ?, ?, 'open', ?, ?);",
            [.text(trimmed), .text(detail), .text(priority),
             dueDate.isEmpty ? .null : .text(dueDate), .double(Date().timeIntervalSince1970)]
        )
        guard id > 0 else { return }
        await db.write("INSERT INTO task_fts (rowid, title, description) VALUES (?, ?, ?);",
                       [.int(id), .text(trimmed), .text(detail)])
        Log.storage.info("Task added: \(trimmed, privacy: .private)")
    }

    static func complete(matching title: String) async -> Bool {
        let match = Database.ftsQuery(title)
        guard !match.isEmpty else { return false }
        let ids = await Database.shared.query(
            """
            SELECT t.id FROM task_fts f JOIN tasks t ON t.id = f.rowid
            WHERE task_fts MATCH ? AND t.status = 'open' LIMIT 1;
            """,
            [.text(match)]
        ) { $0.int(0) }
        guard let id = ids.first else { return false }
        await Database.shared.write(
            "UPDATE tasks SET status = 'done', completed_at = ? WHERE id = ?;",
            [.double(Date().timeIntervalSince1970), .int(Int64(id))]
        )
        return true
    }

    static func open(limit: Int = 10) async -> [TaskItem] {
        await Database.shared.query(
            """
            SELECT id, title, description, priority, status, COALESCE(due_date, '')
            FROM tasks WHERE status = 'open'
            ORDER BY CASE priority WHEN 'high' THEN 0 WHEN 'medium' THEN 1 ELSE 2 END,
                     COALESCE(due_date, '9999-12-31') LIMIT ?;
            """,
            [.int(Int64(limit))]
        ) { row in
            TaskItem(id: row.int(0), title: row.string(1), detail: row.string(2),
                     priority: row.string(3), status: row.string(4), dueDate: row.string(5))
        }
    }

    static func promptBlock() async -> String {
        let items = await open()
        guard !items.isEmpty else { return "" }
        let lines = items.map { task in
            let due = task.dueDate.isEmpty ? "" : " (due \(task.dueDate))"
            return "- [\(task.priority)] \(task.title)\(due)"
        }.joined(separator: "\n")
        return "\nHIS OPEN TASKS:\n\(lines)\n"
    }
}

// MARK: - Notes (JARVIS's own store, distinct from Apple Notes)

enum NoteStore {

    static func add(topic: String, content: String) async {
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let db = Database.shared
        let id = await db.write(
            "INSERT INTO notes (title, content, topic, created_at) VALUES (?, ?, ?, ?);",
            [.text(topic), .text(trimmed), .text(topic), .double(Date().timeIntervalSince1970)]
        )
        guard id > 0 else { return }
        await db.write("INSERT INTO note_fts (rowid, title, content) VALUES (?, ?, ?);",
                       [.int(id), .text(topic), .text(trimmed)])
    }

    static func search(_ text: String, limit: Int = 3) async -> [String] {
        let match = Database.ftsQuery(text)
        guard !match.isEmpty else { return [] }
        return await Database.shared.query(
            """
            SELECT n.content FROM note_fts f JOIN notes n ON n.id = f.rowid
            WHERE note_fts MATCH ? ORDER BY n.created_at DESC LIMIT ?;
            """,
            [.text(match), .int(Int64(limit))]
        ) { $0.string(0) }
    }
}

// MARK: - Dispatches (Claude Code work in flight)

struct DispatchRecord: Identifiable {
    let id: Int
    let projectName: String
    let prompt: String
    let status: String
    let summary: String
    let updatedAt: Date
}

enum DispatchStore {

    static func open(projectName: String, path: String, prompt: String) async -> Int {
        let now = Date().timeIntervalSince1970
        return Int(await Database.shared.write(
            """
            INSERT INTO dispatches (project_name, project_path, original_prompt, status, created_at, updated_at)
            VALUES (?, ?, ?, 'running', ?, ?);
            """,
            [.text(projectName), .text(path), .text(prompt), .double(now), .double(now)]
        ))
    }

    static func finish(id: Int, status: String, response: String, summary: String) async {
        let now = Date().timeIntervalSince1970
        await Database.shared.write(
            """
            UPDATE dispatches SET status = ?, claude_response = ?, summary = ?, updated_at = ?, completed_at = ?
            WHERE id = ?;
            """,
            [.text(status), .text(response), .text(summary), .double(now), .double(now), .int(Int64(id))]
        )
    }

    static func recent(limit: Int = 6) async -> [DispatchRecord] {
        await Database.shared.query(
            """
            SELECT id, project_name, original_prompt, status, summary, updated_at
            FROM dispatches ORDER BY updated_at DESC LIMIT ?;
            """,
            [.int(Int64(limit))]
        ) { row in
            DispatchRecord(id: row.int(0), projectName: row.string(1), prompt: row.string(2),
                           status: row.string(3), summary: row.string(4),
                           updatedAt: Date(timeIntervalSince1970: row.double(5)))
        }
    }

    /// The DISPATCHES block — this is what stops JARVIS hallucinating build progress.
    static func promptBlock() async -> String {
        let records = await recent()
        guard !records.isEmpty else { return "" }
        let lines = records.map { record in
            let tail = record.summary.isEmpty ? record.prompt.prefix(80) : record.summary.prefix(120)
            return "- [\(record.status)] \(record.projectName): \(tail)"
        }.joined(separator: "\n")
        return "\nDISPATCHES (what you are building / recently built):\n\(lines)\n"
    }
}
