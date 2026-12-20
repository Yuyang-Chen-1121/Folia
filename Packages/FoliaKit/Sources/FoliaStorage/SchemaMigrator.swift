import FoliaCore
import Foundation

public enum SchemaMigrator {
    public static let currentVersion = 5

    public static func migrate(_ db: SQLiteDatabase) async throws {
        let version = try await db.userVersion()
        if version < 1 {
            try await applyV1(db)
        }
        if version < 2 {
            try await applyV2(db)
        }
        if version < 3 {
            try await applyV3(db)
        }
        if version < 4 {
            try await applyV4(db)
        }
        if version < 5 {
            try await applyV5(db)
        }
    }

    private static func applyV5(_ db: SQLiteDatabase) async throws {
        // Seed built-in Gallery (书架) & Notes (笔记) Smart Views for existing libraries
        let encoder = JSONEncoder()
        for view in SmartView.builtinViews where view.id == "builtin.gallery" || view.id == "builtin.notes" {
            let rulesData = try encoder.encode(view.rules)
            let rulesJSON = String(decoding: rulesData, as: UTF8.self)
            try await db.execute(
                """
                INSERT OR IGNORE INTO smart_views (id, name, icon_name, is_builtin, rules_json, sort_order)
                VALUES (?, ?, ?, ?, ?, ?);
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
        try await db.setUserVersion(5)
    }

    private static func applyV4(_ db: SQLiteDatabase) async throws {
        // Unified Group + Colored Tagging support
        try? await db.execute("ALTER TABLE collections ADD COLUMN color_hex TEXT NOT NULL DEFAULT '#007AFF';")
        try await db.setUserVersion(4)
    }

    private static func applyV3(_ db: SQLiteDatabase) async throws {
        // Add soft-delete column for in-app Trash & exact original-location restore
        try? await db.execute("ALTER TABLE documents ADD COLUMN trashed_at REAL;")
        try await db.execute("CREATE INDEX IF NOT EXISTS idx_documents_trashed ON documents(trashed_at);")
        try await db.setUserVersion(3)
    }

    private static func applyV2(_ db: SQLiteDatabase) async throws {
        // Remove deprecated built-in Unread smart view from existing databases
        try await db.execute("DELETE FROM smart_views WHERE id = 'builtin.unread';")
        try await db.setUserVersion(2)
    }

    private static func applyV1(_ db: SQLiteDatabase) async throws {
        let schemaSQL = """
        CREATE TABLE IF NOT EXISTS documents (
            id TEXT PRIMARY KEY,
            cite_key TEXT NOT NULL,
            title TEXT NOT NULL,
            authors_json TEXT NOT NULL DEFAULT '[]',
            venue TEXT,
            year INTEGER,
            abstract_text TEXT,
            doi TEXT,
            arxiv_id TEXT,
            isbn TEXT,
            citation_count INTEGER,
            file_rel_path TEXT NOT NULL,
            file_format TEXT NOT NULL,
            file_size INTEGER NOT NULL DEFAULT 0,
            sha256 TEXT NOT NULL UNIQUE,
            is_read INTEGER NOT NULL DEFAULT 0,
            is_starred INTEGER NOT NULL DEFAULT 0,
            is_cloud_only INTEGER NOT NULL DEFAULT 0,
            reading_progress TEXT,
            cover_rel_path TEXT,
            metadata_status TEXT NOT NULL DEFAULT 'pending',
            added_at REAL NOT NULL,
            updated_at REAL NOT NULL,
            trashed_at REAL
        );

        CREATE INDEX IF NOT EXISTS idx_documents_sha256 ON documents(sha256);
        CREATE INDEX IF NOT EXISTS idx_documents_cite_key ON documents(cite_key);
        CREATE INDEX IF NOT EXISTS idx_documents_added_at ON documents(added_at DESC);
        CREATE INDEX IF NOT EXISTS idx_documents_format ON documents(file_format);

        CREATE TABLE IF NOT EXISTS collections (
            id TEXT PRIMARY KEY,
            parent_id TEXT REFERENCES collections(id) ON DELETE CASCADE,
            name TEXT NOT NULL,
            color_hex TEXT NOT NULL DEFAULT '#007AFF',
            sort_order INTEGER NOT NULL DEFAULT 0,
            created_at REAL NOT NULL
        );

        CREATE TABLE IF NOT EXISTS document_collections (
            document_id TEXT NOT NULL REFERENCES documents(id) ON DELETE CASCADE,
            collection_id TEXT NOT NULL REFERENCES collections(id) ON DELETE CASCADE,
            PRIMARY KEY (document_id, collection_id)
        );
        CREATE INDEX IF NOT EXISTS idx_doc_collections_col ON document_collections(collection_id);

        CREATE TABLE IF NOT EXISTS tags (
            id TEXT PRIMARY KEY,
            name TEXT NOT NULL,
            full_path TEXT NOT NULL UNIQUE,
            color_hex TEXT NOT NULL DEFAULT '#007AFF',
            created_at REAL NOT NULL
        );

        CREATE TABLE IF NOT EXISTS document_tags (
            document_id TEXT NOT NULL REFERENCES documents(id) ON DELETE CASCADE,
            tag_id TEXT NOT NULL REFERENCES tags(id) ON DELETE CASCADE,
            PRIMARY KEY (document_id, tag_id)
        );
        CREATE INDEX IF NOT EXISTS idx_doc_tags_tag ON document_tags(tag_id);

        CREATE TABLE IF NOT EXISTS annotations (
            id TEXT PRIMARY KEY,
            document_id TEXT NOT NULL REFERENCES documents(id) ON DELETE CASCADE,
            kind TEXT NOT NULL,
            page_index INTEGER NOT NULL,
            bounds_json TEXT NOT NULL DEFAULT '[]',
            selected_text TEXT NOT NULL DEFAULT '',
            note_text TEXT,
            color_hex TEXT NOT NULL DEFAULT '#FFD60A',
            created_at REAL NOT NULL,
            updated_at REAL NOT NULL
        );
        CREATE INDEX IF NOT EXISTS idx_annotations_doc ON annotations(document_id, page_index);

        CREATE TABLE IF NOT EXISTS document_links (
            id TEXT PRIMARY KEY,
            source_doc_id TEXT NOT NULL REFERENCES documents(id) ON DELETE CASCADE,
            target_doc_id TEXT NOT NULL REFERENCES documents(id) ON DELETE CASCADE,
            anchor_page INTEGER,
            raw_syntax TEXT NOT NULL,
            created_at REAL NOT NULL
        );
        CREATE INDEX IF NOT EXISTS idx_links_source ON document_links(source_doc_id);
        CREATE INDEX IF NOT EXISTS idx_links_target ON document_links(target_doc_id);

        CREATE TABLE IF NOT EXISTS smart_views (
            id TEXT PRIMARY KEY,
            name TEXT NOT NULL,
            icon_name TEXT NOT NULL,
            is_builtin INTEGER NOT NULL DEFAULT 0,
            rules_json TEXT NOT NULL,
            sort_order INTEGER NOT NULL DEFAULT 100
        );

        CREATE TABLE IF NOT EXISTS document_contents (
            document_id TEXT NOT NULL REFERENCES documents(id) ON DELETE CASCADE,
            location INTEGER NOT NULL,
            text_content TEXT NOT NULL,
            PRIMARY KEY (document_id, location)
        );

        CREATE VIRTUAL TABLE IF NOT EXISTS fts_index USING fts5(
            doc_id UNINDEXED,
            source_type UNINDEXED,
            location UNINDEXED,
            raw_excerpt UNINDEXED,
            title,
            authors,
            tags,
            body,
            tokenize='unicode61'
        );

        CREATE TABLE IF NOT EXISTS sync_metadata (
            key TEXT PRIMARY KEY,
            value TEXT NOT NULL
        );
        """

        try await db.execRaw(schemaSQL)

        // Seed built-in Smart Views
        let encoder = JSONEncoder()
        for view in SmartView.builtinViews {
            let rulesData = try encoder.encode(view.rules)
            let rulesJSON = String(decoding: rulesData, as: UTF8.self)
            try await db.execute(
                """
                INSERT OR IGNORE INTO smart_views (id, name, icon_name, is_builtin, rules_json, sort_order)
                VALUES (?, ?, ?, ?, ?, ?);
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

        try await db.setUserVersion(1)
    }
}
