import Foundation
import CSQLite

public struct IndexedMatch: Sendable {
    public let fileID: String
    public let page: Int
    public let excerpt: String
}

private final class SQLiteConnection: @unchecked Sendable {
    private var handle: OpaquePointer?
    init(url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else {
            if let handle { sqlite3_close(handle) }
            handle = nil
            throw AblageError.invalidIndex
        }
        sqlite3_busy_timeout(handle, 5000)
    }
    deinit { if let handle { sqlite3_close(handle) } }

    func execute(_ sql: String, _ values: [String] = []) throws {
        try query(sql, values) { _ in }
    }
    func rows(_ sql: String, _ values: [String] = []) throws -> [[String]] {
        var result: [[String]] = []
        try query(sql, values) { statement in
            result.append((0..<sqlite3_column_count(statement)).map { index in
                guard let value = sqlite3_column_text(statement, index) else { return "" }
                return String(cString: value)
            })
        }
        return result
    }
    private func query(_ sql: String, _ values: [String], row: (OpaquePointer) -> Void) throws {
        var raw: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &raw, nil) == SQLITE_OK, let statement = raw else { throw error() }
        defer { sqlite3_finalize(statement) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (offset, value) in values.enumerated() {
            guard sqlite3_bind_text(statement, Int32(offset + 1), value, -1, transient) == SQLITE_OK else { throw error() }
        }
        var status = sqlite3_step(statement)
        while status == SQLITE_ROW { row(statement); status = sqlite3_step(statement) }
        guard status == SQLITE_DONE else { throw error() }
    }
    private func error() -> NSError {
        NSError(domain: "PDFAblage.SQLite", code: Int(sqlite3_errcode(handle)), userInfo: [NSLocalizedDescriptionKey: "Suchindex: " + String(cString: sqlite3_errmsg(handle))])
    }
}

public actor SearchIndex {
    private let db: SQLiteConnection

    public init(url: URL) throws {
        let connection = try SQLiteConnection(url: url)
        try connection.execute("PRAGMA journal_mode=WAL")
        try connection.execute("CREATE TABLE IF NOT EXISTS documents (id TEXT PRIMARY KEY, root_id TEXT NOT NULL, relative_path TEXT NOT NULL, fingerprint TEXT NOT NULL, status TEXT NOT NULL, error TEXT NOT NULL DEFAULT '', page_count INTEGER NOT NULL DEFAULT 0)")
        try connection.execute("CREATE INDEX IF NOT EXISTS documents_root ON documents(root_id)")
        try connection.execute("CREATE VIRTUAL TABLE IF NOT EXISTS pages USING fts5(text, document_id UNINDEXED, page_number UNINDEXED, tokenize='unicode61 remove_diacritics 2')")
        db = connection
    }

    public func reconcile(files: [PDFFile], rootID: UUID, removeMissing: Bool) throws {
        let existing = try db.rows("SELECT id, fingerprint FROM documents WHERE root_id = ?", [rootID.uuidString])
        let signatures = Dictionary(uniqueKeysWithValues: existing.map { ($0[0], $0[1]) })
        let present = Set(files.map(\.id))
        try transaction {
            for file in files where signatures[file.id] != file.fingerprint {
                try db.execute("DELETE FROM pages WHERE document_id = ?", [file.id])
                try db.execute("INSERT INTO documents (id, root_id, relative_path, fingerprint, status) VALUES (?, ?, ?, ?, 'pending') ON CONFLICT(id) DO UPDATE SET fingerprint=excluded.fingerprint, status='pending', error='', page_count=0", [file.id, rootID.uuidString, file.relativePath, file.fingerprint])
            }
            if removeMissing {
                for id in signatures.keys where !present.contains(id) {
                    try db.execute("DELETE FROM pages WHERE document_id = ?", [id])
                    try db.execute("DELETE FROM documents WHERE id = ?", [id])
                }
            }
        }
    }

    public func removeRoot(_ id: UUID) throws {
        try transaction {
            for row in try db.rows("SELECT id FROM documents WHERE root_id = ?", [id.uuidString]) {
                try db.execute("DELETE FROM pages WHERE document_id = ?", [row[0]])
            }
            try db.execute("DELETE FROM documents WHERE root_id = ?", [id.uuidString])
        }
    }

    public func candidates(from files: [PDFFile], includeOnline: Bool, retryFailures: Bool = false) throws -> [PDFFile] {
        let statuses = try states()
        return files.filter {
            let status = statuses[$0.id] ?? "pending"
            return status != "indexed" && (status != "failed" || retryFailures) && (includeOnline || $0.availability == .local)
        }
    }

    public func store(pages: [ExtractedPage], for file: PDFFile) throws {
        try transaction {
            guard try db.rows("SELECT fingerprint FROM documents WHERE id = ?", [file.id]).first?.first == file.fingerprint else { throw AblageError.changedDuringRead }
            try db.execute("DELETE FROM pages WHERE document_id = ?", [file.id])
            for page in pages {
                try db.execute("INSERT INTO pages (text, document_id, page_number) VALUES (?, ?, ?)", [page.text, file.id, String(page.number)])
            }
            try db.execute("UPDATE documents SET status='indexed', error='', page_count=? WHERE id=?", [String(pages.count), file.id])
        }
    }

    public func markFailed(_ file: PDFFile, error: String) throws {
        try db.execute("UPDATE documents SET status='failed', error=? WHERE id=? AND fingerprint=?", [error, file.id, file.fingerprint])
    }

    public func preserveTextAfterMetadataChange(from original: PDFFile, to updated: PDFFile) throws {
        guard original.id == updated.id else { throw AblageError.changedDuringRead }
        try db.execute("UPDATE documents SET fingerprint=? WHERE id=? AND fingerprint=?", [updated.fingerprint, original.id, original.fingerprint])
    }

    public func copyTextAfterMove(from original: PDFFile, to updated: PDFFile) throws {
        guard original.id != updated.id, original.fingerprint == updated.fingerprint else { return }
        try transaction {
            guard try db.rows("SELECT id FROM documents WHERE id=? AND fingerprint=?", [original.id, original.fingerprint]).isEmpty == false else { return }
            // Overlapping open roots can already have a complete index for the
            // same file. Do not replace that with an alias still awaiting OCR.
            if try db.rows("SELECT id FROM documents WHERE id=? AND fingerprint=? AND status='indexed'", [updated.id, updated.fingerprint]).isEmpty == false { return }
            try db.execute("DELETE FROM pages WHERE document_id=?", [updated.id])
            try db.execute("DELETE FROM documents WHERE id=?", [updated.id])
            try db.execute("INSERT INTO documents (id, root_id, relative_path, fingerprint, status, error, page_count) SELECT ?, ?, ?, fingerprint, status, error, page_count FROM documents WHERE id=?", [updated.id, updated.rootID.uuidString, updated.relativePath, original.id])
            try db.execute("INSERT INTO pages (text, document_id, page_number) SELECT text, ?, page_number FROM pages WHERE document_id=?", [updated.id, original.id])
        }
    }

    public func coverage(for files: [PDFFile]) throws -> IndexCoverage {
        let statuses = try states()
        var coverage = IndexCoverage()
        coverage.total = files.count
        for file in files {
            switch statuses[file.id] {
            case "indexed": coverage.indexed += 1
            case "failed": coverage.failed += 1
            default:
                if file.availability == .onlineOnly { coverage.online += 1 }
                else { coverage.pending += 1 }
            }
        }
        return coverage
    }

    public func failures() throws -> [(String, String)] {
        try db.rows("SELECT relative_path, error FROM documents WHERE status='failed' ORDER BY relative_path LIMIT 100").map { ($0[0], $0[1]) }
    }

    public func search(_ query: String, rootID: UUID? = nil, folderPath: String = "") throws -> [IndexedMatch] {
        let words = query.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard !words.isEmpty else { return [] }
        let expression = words.map { "\"" + $0.replacingOccurrences(of: "\"", with: "\"\"") + "\"*" }.joined(separator: " AND ")
        var sql = "SELECT d.id, pages.page_number, snippet(pages, 0, '', '', ' … ', 18) FROM pages JOIN documents d ON d.id=pages.document_id WHERE pages MATCH ? AND d.status='indexed'"
        var arguments = [expression]
        if let rootID {
            sql += " AND d.root_id=?"; arguments.append(rootID.uuidString)
            if !folderPath.isEmpty {
                let escaped = folderPath.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "%", with: "\\%").replacingOccurrences(of: "_", with: "\\_")
                sql += " AND d.relative_path LIKE ? ESCAPE '\\'"; arguments.append(escaped + "/%")
            }
        }
        sql += " ORDER BY bm25(pages) LIMIT 5000"
        var seen = Set<String>()
        return try db.rows(sql, arguments).compactMap { row in
            guard seen.count < 1000, seen.insert(row[0]).inserted else { return nil }
            return IndexedMatch(fileID: row[0], page: Int(row[1]) ?? 0, excerpt: row[2])
        }
    }

    private func states() throws -> [String: String] {
        Dictionary(uniqueKeysWithValues: try db.rows("SELECT id, status FROM documents").map { ($0[0], $0[1]) })
    }
    private func transaction(_ body: () throws -> Void) throws {
        try db.execute("BEGIN IMMEDIATE")
        do { try body(); try db.execute("COMMIT") }
        catch { try? db.execute("ROLLBACK"); throw error }
    }
}
