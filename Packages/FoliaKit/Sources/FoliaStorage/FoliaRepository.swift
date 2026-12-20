import FoliaCore
import Foundation

public actor FoliaRepository {
    public nonisolated let db: SQLiteDatabase
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    public init(databaseURL: URL) async throws {
        self.db = try SQLiteDatabase(path: databaseURL.path)
        try await SchemaMigrator.migrate(db)
    }

    public init(inMemory: Bool = true) async throws {
        self.db = try SQLiteDatabase(path: ":memory:")
        try await SchemaMigrator.migrate(db)
    }

    public func close() async {
        await db.close()
    }

    // MARK: - Documents

    public func upsertDocument(_ doc: Document) async throws {
        let authorsJSON = try encodeJSON(doc.authors)
        let progressJSON: String? = try doc.readingProgress.map { try encodeJSON($0) }

        try await db.execute(
            """
            INSERT INTO documents (
                id, cite_key, title, authors_json, venue, year, abstract_text,
                doi, arxiv_id, isbn, citation_count, file_rel_path, file_format,
                file_size, sha256, is_read, is_starred, is_cloud_only,
                reading_progress, cover_rel_path, metadata_status, added_at, updated_at, trashed_at
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                cite_key = excluded.cite_key,
                title = excluded.title,
                authors_json = excluded.authors_json,
                venue = excluded.venue,
                year = excluded.year,
                abstract_text = excluded.abstract_text,
                doi = excluded.doi,
                arxiv_id = excluded.arxiv_id,
                isbn = excluded.isbn,
                citation_count = excluded.citation_count,
                file_rel_path = excluded.file_rel_path,
                file_format = excluded.file_format,
                file_size = excluded.file_size,
                sha256 = excluded.sha256,
                is_read = excluded.is_read,
                is_starred = excluded.is_starred,
                is_cloud_only = excluded.is_cloud_only,
                reading_progress = excluded.reading_progress,
                cover_rel_path = excluded.cover_rel_path,
                metadata_status = excluded.metadata_status,
                updated_at = excluded.updated_at,
                trashed_at = excluded.trashed_at;
            """,
            bindings: [
                .text(doc.id),
                .text(doc.citeKey),
                .text(doc.title),
                .text(authorsJSON),
                .optionalText(doc.venue),
                .optionalInt(doc.year),
                .optionalText(doc.abstractText),
                .optionalText(doc.doi),
                .optionalText(doc.arxivID),
                .optionalText(doc.isbn),
                .optionalInt(doc.citationCount),
                .text(doc.fileRelPath),
                .text(doc.fileFormat.rawValue),
                .integer(doc.fileSize),
                .text(doc.sha256),
                .bool(doc.isRead),
                .bool(doc.isStarred),
                .bool(doc.isCloudOnly),
                .optionalText(progressJSON),
                .optionalText(doc.coverRelPath),
                .text(doc.metadataStatus.rawValue),
                .double(doc.addedAt.timeIntervalSince1970),
                .double(doc.updatedAt.timeIntervalSince1970),
                doc.trashedAt.map { .double($0.timeIntervalSince1970) } ?? .null,
            ]
        )

        if doc.isTrashed {
            try await db.execute("DELETE FROM fts_index WHERE doc_id = ?;", bindings: [.text(doc.id)])
        } else {
            try await reindexMetadata(for: doc)
        }
    }

    public func fetchDocument(id: String) async throws -> Document? {
        let rows = try await db.query("SELECT * FROM documents WHERE id = ? LIMIT 1;", bindings: [.text(id)])
        return try rows.first.map(decodeDocument)
    }

    public func fetchDocument(sha256: String) async throws -> Document? {
        let rows = try await db.query("SELECT * FROM documents WHERE sha256 = ? LIMIT 1;", bindings: [.text(sha256)])
        return try rows.first.map(decodeDocument)
    }

    public func fetchDocument(citeKey: String) async throws -> Document? {
        let rows = try await db.query(
            "SELECT * FROM documents WHERE lower(cite_key) = lower(?) LIMIT 1;",
            bindings: [.text(citeKey)]
        )
        return try rows.first.map(decodeDocument)
    }

    public func fetchAllDocuments() async throws -> [Document] {
        let rows = try await db.query("SELECT * FROM documents WHERE trashed_at IS NULL ORDER BY added_at DESC;")
        return try rows.map(decodeDocument)
    }

    public func fetchTrashedDocuments() async throws -> [Document] {
        let rows = try await db.query("SELECT * FROM documents WHERE trashed_at IS NOT NULL ORDER BY trashed_at DESC;")
        return try rows.map(decodeDocument)
    }

    public func trashedDocumentCount() async throws -> Int {
        let rows = try await db.query("SELECT COUNT(*) AS cnt FROM documents WHERE trashed_at IS NOT NULL;")
        return rows.first?.int("cnt") ?? 0
    }

    public func setDocumentTrashed(id: String, trashedAt: Date?) async throws {
        let now = Date().timeIntervalSince1970
        let val: SQLiteValue = trashedAt.map { .double($0.timeIntervalSince1970) } ?? .null
        try await db.execute(
            "UPDATE documents SET trashed_at = ?, updated_at = ? WHERE id = ?;",
            bindings: [val, .double(now), .text(id)]
        )
        if trashedAt != nil {
            try await db.execute("DELETE FROM fts_index WHERE doc_id = ?;", bindings: [.text(id)])
        }
    }

    public func deleteDocument(id: String) async throws {
        try await db.execute("DELETE FROM fts_index WHERE doc_id = ?;", bindings: [.text(id)])
        try await db.execute("DELETE FROM documents WHERE id = ?;", bindings: [.text(id)])
    }

    public func updateReadingProgress(documentID: String, progress: ReadingProgress) async throws {
        let json = try encodeJSON(progress)
        try await db.execute(
            "UPDATE documents SET reading_progress = ?, updated_at = ? WHERE id = ?;",
            bindings: [.text(json), .double(Date().timeIntervalSince1970), .text(documentID)]
        )
    }

    public func markCloudOnly(documentID: String, isCloudOnly: Bool) async throws {
        try await db.execute(
            "UPDATE documents SET is_cloud_only = ?, updated_at = ? WHERE id = ?;",
            bindings: [.bool(isCloudOnly), .double(Date().timeIntervalSince1970), .text(documentID)]
        )
    }

    // MARK: - Unified Groups (Collections + Color Tags)

    public func upsertCollection(_ collection: CollectionItem) async throws {
        try await db.execute(
            """
            INSERT INTO collections (id, parent_id, name, color_hex, sort_order, created_at)
            VALUES (?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                parent_id = excluded.parent_id,
                name = excluded.name,
                color_hex = excluded.color_hex,
                sort_order = excluded.sort_order;
            """,
            bindings: [
                .text(collection.id),
                .optionalText(collection.parentID),
                .text(collection.name),
                .text(collection.colorHex),
                .int(collection.sortOrder),
                .double(collection.createdAt.timeIntervalSince1970),
            ]
        )
    }

    public func fetchCollections() async throws -> [CollectionItem] {
        let rows = try await db.query("SELECT * FROM collections ORDER BY sort_order ASC, name ASC;")
        return rows.map { row in
            CollectionItem(
                id: row.string("id") ?? "",
                parentID: row.string("parent_id"),
                name: row.string("name") ?? "",
                colorHex: row.string("color_hex") ?? "#007AFF",
                sortOrder: row.int("sort_order") ?? 0,
                createdAt: Date(timeIntervalSince1970: row.double("created_at") ?? 0)
            )
        }
    }

    public func deleteCollection(id: String) async throws {
        try await db.execute("DELETE FROM collections WHERE id = ?;", bindings: [.text(id)])
    }

    public func addDocument(_ docID: String, toCollection collectionID: String) async throws {
        try await db.execute(
            "INSERT OR IGNORE INTO document_collections (document_id, collection_id) VALUES (?, ?);",
            bindings: [.text(docID), .text(collectionID)]
        )
    }

    public func removeDocument(_ docID: String, fromCollection collectionID: String) async throws {
        try await db.execute(
            "DELETE FROM document_collections WHERE document_id = ? AND collection_id = ?;",
            bindings: [.text(docID), .text(collectionID)]
        )
    }

    public func fetchDocuments(inCollection collectionID: String, includeDescendants: Bool = true) async throws -> [Document] {
        let targetIDs: [String]
        if includeDescendants {
            let allCols = try await fetchCollections()
            targetIDs = descendantCollectionIDs(rootID: collectionID, all: allCols)
        } else {
            targetIDs = [collectionID]
        }

        let placeholders = targetIDs.map { _ in "?" }.joined(separator: ", ")
        let rows = try await db.query(
            """
            SELECT DISTINCT d.* FROM documents d
            INNER JOIN document_collections dc ON dc.document_id = d.id
            WHERE dc.collection_id IN (\(placeholders)) AND d.trashed_at IS NULL
            ORDER BY d.added_at DESC;
            """,
            bindings: targetIDs.map(SQLiteValue.text)
        )
        return try rows.map(decodeDocument)
    }

    public func fetchCollections(forDocument docID: String) async throws -> [CollectionItem] {
        let rows = try await db.query(
            """
            SELECT c.* FROM collections c
            INNER JOIN document_collections dc ON dc.collection_id = c.id
            WHERE dc.document_id = ?
            ORDER BY c.name ASC;
            """,
            bindings: [.text(docID)]
        )
        return rows.map { row in
            CollectionItem(
                id: row.string("id") ?? "",
                parentID: row.string("parent_id"),
                name: row.string("name") ?? "",
                colorHex: row.string("color_hex") ?? "#007AFF",
                sortOrder: row.int("sort_order") ?? 0,
                createdAt: Date(timeIntervalSince1970: row.double("created_at") ?? 0)
            )
        }
    }

    /// Single-query batch fetch mapping each documentID to its assigned Groups/Tags for fast list badges.
    public func fetchCollectionMapForAllDocuments() async throws -> [String: [CollectionItem]] {
        let rows = try await db.query(
            """
            SELECT dc.document_id, c.id, c.parent_id, c.name, c.color_hex, c.sort_order, c.created_at
            FROM document_collections dc
            INNER JOIN collections c ON c.id = dc.collection_id
            ORDER BY c.sort_order ASC, c.name ASC;
            """
        )
        var map: [String: [CollectionItem]] = [:]
        for row in rows {
            guard let docID = row.string("document_id") else { continue }
            let col = CollectionItem(
                id: row.string("id") ?? "",
                parentID: row.string("parent_id"),
                name: row.string("name") ?? "",
                colorHex: row.string("color_hex") ?? "#007AFF",
                sortOrder: row.int("sort_order") ?? 0,
                createdAt: Date(timeIntervalSince1970: row.double("created_at") ?? 0)
            )
            map[docID, default: []].append(col)
        }
        return map
    }

    // MARK: - Nested Tags

    public func upsertTag(_ tag: TagItem) async throws -> TagItem {
        let normalized = TagItem.normalize(tag.fullPath)
        let existingRows = try await db.query(
            "SELECT * FROM tags WHERE full_path = ? LIMIT 1;",
            bindings: [.text(normalized)]
        )
        if let existing = existingRows.first, let existingID = existing.string("id") {
            try await db.execute(
                "UPDATE tags SET color_hex = ? WHERE id = ?;",
                bindings: [.text(tag.colorHex), .text(existingID)]
            )
            return TagItem(
                id: existingID,
                fullPath: normalized,
                colorHex: tag.colorHex,
                createdAt: Date(timeIntervalSince1970: existing.double("created_at") ?? 0)
            )
        }

        let clean = TagItem(id: tag.id, fullPath: normalized, colorHex: tag.colorHex, createdAt: tag.createdAt)
        try await db.execute(
            "INSERT INTO tags (id, name, full_path, color_hex, created_at) VALUES (?, ?, ?, ?, ?);",
            bindings: [
                .text(clean.id),
                .text(clean.name),
                .text(clean.fullPath),
                .text(clean.colorHex),
                .double(clean.createdAt.timeIntervalSince1970),
            ]
        )
        return clean
    }

    public func fetchTags() async throws -> [TagItem] {
        let rows = try await db.query("SELECT * FROM tags ORDER BY full_path ASC;")
        return rows.map { row in
            TagItem(
                id: row.string("id") ?? "",
                fullPath: row.string("full_path") ?? "",
                colorHex: row.string("color_hex") ?? "#007AFF",
                createdAt: Date(timeIntervalSince1970: row.double("created_at") ?? 0)
            )
        }
    }

    public func deleteTag(id: String) async throws {
        try await db.execute("DELETE FROM tags WHERE id = ?;", bindings: [.text(id)])
    }

    public func assignTag(_ tagPath: String, colorHex: String = "#007AFF", toDocument docID: String) async throws -> TagItem {
        let tag = try await upsertTag(TagItem(fullPath: tagPath, colorHex: colorHex))
        try await db.execute(
            "INSERT OR IGNORE INTO document_tags (document_id, tag_id) VALUES (?, ?);",
            bindings: [.text(docID), .text(tag.id)]
        )
        if let doc = try await fetchDocument(id: docID) {
            try await reindexMetadata(for: doc)
        }
        return tag
    }

    public func removeTag(tagID: String, fromDocument docID: String) async throws {
        try await db.execute(
            "DELETE FROM document_tags WHERE document_id = ? AND tag_id = ?;",
            bindings: [.text(docID), .text(tagID)]
        )
        if let doc = try await fetchDocument(id: docID) {
            try await reindexMetadata(for: doc)
        }
    }

    public func fetchTags(forDocument docID: String) async throws -> [TagItem] {
        let rows = try await db.query(
            """
            SELECT t.* FROM tags t
            INNER JOIN document_tags dt ON dt.tag_id = t.id
            WHERE dt.document_id = ?
            ORDER BY t.full_path ASC;
            """,
            bindings: [.text(docID)]
        )
        return rows.map { row in
            TagItem(
                id: row.string("id") ?? "",
                fullPath: row.string("full_path") ?? "",
                colorHex: row.string("color_hex") ?? "#007AFF",
                createdAt: Date(timeIntervalSince1970: row.double("created_at") ?? 0)
            )
        }
    }

    public func fetchDocuments(withTagPrefix prefix: String) async throws -> [Document] {
        let normalized = TagItem.normalize(prefix)
        let rows = try await db.query(
            """
            SELECT DISTINCT d.* FROM documents d
            INNER JOIN document_tags dt ON dt.document_id = d.id
            INNER JOIN tags t ON t.id = dt.tag_id
            WHERE (t.full_path = ? OR t.full_path LIKE ?) AND d.trashed_at IS NULL
            ORDER BY d.added_at DESC;
            """,
            bindings: [.text(normalized), .text("\(normalized)/%")]
        )
        return try rows.map(decodeDocument)
    }

    // MARK: - Smart Views

    public func fetchSmartViews() async throws -> [SmartView] {
        let rows = try await db.query("SELECT * FROM smart_views ORDER BY sort_order ASC, name ASC;")
        return rows.map { row in
            let rulesJSON = row.string("rules_json") ?? "{}"
            let rules = (try? decodeJSON(SmartViewRuleSet.self, from: rulesJSON)) ?? SmartViewRuleSet()
            return SmartView(
                id: row.string("id") ?? "",
                name: row.string("name") ?? "",
                iconName: row.string("icon_name") ?? "sparkles",
                isBuiltin: row.bool("is_builtin"),
                rules: rules,
                sortOrder: row.int("sort_order") ?? 100
            )
        }
    }

    public func upsertSmartView(_ view: SmartView) async throws {
        let rulesJSON = try encodeJSON(view.rules)
        try await db.execute(
            """
            INSERT INTO smart_views (id, name, icon_name, is_builtin, rules_json, sort_order)
            VALUES (?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                name = excluded.name,
                icon_name = excluded.icon_name,
                rules_json = excluded.rules_json,
                sort_order = excluded.sort_order;
            """,
            bindings: [
                .text(view.id),
                .text(view.name),
                .text(view.iconName),
                .bool(view.isBuiltin),
                .text(rulesJSON),
                .int(view.sortOrder),
            ]
        )
    }

    public func deleteSmartView(id: String) async throws {
        try await db.execute("DELETE FROM smart_views WHERE id = ? AND is_builtin = 0;", bindings: [.text(id)])
    }

    public func evaluateSmartView(_ view: SmartView) async throws -> [Document] {
        let allDocs = try await fetchAllDocuments()
        let conditions = view.rules.conditions
        guard !conditions.isEmpty else { return allDocs }

        var annotatedDocIDs: Set<String> = []
        if conditions.contains(where: { $0.field == .hasAnnotations }) {
            annotatedDocIDs = Set(
                try await db.query("SELECT DISTINCT document_id FROM annotations;")
                    .compactMap { $0.string("document_id") }
            )
        }

        var tagsByDoc: [String: [String]] = [:]
        if conditions.contains(where: { $0.field == .tagPrefix }) {
            // Support both legacy nested tags AND unified Groups paths (e.g. "AI/LLM")
            let rows = try await db.query(
                """
                SELECT dt.document_id, t.full_path FROM document_tags dt
                INNER JOIN tags t ON t.id = dt.tag_id;
                """
            )
            for row in rows {
                if let docID = row.string("document_id"), let path = row.string("full_path") {
                    tagsByDoc[docID, default: []].append(path)
                }
            }
            let allCols = try await fetchCollections()
            let colMap = try await fetchCollectionMapForAllDocuments()
            for (docID, cols) in colMap {
                for c in cols {
                    tagsByDoc[docID, default: []].append(c.fullPath(in: allCols))
                    tagsByDoc[docID, default: []].append(c.name)
                }
            }
        }

        let now = Date()
        return allDocs.filter { doc in
            func matches(_ cond: SmartViewCondition) -> Bool {
                switch cond.field {
                case .format:
                    return doc.fileFormat.rawValue.caseInsensitiveCompare(cond.value) == .orderedSame
                case .isRead:
                    return doc.isRead == (cond.value.lowercased() == "true")
                case .isStarred:
                    return doc.isStarred == (cond.value.lowercased() == "true")
                case .isCloudOnly:
                    return doc.isCloudOnly == (cond.value.lowercased() == "true")
                case .hasAnnotations:
                    let has = annotatedDocIDs.contains(doc.id)
                    return has == (cond.value.lowercased() == "true")
                case .addedWithinDays:
                    let days = Double(cond.value) ?? 14
                    return now.timeIntervalSince(doc.addedAt) <= days * 86_400
                case .yearMin:
                    guard let minY = Int(cond.value), let y = doc.year else { return false }
                    return y >= minY
                case .yearMax:
                    guard let maxY = Int(cond.value), let y = doc.year else { return false }
                    return y <= maxY
                case .tagPrefix:
                    let prefix = TagItem.normalize(cond.value)
                    return (tagsByDoc[doc.id] ?? []).contains { $0 == prefix || $0.hasPrefix("\(prefix)/") }
                case .titleContains:
                    return doc.title.localizedCaseInsensitiveContains(cond.value)
                }
            }
            switch view.rules.matchMode {
            case .all: return conditions.allSatisfy(matches)
            case .any: return conditions.contains(where: matches)
            }
        }
    }

    // MARK: - Annotations

    public func upsertAnnotation(_ item: AnnotationItem) async throws {
        let boundsJSON = try encodeJSON(item.bounds)
        try await db.execute(
            """
            INSERT INTO annotations (
                id, document_id, kind, page_index, bounds_json,
                selected_text, note_text, color_hex, created_at, updated_at
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                kind = excluded.kind,
                page_index = excluded.page_index,
                bounds_json = excluded.bounds_json,
                selected_text = excluded.selected_text,
                note_text = excluded.note_text,
                color_hex = excluded.color_hex,
                updated_at = excluded.updated_at;
            """,
            bindings: [
                .text(item.id),
                .text(item.documentID),
                .text(item.kind.rawValue),
                .int(item.pageIndex),
                .text(boundsJSON),
                .text(item.selectedText),
                .optionalText(item.noteText),
                .text(item.colorHex),
                .double(item.createdAt.timeIntervalSince1970),
                .double(item.updatedAt.timeIntervalSince1970),
            ]
        )

        if let doc = try await fetchDocument(id: item.documentID) {
            try await reindexAnnotations(for: doc)
        }
    }

    public func fetchAnnotations(forDocument docID: String) async throws -> [AnnotationItem] {
        let rows = try await db.query(
            "SELECT * FROM annotations WHERE document_id = ? ORDER BY page_index ASC, created_at ASC;",
            bindings: [.text(docID)]
        )
        return rows.map { row in
            let bounds = (row.string("bounds_json").flatMap { try? decodeJSON([AnnotationRect].self, from: $0) }) ?? []
            return AnnotationItem(
                id: row.string("id") ?? "",
                documentID: row.string("document_id") ?? "",
                kind: AnnotationKind(rawValue: row.string("kind") ?? "highlight") ?? .highlight,
                pageIndex: row.int("page_index") ?? 0,
                bounds: bounds,
                selectedText: row.string("selected_text") ?? "",
                noteText: row.string("note_text"),
                colorHex: row.string("color_hex") ?? "#FFD60A",
                createdAt: Date(timeIntervalSince1970: row.double("created_at") ?? 0),
                updatedAt: Date(timeIntervalSince1970: row.double("updated_at") ?? 0)
            )
        }
    }

    public func deleteAnnotation(id: String, documentID: String) async throws {
        try await db.execute("DELETE FROM annotations WHERE id = ?;", bindings: [.text(id)])
        if let doc = try await fetchDocument(id: documentID) {
            try await reindexAnnotations(for: doc)
        }
    }

    // MARK: - Bidirectional Links

    public func replaceOutgoingLinks(from sourceDocID: String, links: [DocumentLink]) async throws {
        try await db.execute("DELETE FROM document_links WHERE source_doc_id = ?;", bindings: [.text(sourceDocID)])
        for link in links {
            try await db.execute(
                """
                INSERT INTO document_links (id, source_doc_id, target_doc_id, anchor_page, raw_syntax, created_at)
                VALUES (?, ?, ?, ?, ?, ?);
                """,
                bindings: [
                    .text(link.id),
                    .text(sourceDocID),
                    .text(link.targetDocID),
                    .optionalInt(link.anchorPage),
                    .text(link.rawSyntax),
                    .double(link.createdAt.timeIntervalSince1970),
                ]
            )
        }
    }

    public func addLink(_ link: DocumentLink) async throws {
        let existing = try await db.query(
            "SELECT id FROM document_links WHERE source_doc_id = ? AND target_doc_id = ? AND raw_syntax = ? LIMIT 1;",
            bindings: [.text(link.sourceDocID), .text(link.targetDocID), .text(link.rawSyntax)]
        )
        guard existing.isEmpty else { return }
        try await db.execute(
            """
            INSERT INTO document_links (id, source_doc_id, target_doc_id, anchor_page, raw_syntax, created_at)
            VALUES (?, ?, ?, ?, ?, ?);
            """,
            bindings: [
                .text(link.id),
                .text(link.sourceDocID),
                .text(link.targetDocID),
                .optionalInt(link.anchorPage),
                .text(link.rawSyntax),
                .double(link.createdAt.timeIntervalSince1970),
            ]
        )
    }

    public func fetchLinks(forDocument docID: String) async throws -> (outgoing: [DocumentLink], incoming: [DocumentLink]) {
        let outRows = try await db.query(
            "SELECT * FROM document_links WHERE source_doc_id = ? ORDER BY created_at DESC;",
            bindings: [.text(docID)]
        )
        let inRows = try await db.query(
            "SELECT * FROM document_links WHERE target_doc_id = ? ORDER BY created_at DESC;",
            bindings: [.text(docID)]
        )
        return (outRows.map(decodeLink), inRows.map(decodeLink))
    }

    // MARK: - Full-Text Indexing & Search (FTS5)

    public func reindexMetadata(for doc: Document) async throws {
        let tags = try await fetchTags(forDocument: doc.id).map(\.fullPath).joined(separator: " ")
        let authors = doc.authors.joined(separator: " ")
        let abstractText = doc.abstractText ?? ""
        let rawMeta = [doc.title, authors, doc.venue ?? "", abstractText].filter { !$0.isEmpty }.joined(separator: " — ")

        try await db.execute(
            "DELETE FROM fts_index WHERE doc_id = ? AND source_type = ?;",
            bindings: [.text(doc.id), .text(SearchSourceType.metadata.rawValue)]
        )
        try await db.execute(
            """
            INSERT INTO fts_index (doc_id, source_type, location, raw_excerpt, title, authors, tags, body)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?);
            """,
            bindings: [
                .text(doc.id),
                .text(SearchSourceType.metadata.rawValue),
                .null,
                .text(rawMeta),
                .text(CJKTokenizer.indexableText(doc.title)),
                .text(CJKTokenizer.indexableText(authors)),
                .text(CJKTokenizer.indexableText(tags)),
                .text(CJKTokenizer.indexableText(abstractText)),
            ]
        )
    }

    /// Indexes document body segments (e.g., PDF pages 1-based, or Markdown/TXT line chunks).
    public func indexBodySegments(
        for doc: Document,
        segments: [(location: Int, text: String)],
        sourceType: SearchSourceType = .body
    ) async throws {
        let tags = try await fetchTags(forDocument: doc.id).map(\.fullPath).joined(separator: " ")
        let indexedTitle = CJKTokenizer.indexableText(doc.title)
        let indexedAuthors = CJKTokenizer.indexableText(doc.authors.joined(separator: " "))
        let indexedTags = CJKTokenizer.indexableText(tags)

        try await db.execute("DELETE FROM document_contents WHERE document_id = ?;", bindings: [.text(doc.id)])
        try await db.execute(
            "DELETE FROM fts_index WHERE doc_id = ? AND source_type IN (?, ?);",
            bindings: [.text(doc.id), .text(SearchSourceType.body.rawValue), .text(SearchSourceType.note.rawValue)]
        )

        for seg in segments {
            let trimmed = seg.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            try await db.execute(
                "INSERT OR REPLACE INTO document_contents (document_id, location, text_content) VALUES (?, ?, ?);",
                bindings: [.text(doc.id), .int(seg.location), .text(trimmed)]
            )
            try await db.execute(
                """
                INSERT INTO fts_index (doc_id, source_type, location, raw_excerpt, title, authors, tags, body)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?);
                """,
                bindings: [
                    .text(doc.id),
                    .text(sourceType.rawValue),
                    .int(seg.location),
                    .text(trimmed),
                    .text(indexedTitle),
                    .text(indexedAuthors),
                    .text(indexedTags),
                    .text(CJKTokenizer.indexableText(trimmed)),
                ]
            )
        }
    }

    public func reindexAnnotations(for doc: Document) async throws {
        let annotations = try await fetchAnnotations(forDocument: doc.id)
        let tags = try await fetchTags(forDocument: doc.id).map(\.fullPath).joined(separator: " ")
        let indexedTitle = CJKTokenizer.indexableText(doc.title)
        let indexedAuthors = CJKTokenizer.indexableText(doc.authors.joined(separator: " "))
        let indexedTags = CJKTokenizer.indexableText(tags)

        try await db.execute(
            "DELETE FROM fts_index WHERE doc_id = ? AND source_type = ?;",
            bindings: [.text(doc.id), .text(SearchSourceType.annotation.rawValue)]
        )

        for ann in annotations {
            let combined = [ann.selectedText, ann.noteText ?? ""].filter { !$0.isEmpty }.joined(separator: " | ")
            guard !combined.isEmpty else { continue }
            try await db.execute(
                """
                INSERT INTO fts_index (doc_id, source_type, location, raw_excerpt, title, authors, tags, body)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?);
                """,
                bindings: [
                    .text(doc.id),
                    .text(SearchSourceType.annotation.rawValue),
                    .int(ann.pageIndex + 1),
                    .text(combined),
                    .text(indexedTitle),
                    .text(indexedAuthors),
                    .text(indexedTags),
                    .text(CJKTokenizer.indexableText(combined)),
                ]
            )
        }
    }

    public func search(query rawQuery: String, limit: Int = 50) async throws -> [SearchResult] {
        guard let ftsExpr = CJKTokenizer.buildFTSQuery(from: rawQuery) else {
            return []
        }

        let rows = try await db.query(
            """
            SELECT
                f.doc_id,
                f.source_type,
                f.location,
                f.raw_excerpt,
                bm25(fts_index, 0.0, 0.0, 0.0, 0.0, 10.0, 5.0, 4.0, 1.0) AS rank_score,
                d.title,
                d.authors_json,
                d.file_format
            FROM fts_index f
            INNER JOIN documents d ON d.id = f.doc_id
            WHERE fts_index MATCH ? AND d.trashed_at IS NULL
            ORDER BY rank_score ASC
            LIMIT ?;
            """,
            bindings: [.text(ftsExpr), .int(limit)]
        )

        return rows.map { row in
            let rawExcerpt = row.string("raw_excerpt") ?? ""
            let authorsJSON = row.string("authors_json") ?? "[]"
            let authors = (try? decodeJSON([String].self, from: authorsJSON)) ?? []
            let format = DocumentFormat(rawValue: row.string("file_format") ?? "pdf") ?? .pdf
            let source = SearchSourceType(rawValue: row.string("source_type") ?? "body") ?? .body
            return SearchResult(
                documentID: row.string("doc_id") ?? "",
                documentTitle: row.string("title") ?? "",
                authors: authors,
                fileFormat: format,
                sourceType: source,
                location: row.int("location"),
                snippet: CJKTokenizer.makeExcerpt(from: rawExcerpt, query: rawQuery),
                score: row.double("rank_score") ?? 0
            )
        }
    }

    // MARK: - Sync Metadata & Snapshot

    public func getSyncValue(for key: String) async throws -> String? {
        let rows = try await db.query("SELECT value FROM sync_metadata WHERE key = ? LIMIT 1;", bindings: [.text(key)])
        return rows.first?.string("value")
    }

    public func setSyncValue(_ value: String, for key: String) async throws {
        try await db.execute(
            "INSERT OR REPLACE INTO sync_metadata (key, value) VALUES (?, ?);",
            bindings: [.text(key), .text(value)]
        )
    }

    public func createSnapshot(to destinationURL: URL) async throws {
        try await db.vacuumInto(destinationURL: destinationURL)
    }

    // MARK: - Helpers

    private func decodeDocument(_ row: SQLiteRow) throws -> Document {
        let authorsJSON = row.string("authors_json") ?? "[]"
        let authors = (try? decodeJSON([String].self, from: authorsJSON)) ?? []
        let progress = row.string("reading_progress").flatMap { try? decodeJSON(ReadingProgress.self, from: $0) }
        return Document(
            id: row.string("id") ?? "",
            citeKey: row.string("cite_key") ?? "",
            title: row.string("title") ?? "",
            authors: authors,
            venue: row.string("venue"),
            year: row.int("year"),
            abstractText: row.string("abstract_text"),
            doi: row.string("doi"),
            arxivID: row.string("arxiv_id"),
            isbn: row.string("isbn"),
            citationCount: row.int("citation_count"),
            fileRelPath: row.string("file_rel_path") ?? "",
            fileFormat: DocumentFormat(rawValue: row.string("file_format") ?? "pdf") ?? .pdf,
            fileSize: row.int64("file_size") ?? 0,
            sha256: row.string("sha256") ?? "",
            isRead: row.bool("is_read"),
            isStarred: row.bool("is_starred"),
            isCloudOnly: row.bool("is_cloud_only"),
            readingProgress: progress,
            coverRelPath: row.string("cover_rel_path"),
            metadataStatus: MetadataStatus(rawValue: row.string("metadata_status") ?? "pending") ?? .pending,
            addedAt: Date(timeIntervalSince1970: row.double("added_at") ?? 0),
            updatedAt: Date(timeIntervalSince1970: row.double("updated_at") ?? 0),
            trashedAt: row.double("trashed_at").map { Date(timeIntervalSince1970: $0) }
        )
    }

    private func decodeLink(_ row: SQLiteRow) -> DocumentLink {
        DocumentLink(
            id: row.string("id") ?? "",
            sourceDocID: row.string("source_doc_id") ?? "",
            targetDocID: row.string("target_doc_id") ?? "",
            anchorPage: row.int("anchor_page"),
            rawSyntax: row.string("raw_syntax") ?? "",
            createdAt: Date(timeIntervalSince1970: row.double("created_at") ?? 0)
        )
    }

    private func descendantCollectionIDs(rootID: String, all: [CollectionItem]) -> [String] {
        var result: [String] = [rootID]
        var queue: [String] = [rootID]
        let byParent = Dictionary(grouping: all, by: { $0.parentID })
        while !queue.isEmpty {
            let current = queue.removeFirst()
            for child in byParent[current] ?? [] {
                result.append(child.id)
                queue.append(child.id)
            }
        }
        return result
    }

    private func encodeJSON<T: Encodable>(_ value: T) throws -> String {
        let data = try encoder.encode(value)
        return String(decoding: data, as: UTF8.self)
    }

    private func decodeJSON<T: Decodable>(_ type: T.Type, from string: String) throws -> T {
        try decoder.decode(type, from: Data(string.utf8))
    }
}
