import Foundation
import SQLite3
import DocumentModel

public struct HandwritingSearchHit: Identifiable, Hashable, Sendable {
    public let id: UUID
    public let noteID: UUID
    public let noteTitle: String
    public let pageIndex: Int
    /// Normalized page coordinates (0.0...1.0) matching Vision/PDF text bounding box.
    public let normalizedRect: RectD
    public let matchedText: String
    public let sourceType: String

    public init(
        id: UUID = UUID(),
        noteID: UUID,
        noteTitle: String,
        pageIndex: Int,
        normalizedRect: RectD,
        matchedText: String,
        sourceType: String
    ) {
        self.id = id
        self.noteID = noteID
        self.noteTitle = noteTitle
        self.pageIndex = pageIndex
        self.normalizedRect = normalizedRect
        self.matchedText = matchedText
        self.sourceType = sourceType
    }
}

public struct RecognizedPageSnippet: Codable, Hashable, Sendable {
    public let text: String
    public let normalizedRect: RectD
    public let sourceType: String

    public init(text: String, normalizedRect: RectD, sourceType: String = "handwriting") {
        self.text = text
        self.normalizedRect = normalizedRect
        self.sourceType = sourceType
    }
}

/// On-device SQLite FTS5 full-text index storing recognized handwriting, typed text, and PDF text
/// alongside normalized spatial bounding boxes for instant search-and-highlight navigation.
public final class SQLiteFTS5Index {
    private var db: OpaquePointer?
    private let queue = DispatchQueue(label: "com.veritas.search.fts5")

    public init(databaseURL: URL) throws {
        try FileManager.default.createDirectory(
            at: databaseURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        var handle: OpaquePointer?
        let rc = sqlite3_open_v2(
            databaseURL.path,
            &handle,
            SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX,
            nil
        )
        guard rc == SQLITE_OK, let handle else {
            throw NSError(domain: "VeritasFTS5", code: Int(rc), userInfo: [NSLocalizedDescriptionKey: "Failed to open SQLite DB"])
        }
        self.db = handle
        try setupSchema()
    }

    deinit {
        if let db { sqlite3_close(db) }
    }

    private func setupSchema() throws {
        let sql = """
        CREATE VIRTUAL TABLE IF NOT EXISTS search_fts USING fts5(
            note_id UNINDEXED,
            note_title,
            page_index UNINDEXED,
            norm_x UNINDEXED,
            norm_y UNINDEXED,
            norm_w UNINDEXED,
            norm_h UNINDEXED,
            source_type UNINDEXED,
            content,
            tokenize='unicode61 remove_diacritics 2'
        );
        """
        try execute(sql)
    }

    public func hasIndexedSourceType(noteID: UUID, pageIndex: Int, sourceType: String) -> Bool {
        queue.sync {
            let sql = "SELECT 1 FROM search_fts WHERE note_id = ? AND page_index = ? AND source_type = ? LIMIT 1;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return false }
            defer { sqlite3_finalize(stmt) }
            let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            sqlite3_bind_text(stmt, 1, noteID.uuidString, -1, transient)
            sqlite3_bind_int(stmt, 2, Int32(pageIndex))
            sqlite3_bind_text(stmt, 3, sourceType, -1, transient)
            return sqlite3_step(stmt) == SQLITE_ROW
        }
    }

    public func replacePageIndex(
        noteID: UUID,
        noteTitle: String,
        pageIndex: Int,
        snippets: [RecognizedPageSnippet],
        deletingOnlySourceTypes: Set<String>? = nil
    ) throws {
        try queue.sync {
            try execute("BEGIN IMMEDIATE TRANSACTION;")
            do {
                let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
                if let types = deletingOnlySourceTypes, !types.isEmpty {
                    let placeholders = Array(repeating: "?", count: types.count).joined(separator: ", ")
                    let deleteSQL = "DELETE FROM search_fts WHERE note_id = ? AND page_index = ? AND source_type IN (\(placeholders));"
                    var delStmt: OpaquePointer?
                    guard sqlite3_prepare_v2(db, deleteSQL, -1, &delStmt, nil) == SQLITE_OK else {
                        throw lastError()
                    }
                    defer { sqlite3_finalize(delStmt) }
                    sqlite3_bind_text(delStmt, 1, noteID.uuidString, -1, transient)
                    sqlite3_bind_int(delStmt, 2, Int32(pageIndex))
                    for (offset, t) in types.sorted().enumerated() {
                        sqlite3_bind_text(delStmt, Int32(3 + offset), t, -1, transient)
                    }
                    sqlite3_step(delStmt)
                } else {
                    let deleteSQL = "DELETE FROM search_fts WHERE note_id = ? AND page_index = ?;"
                    var delStmt: OpaquePointer?
                    guard sqlite3_prepare_v2(db, deleteSQL, -1, &delStmt, nil) == SQLITE_OK else {
                        throw lastError()
                    }
                    defer { sqlite3_finalize(delStmt) }
                    sqlite3_bind_text(delStmt, 1, noteID.uuidString, -1, transient)
                    sqlite3_bind_int(delStmt, 2, Int32(pageIndex))
                    sqlite3_step(delStmt)
                }

                let insertSQL = """
                INSERT INTO search_fts (note_id, note_title, page_index, norm_x, norm_y, norm_w, norm_h, source_type, content)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?);
                """
                var insStmt: OpaquePointer?
                guard sqlite3_prepare_v2(db, insertSQL, -1, &insStmt, nil) == SQLITE_OK else {
                    throw lastError()
                }
                defer { sqlite3_finalize(insStmt) }

                let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
                for snippet in snippets where !snippet.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    sqlite3_reset(insStmt)
                    sqlite3_clear_bindings(insStmt)
                    sqlite3_bind_text(insStmt, 1, noteID.uuidString, -1, transient)
                    sqlite3_bind_text(insStmt, 2, noteTitle, -1, transient)
                    sqlite3_bind_int(insStmt, 3, Int32(pageIndex))
                    sqlite3_bind_double(insStmt, 4, snippet.normalizedRect.x)
                    sqlite3_bind_double(insStmt, 5, snippet.normalizedRect.y)
                    sqlite3_bind_double(insStmt, 6, snippet.normalizedRect.width)
                    sqlite3_bind_double(insStmt, 7, snippet.normalizedRect.height)
                    sqlite3_bind_text(insStmt, 8, snippet.sourceType, -1, transient)
                    sqlite3_bind_text(insStmt, 9, snippet.text, -1, transient)
                    if sqlite3_step(insStmt) != SQLITE_DONE {
                        throw lastError()
                    }
                }
                try execute("COMMIT TRANSACTION;")
            } catch {
                try? execute("ROLLBACK TRANSACTION;")
                throw error
            }
        }
    }

    public func removeNote(noteID: UUID) throws {
        try queue.sync {
            let sql = "DELETE FROM search_fts WHERE note_id = ?;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { throw lastError() }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_text(stmt, 1, noteID.uuidString, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
            sqlite3_step(stmt)
        }
    }

    /// Searches across titles, handwriting, typed notes, images, and PDFs with exact/prefix FTS5 and strict word-level typo fallback.
    public func search(
        query rawQuery: String,
        noteIDFilter: UUID? = nil,
        sourceTypes: Set<String>? = nil,
        limit: Int = 50
    ) throws -> [HandwritingSearchHit] {
        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        if let sourceTypes, sourceTypes.isEmpty { return [] }

        return try queue.sync {
            // 1. Primary FTS5 prefix-tokenized match
            let ftsExpr = Self.buildFTS5PrefixQuery(trimmed)
            var hits = try runFTSQuery(matchExpr: ftsExpr, noteIDFilter: noteIDFilter, sourceTypes: sourceTypes, limit: limit)

            // 2. Bounded word-level typo tolerance (1-2 char OCR/spelling errors; never random letter-order wildcards!)
            if hits.isEmpty {
                hits = try runWordTypoFallbackQuery(query: trimmed, noteIDFilter: noteIDFilter, sourceTypes: sourceTypes, limit: limit)
            }
            return hits
        }
    }

    private func runFTSQuery(matchExpr: String, noteIDFilter: UUID?, sourceTypes: Set<String>?, limit: Int) throws -> [HandwritingSearchHit] {
        let sortedTypes = sourceTypes?.sorted() ?? []
        let filterClause = noteIDFilter != nil ? "AND note_id = ?" : ""
        let srcClause = sortedTypes.isEmpty ? "" : "AND source_type IN (\(Array(repeating: "?", count: sortedTypes.count).joined(separator: ", ")))"
        let sql = """
        SELECT note_id, note_title, page_index, norm_x, norm_y, norm_w, norm_h, source_type, content
        FROM search_fts
        WHERE search_fts MATCH ? \(filterClause) \(srcClause)
        ORDER BY bm25(search_fts)
        LIMIT ?;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }

        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        sqlite3_bind_text(stmt, 1, matchExpr, -1, transient)
        var nextIdx: Int32 = 2
        if let noteIDFilter {
            sqlite3_bind_text(stmt, nextIdx, noteIDFilter.uuidString, -1, transient)
            nextIdx += 1
        }
        for src in sortedTypes {
            sqlite3_bind_text(stmt, nextIdx, src, -1, transient)
            nextIdx += 1
        }
        sqlite3_bind_int(stmt, nextIdx, Int32(limit))

        return collectHits(from: stmt)
    }

    private func runWordTypoFallbackQuery(query: String, noteIDFilter: UUID?, sourceTypes: Set<String>?, limit: Int) throws -> [HandwritingSearchHit] {
        let queryTokens = Self.normalizedWordTokens(from: query)
        guard !queryTokens.isEmpty else { return [] }

        let sortedTypes = sourceTypes?.sorted() ?? []
        var whereParts: [String] = []
        if noteIDFilter != nil { whereParts.append("note_id = ?") }
        if !sortedTypes.isEmpty {
            whereParts.append("source_type IN (\(Array(repeating: "?", count: sortedTypes.count).joined(separator: ", ")))")
        }
        let filterClause = whereParts.isEmpty ? "" : "WHERE " + whereParts.joined(separator: " AND ")
        let sql = """
        SELECT note_id, note_title, page_index, norm_x, norm_y, norm_w, norm_h, source_type, content
        FROM search_fts
        \(filterClause)
        ORDER BY page_index ASC
        LIMIT 4000;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }

        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        var nextIdx: Int32 = 1
        if let noteIDFilter {
            sqlite3_bind_text(stmt, nextIdx, noteIDFilter.uuidString, -1, transient)
            nextIdx += 1
        }
        for src in sortedTypes {
            sqlite3_bind_text(stmt, nextIdx, src, -1, transient)
            nextIdx += 1
        }

        let candidates = collectHits(from: stmt)
        var matched: [HandwritingSearchHit] = []
        matched.reserveCapacity(min(limit, 32))

        for hit in candidates {
            let docWords = Self.normalizedWordTokens(from: "\(hit.noteTitle) \(hit.matchedText)")
            guard !docWords.isEmpty else { continue }
            let allMatched = queryTokens.allSatisfy { qWord in
                docWords.contains { dWord in
                    Self.wordMatchesWithBoundedTypo(queryWord: qWord, docWord: dWord)
                }
            }
            if allMatched {
                matched.append(hit)
                if matched.count >= limit { break }
            }
        }
        return matched
    }

    private static func normalizedWordTokens(from text: String) -> [String] {
        text.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
    }

    private static func wordMatchesWithBoundedTypo(queryWord q: String, docWord d: String) -> Bool {
        if d == q { return true }
        if q.count <= 3 {
            return d.hasPrefix(q) && d.count <= q.count + 2
        }
        if d.hasPrefix(q) || (q.count >= 5 && d.contains(q)) {
            return true
        }
        let maxLen = max(q.count, d.count)
        let maxDist = maxLen >= 6 ? 2 : 1
        if abs(q.count - d.count) > maxDist {
            return false
        }
        let dist = damerauLevenshtein(Array(q), Array(d))
        if dist > maxDist {
            return false
        }
        if dist == 2 {
            if q.first != d.first { return false }
            if q.count < 6 && q.last != d.last { return false }
        }
        return true
    }

    private static func damerauLevenshtein(_ a: [Character], _ b: [Character]) -> Int {
        let m = a.count, n = b.count
        if m == 0 { return n }
        if n == 0 { return m }
        var dp = Array(repeating: Array(repeating: 0, count: n + 1), count: m + 1)
        for i in 0...m { dp[i][0] = i }
        for j in 0...n { dp[0][j] = j }
        for i in 1...m {
            for j in 1...n {
                let cost = a[i - 1] == b[j - 1] ? 0 : 1
                var best = min(dp[i - 1][j] + 1, min(dp[i][j - 1] + 1, dp[i - 1][j - 1] + cost))
                if i > 1 && j > 1 && a[i - 1] == b[j - 2] && a[i - 2] == b[j - 1] {
                    best = min(best, dp[i - 2][j - 2] + cost)
                }
                dp[i][j] = best
            }
        }
        return dp[m][n]
    }

    private func collectHits(from stmt: OpaquePointer?) -> [HandwritingSearchHit] {
        var hits: [HandwritingSearchHit] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let idStr = sqlite3_column_text(stmt, 0).map({ String(cString: $0) }),
                  let noteID = UUID(uuidString: idStr) else { continue }
            let title = sqlite3_column_text(stmt, 1).map { String(cString: $0) } ?? "Untitled"
            let pageIdx = Int(sqlite3_column_int(stmt, 2))
            let nx = sqlite3_column_double(stmt, 3)
            let ny = sqlite3_column_double(stmt, 4)
            let nw = sqlite3_column_double(stmt, 5)
            let nh = sqlite3_column_double(stmt, 6)
            let src = sqlite3_column_text(stmt, 7).map { String(cString: $0) } ?? "handwriting"
            let text = sqlite3_column_text(stmt, 8).map { String(cString: $0) } ?? ""

            hits.append(HandwritingSearchHit(
                noteID: noteID,
                noteTitle: title,
                pageIndex: pageIdx,
                normalizedRect: RectD(x: nx, y: ny, width: nw, height: nh),
                matchedText: text,
                sourceType: src
            ))
        }
        return hits
    }

    private static func buildFTS5PrefixQuery(_ raw: String) -> String {
        let tokens = raw
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
        if tokens.isEmpty { return "\"\(raw.replacingOccurrences(of: "\"", with: ""))\"" }
        return tokens.map { "\"\($0)\"*" }.joined(separator: " ")
    }

    private func execute(_ sql: String) throws {
        var errMsg: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(db, sql, nil, nil, &errMsg)
        if rc != SQLITE_OK {
            let msg = errMsg.map { String(cString: $0) } ?? "SQLite error \(rc)"
            if let errMsg { sqlite3_free(errMsg) }
            throw NSError(domain: "VeritasFTS5", code: Int(rc), userInfo: [NSLocalizedDescriptionKey: msg])
        }
    }

    private func lastError() -> NSError {
        let msg = db.flatMap { sqlite3_errmsg($0) }.map { String(cString: $0) } ?? "Unknown SQLite error"
        return NSError(domain: "VeritasFTS5", code: Int(sqlite3_errcode(db)), userInfo: [NSLocalizedDescriptionKey: msg])
    }
}
