@testable import FoliaCore
@testable import FoliaStorage
import XCTest

final class FoliaStorageTests: XCTestCase {
    func testDocumentCollectionsTagsAnnotationsAndFTS5() async throws {
        let repo = try await FoliaRepository(inMemory: true)

        let doc = Document(
            id: "doc-1",
            title: "Retrieval-Augmented Generation for Knowledge-Intensive NLP",
            authors: ["Patrick Lewis", "Ethan Perez"],
            venue: "NeurIPS",
            year: 2020,
            abstractText: "我们提出检索增强生成架构以提升大模型事实准确性。",
            doi: "10.5555/rag2020",
            fileRelPath: "Papers/2020_Lewis_RAG.pdf",
            fileFormat: .pdf,
            fileSize: 1024,
            sha256: "sha-rag-2020",
            isRead: false,
            isStarred: true
        )
        try await repo.upsertDocument(doc)

        // Collection hierarchy
        let rootCol = CollectionItem(id: "col-ai", name: "AI")
        let subCol = CollectionItem(id: "col-rag", parentID: "col-ai", name: "RAG")
        try await repo.upsertCollection(rootCol)
        try await repo.upsertCollection(subCol)
        try await repo.addDocument(doc.id, toCollection: subCol.id)

        let docsInRoot = try await repo.fetchDocuments(inCollection: rootCol.id, includeDescendants: true)
        XCTAssertEqual(docsInRoot.map(\.id), [doc.id])

        // Nested tags
        _ = try await repo.assignTag("#AI/LLM/RAG", colorHex: "#FF9500", toDocument: doc.id)
        let docsByParentTag = try await repo.fetchDocuments(withTagPrefix: "AI/LLM")
        XCTAssertEqual(docsByParentTag.map(\.id), [doc.id])

        // Annotations & FTS5 indexing
        let ann = AnnotationItem(
            documentID: doc.id,
            kind: .highlight,
            pageIndex: 2,
            bounds: [AnnotationRect(x: 10, y: 20, width: 200, height: 18)],
            selectedText: "non-parametric memory",
            noteText: "核心非参数记忆机制"
        )
        try await repo.upsertAnnotation(ann)

        // Body page segments
        try await repo.indexBodySegments(for: doc, segments: [
            (location: 1, text: "Introduction to dense passage retrieval and neural generation."),
            (location: 4, text: "实验表明检索增强生成在开放域问答上显著领先。"),
        ])

        // Search English body
        let enHits = try await repo.search(query: "dense passage")
        XCTAssertFalse(enHits.isEmpty)
        XCTAssertEqual(enHits.first?.location, 1)

        // Search Chinese body
        let cnHits = try await repo.search(query: "开放域问答")
        XCTAssertFalse(cnHits.isEmpty)
        XCTAssertEqual(cnHits.first?.location, 4)

        // Search Chinese annotation
        let annHits = try await repo.search(query: "非参数记忆")
        XCTAssertFalse(annHits.isEmpty)
        XCTAssertEqual(annHits.first?.sourceType, .annotation)
        XCTAssertEqual(annHits.first?.location, 3) // 1-based page

        // Smart Views
        let smartViews = try await repo.fetchSmartViews()
        let starredView = try XCTUnwrap(smartViews.first { $0.id == "builtin.starred" })
        let starredDocs = try await repo.evaluateSmartView(starredView)
        XCTAssertEqual(starredDocs.map(\.id), [doc.id])

        let annotatedView = try XCTUnwrap(smartViews.first { $0.id == "builtin.annotated" })
        let annotatedDocs = try await repo.evaluateSmartView(annotatedView)
        XCTAssertEqual(annotatedDocs.map(\.id), [doc.id])
    }

    func testVacuumIntoSnapshot() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("folia_snap_\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }

        let dbURL = dir.appendingPathComponent("source.sqlite")
        let snapURL = dir.appendingPathComponent("snapshot.sqlite")

        let repo = try await FoliaRepository(databaseURL: dbURL)
        try await repo.upsertDocument(Document(
            id: "snap-doc",
            title: "Snapshot Integrity Verification",
            fileRelPath: "Notes/snap.md",
            fileFormat: .markdown,
            sha256: "snap-hash"
        ))
        try await repo.createSnapshot(to: snapURL)
        await repo.close()

        let restored = try await FoliaRepository(databaseURL: snapURL)
        let fetched = try await restored.fetchDocument(id: "snap-doc")
        XCTAssertEqual(fetched?.title, "Snapshot Integrity Verification")
        await restored.close()
    }

    func testGalleryAndNotesBuiltinSmartViews() async throws {
        let repo = try await FoliaRepository(inMemory: true)

        try await repo.upsertDocument(Document(id: "pdf-1", title: "Paper", fileRelPath: "Papers/p.pdf", fileFormat: .pdf, sha256: "s1"))
        try await repo.upsertDocument(Document(id: "md-1", title: "Note A", fileRelPath: "Notes/a.md", fileFormat: .markdown, sha256: "s2"))
        try await repo.upsertDocument(Document(id: "md-2", title: "Note B", fileRelPath: "Notes/b.md", fileFormat: .markdown, sha256: "s3"))
        try await repo.upsertDocument(Document(id: "txt-1", title: "Plain", fileRelPath: "Docs/c.txt", fileFormat: .txt, sha256: "s4"))
        try await repo.upsertDocument(Document(id: "epub-1", title: "Alice", fileRelPath: "Books/alice.epub", fileFormat: .epub, sha256: "s5"))
        try await repo.upsertDocument(Document(id: "mobi-1", title: "Art of War", fileRelPath: "Books/war.mobi", fileFormat: .mobi, sha256: "s6"))
        try await repo.upsertDocument(Document(id: "azw-1", title: "Kindle Book", fileRelPath: "Books/k.azw3", fileFormat: .azw, sha256: "s7"))

        let smartViews = try await repo.fetchSmartViews()
        let galleryView = try XCTUnwrap(smartViews.first { $0.id == "builtin.gallery" })
        let galleryDocs = try await repo.evaluateSmartView(galleryView)
        XCTAssertEqual(Set(galleryDocs.map(\.id)), Set(["epub-1", "mobi-1", "azw-1"]))

        let notesView = try XCTUnwrap(smartViews.first { $0.id == "builtin.notes" })
        let notesDocs = try await repo.evaluateSmartView(notesView)
        XCTAssertEqual(Set(notesDocs.map(\.id)), Set(["md-1", "md-2"]))

        await repo.close()
    }
}

final class FTS5BenchmarkTests: XCTestCase {
    func testTenThousandDocumentsSearchUnder100ms() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("folia_bench_\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let dbURL = dir.appendingPathComponent("bench.sqlite")

        let repo = try await FoliaRepository(databaseURL: dbURL)
        let now = Date().timeIntervalSince1970

        // Batch insert 10,000 documents + FTS5 entries inside a single transaction
        try await repo.db.execRaw("BEGIN TRANSACTION;")
        for i in 0..<10_000 {
            let id = "doc-\(i)"
            let isTarget = (i == 7777 || i == 4242)
            let title = isTarget
                ? "高效检索增强神经网络架构研究 Transformer Scaling \(i)"
                : "Synthetic Research Paper Volume \(i) on Distributed Systems and Compilers"
            let body = isTarget
                ? "本文深入探讨了大规模向量索引与多模态推理延迟优化方法以及量化加速策略。"
                : "Experimental evaluation of cache locality, branch prediction, and memory bandwidth across benchmarks \(i)."
            try await repo.db.execute(
                """
                INSERT INTO documents (
                    id, cite_key, title, authors_json, file_rel_path, file_format,
                    file_size, sha256, is_read, is_starred, is_cloud_only, metadata_status, added_at, updated_at
                ) VALUES (?, ?, ?, '["Author A"]', ?, 'pdf', 100, ?, 0, 0, 0, 'enriched', ?, ?);
                """,
                bindings: [
                    .text(id), .text("key\(i)"), .text(title), .text("Papers/\(i).pdf"),
                    .text("sha-\(i)"), .double(now), .double(now),
                ]
            )
            try await repo.db.execute(
                """
                INSERT INTO fts_index (doc_id, source_type, location, raw_excerpt, title, authors, tags, body)
                VALUES (?, 'body', 1, ?, ?, 'Author A', 'AI', ?);
                """,
                bindings: [
                    .text(id),
                    .text(body),
                    .text(CJKTokenizer.indexableText(title)),
                    .text(CJKTokenizer.indexableText(body)),
                ]
            )
        }
        try await repo.db.execRaw("COMMIT TRANSACTION;")

        // Benchmark Chinese + English queries across 10,000 docs
        let t0 = CFAbsoluteTimeGetCurrent()
        let cnResults = try await repo.search(query: "多模态推理", limit: 20)
        let cnMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0

        let t1 = CFAbsoluteTimeGetCurrent()
        let enResults = try await repo.search(query: "Transformer Scaling", limit: 20)
        let enMs = (CFAbsoluteTimeGetCurrent() - t1) * 1000.0

        print(String(format: "[FTS5 10k Benchmark] CJK query: %.2f ms (%d hits) | EN query: %.2f ms (%d hits)", cnMs, cnResults.count, enMs, enResults.count))
        XCTAssertEqual(cnResults.count, 2)
        XCTAssertEqual(enResults.count, 2)
        XCTAssertLessThan(cnMs, 100.0, "FTS5 CJK query exceeded 100ms SLA")
        XCTAssertLessThan(enMs, 100.0, "FTS5 EN query exceeded 100ms SLA")
        await repo.close()
    }
}
