@testable import FoliaCore
@testable import FoliaLibrary
@testable import FoliaMetadata
@testable import FoliaReader
import XCTest

final class FoliaLibraryTests: XCTestCase {
    func testImportDeduplicationRenameAndBidirectionalLinks() async throws {
        let tmpRoot = FileManager.default.temporaryDirectory.appendingPathComponent("folia_lib_\(UUID().uuidString)")
        let srcDir = FileManager.default.temporaryDirectory.appendingPathComponent("folia_src_\(UUID().uuidString)")
        defer {
            try? FileManager.default.removeItem(at: tmpRoot)
            try? FileManager.default.removeItem(at: srcDir)
        }
        try FileManager.default.createDirectory(at: srcDir, withIntermediateDirectories: true)

        let manager = try await LibraryManager(rootURL: tmpRoot)

        // Create sample TXT document
        let sampleFile = srcDir.appendingPathComponent("neural_scaling.txt")
        try "Scaling laws for neural language models.\n中文测试行：注意力机制。".write(to: sampleFile, atomically: true, encoding: .utf8)

        // First import succeeds
        let firstOutcomes = await manager.importURLs([sampleFile], autoEnrichMetadata: false)
        guard case let .imported(doc) = firstOutcomes.first else {
            return XCTFail("Expected successful import")
        }

        // Duplicate import blocked via SHA-256
        let dupOutcomes = await manager.importURLs([sampleFile], autoEnrichMetadata: false)
        guard case let .duplicate(_, existing) = dupOutcomes.first else {
            return XCTFail("Expected duplicate detection")
        }
        XCTAssertEqual(existing.id, doc.id)

        // Rename physical file via template
        var enrichedDoc = doc
        enrichedDoc.title = "Neural Scaling Laws"
        enrichedDoc.authors = ["Jared Kaplan"]
        enrichedDoc.year = 2020
        try await manager.repository.upsertDocument(enrichedDoc)
        let renamed = try await manager.renamePhysicalFile(for: enrichedDoc, template: "[年份]_[第一作者]_[短标题]")
        XCTAssertTrue(renamed.fileRelPath.hasSuffix("2020_Kaplan_Neural_Scaling_Laws.txt"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: manager.paths.resolveRelativePath(renamed.fileRelPath).path))

        // Create linked Markdown note & verify bidirectional link + FTS5 search
        let note = try await manager.createMarkdownNote(title: "Scaling Reading Notes", linkedTo: renamed)
        let links = try await manager.repository.fetchLinks(forDocument: renamed.id)
        XCTAssertEqual(links.incoming.count, 1)
        XCTAssertEqual(links.incoming.first?.sourceDocID, note.id)

        let searchHits = try await manager.repository.search(query: "注意力机制")
        XCTAssertEqual(searchHits.first?.documentID, renamed.id)
        XCTAssertEqual(searchHits.first?.location, 1)

        await manager.close()
    }

    func testRecursiveFolderImportMirrorsCollectionsHierarchy() async throws {
        let tmpRoot = FileManager.default.temporaryDirectory.appendingPathComponent("folia_folder_lib_\(UUID().uuidString)")
        let importFolder = FileManager.default.temporaryDirectory.appendingPathComponent("folia_folder_src_\(UUID().uuidString)/Research")
        let subFolder = importFolder.appendingPathComponent("LLM/RAG", isDirectory: true)
        defer {
            try? FileManager.default.removeItem(at: tmpRoot)
            try? FileManager.default.removeItem(at: importFolder.deletingLastPathComponent())
        }
        try FileManager.default.createDirectory(at: subFolder, withIntermediateDirectories: true)

        try "# Root Note\nTop level.".write(to: importFolder.appendingPathComponent("overview.md"), atomically: true, encoding: .utf8)
        try "Retrieval paper summary.".write(to: subFolder.appendingPathComponent("rag.txt"), atomically: true, encoding: .utf8)

        let manager = try await LibraryManager(rootURL: tmpRoot)
        let outcomes = await manager.importURLs([importFolder], autoEnrichMetadata: false)
        XCTAssertEqual(outcomes.count, 2)

        let cols = try await manager.repository.fetchCollections()
        let researchCol = try XCTUnwrap(cols.first { $0.name == "Research" })
        let llmCol = try XCTUnwrap(cols.first { $0.name == "LLM" && $0.parentID == researchCol.id })
        let ragCol = try XCTUnwrap(cols.first { $0.name == "RAG" && $0.parentID == llmCol.id })

        let allUnderResearch = try await manager.repository.fetchDocuments(inCollection: researchCol.id, includeDescendants: true)
        XCTAssertEqual(allUnderResearch.count, 2)

        let ragDocs = try await manager.repository.fetchDocuments(inCollection: ragCol.id, includeDescendants: false)
        XCTAssertEqual(ragDocs.count, 1)
        XCTAssertEqual(ragDocs.first?.title, "rag")

        await manager.close()
    }

    func testTrashRestorePreservesGroupsAndPhysicalPathAndRename() async throws {
        let tmpRoot = FileManager.default.temporaryDirectory.appendingPathComponent("folia_trash_\(UUID().uuidString)")
        let srcDir = FileManager.default.temporaryDirectory.appendingPathComponent("folia_trash_src_\(UUID().uuidString)")
        defer {
            try? FileManager.default.removeItem(at: tmpRoot)
            try? FileManager.default.removeItem(at: srcDir)
        }
        try FileManager.default.createDirectory(at: srcDir, withIntermediateDirectories: true)

        let manager = try await LibraryManager(rootURL: tmpRoot)
        let group = CollectionItem(name: "Core Papers")
        try await manager.repository.upsertCollection(group)

        let sampleFile = srcDir.appendingPathComponent("paper_a.txt")
        try "Spectrometer cavity benchmark content.".write(to: sampleFile, atomically: true, encoding: .utf8)

        let outcomes = await manager.importURLs([sampleFile], autoEnrichMetadata: false, collectionID: group.id)
        guard case let .imported(doc) = outcomes.first else {
            return XCTFail("Expected successful import")
        }

        // Rename title + physical file
        let renamed = try await manager.renameDocument(doc, newTitle: "Spectrometer Benchmark")
        XCTAssertEqual(renamed.title, "Spectrometer Benchmark")
        XCTAssertTrue(renamed.fileRelPath.hasSuffix("Spectrometer_Benchmark.txt"))
        let originalPhysicalURL = manager.paths.resolveRelativePath(renamed.fileRelPath)
        XCTAssertTrue(FileManager.default.fileExists(atPath: originalPhysicalURL.path))

        // Move to Trash -> disappears from normal views, group, search, and original folder
        try await manager.moveDocumentToTrash(id: renamed.id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: originalPhysicalURL.path))
        let activeDocs = try await manager.repository.fetchAllDocuments()
        XCTAssertTrue(activeDocs.isEmpty)
        let trashedDocs = try await manager.repository.fetchTrashedDocuments()
        XCTAssertEqual(trashedDocs.count, 1)

        // Restore from Trash -> returns to exact original file path & original group!
        let restored = try await manager.restoreDocumentFromTrash(id: renamed.id)
        XCTAssertNotNil(restored)
        XCTAssertTrue(FileManager.default.fileExists(atPath: originalPhysicalURL.path))
        let groupDocs = try await manager.repository.fetchDocuments(inCollection: group.id)
        XCTAssertEqual(groupDocs.count, 1)
        XCTAssertEqual(groupDocs.first?.id, renamed.id)

        await manager.close()
    }

    func testGroupOrganizedStorageAndSingleFileMultiGroupTagging() async throws {
        let tmpRoot = FileManager.default.temporaryDirectory.appendingPathComponent("folia_group_org_\(UUID().uuidString)")
        let srcDir = FileManager.default.temporaryDirectory.appendingPathComponent("folia_group_src_\(UUID().uuidString)")
        defer {
            try? FileManager.default.removeItem(at: tmpRoot)
            try? FileManager.default.removeItem(at: srcDir)
        }
        try FileManager.default.createDirectory(at: srcDir, withIntermediateDirectories: true)

        let manager = try await LibraryManager(rootURL: tmpRoot)
        let sampleFile = srcDir.appendingPathComponent("attention_paper.txt")
        try "Attention mechanism notes.".write(to: sampleFile, atomically: true, encoding: .utf8)

        let outcomes = await manager.importURLs([sampleFile], autoEnrichMetadata: false)
        guard case let .imported(doc) = outcomes.first else {
            return XCTFail("Expected import success")
        }
        XCTAssertTrue(doc.fileRelPath.hasPrefix("Documents/"))

        // Create nested group "AI/LLM" and assign -> physical file moves into AI/LLM/attention_paper.txt!
        let llmGroupRaw = try await manager.findOrCreateNestedGroup(path: "AI/LLM", colorHex: "#34C759")
        let llmGroup = try XCTUnwrap(llmGroupRaw)
        let movedDocRaw = try await manager.assignDocument(doc.id, toGroup: llmGroup.id)
        let movedDoc = try XCTUnwrap(movedDocRaw)
        XCTAssertEqual(movedDoc.fileRelPath, "AI/LLM/attention_paper.txt")
        XCTAssertTrue(FileManager.default.fileExists(atPath: manager.paths.resolveRelativePath("AI/LLM/attention_paper.txt").path))

        // Add same document to second group "MustRead" -> ONE physical file stays at AI/LLM, NO duplicate file!
        let secondGroupRaw = try await manager.findOrCreateNestedGroup(path: "MustRead", colorHex: "#FF9500")
        let secondGroup = try XCTUnwrap(secondGroupRaw)
        let taggedDocRaw = try await manager.assignDocument(doc.id, toGroup: secondGroup.id)
        let taggedDoc = try XCTUnwrap(taggedDocRaw)
        XCTAssertEqual(taggedDoc.fileRelPath, "AI/LLM/attention_paper.txt")
        XCTAssertFalse(FileManager.default.fileExists(atPath: manager.paths.resolveRelativePath("MustRead/attention_paper.txt").path))

        let docGroups = try await manager.repository.fetchCollections(forDocument: doc.id)
        XCTAssertEqual(docGroups.count, 2)

        // Remove from AI/LLM -> single physical file migrates cleanly into MustRead/attention_paper.txt!
        let relocatedRaw = try await manager.removeDocument(doc.id, fromGroup: llmGroup.id)
        let relocated = try XCTUnwrap(relocatedRaw)
        XCTAssertEqual(relocated.fileRelPath, "MustRead/attention_paper.txt")
        XCTAssertTrue(FileManager.default.fileExists(atPath: manager.paths.resolveRelativePath("MustRead/attention_paper.txt").path))

        await manager.close()
    }

    func testUnpackedEPUBPackageFolderAndDirectMultiImport() async throws {
        let tmpRoot = FileManager.default.temporaryDirectory.appendingPathComponent("folia_epub_pkg_lib_\(UUID().uuidString)")
        let srcDir = FileManager.default.temporaryDirectory.appendingPathComponent("folia_epub_pkg_src_\(UUID().uuidString)")
        defer {
            try? FileManager.default.removeItem(at: tmpRoot)
            try? FileManager.default.removeItem(at: srcDir)
        }

        func makeUnpackedEPUB(at epubDir: URL, title: String, author: String, chapterText: String) throws {
            let fm = FileManager.default
            try fm.createDirectory(at: epubDir.appendingPathComponent("META-INF"), withIntermediateDirectories: true)
            try fm.createDirectory(at: epubDir.appendingPathComponent("OEBPS"), withIntermediateDirectories: true)
            try "application/epub+zip".write(to: epubDir.appendingPathComponent("mimetype"), atomically: true, encoding: .utf8)
            try """
            <?xml version="1.0"?>
            <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
              <rootfiles>
                <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
              </rootfiles>
            </container>
            """.write(to: epubDir.appendingPathComponent("META-INF/container.xml"), atomically: true, encoding: .utf8)
            try """
            <?xml version="1.0" encoding="utf-8"?>
            <package xmlns="http://www.idpf.org/2007/opf" version="2.0">
              <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
                <dc:title>\(title)</dc:title>
                <dc:creator>\(author)</dc:creator>
              </metadata>
              <manifest>
                <item id="ch1" href="ch1.xhtml" media-type="application/xhtml+xml"/>
              </manifest>
              <spine>
                <itemref idref="ch1"/>
              </spine>
            </package>
            """.write(to: epubDir.appendingPathComponent("OEBPS/content.opf"), atomically: true, encoding: .utf8)
            try """
            <html xmlns="http://www.w3.org/1999/xhtml"><body><p>\(chapterText)</p></body></html>
            """.write(to: epubDir.appendingPathComponent("OEBPS/ch1.xhtml"), atomically: true, encoding: .utf8)
        }

        // Case 1: Folder "Books" containing Apple Books unpacked `.epub/` directory packages
        let booksDir = srcDir.appendingPathComponent("Books", isDirectory: true)
        let bookA = booksDir.appendingPathComponent("AlphaBook.epub", isDirectory: true)
        let bookB = booksDir.appendingPathComponent("BetaBook.epub", isDirectory: true)
        try makeUnpackedEPUB(at: bookA, title: "Alpha Book", author: "Alice", chapterText: "Chapter one of Alpha.")
        try makeUnpackedEPUB(at: bookB, title: "Beta Book", author: "Bob", chapterText: "Chapter one of Beta.")

        let manager = try await LibraryManager(rootURL: tmpRoot)
        let folderOutcomes = await manager.importURLs([booksDir], autoEnrichMetadata: false)
        let importedFromFolder = folderOutcomes.compactMap { outcome -> Document? in
            if case let .imported(doc) = outcome { return doc }
            return nil
        }
        XCTAssertEqual(importedFromFolder.count, 2)
        XCTAssertTrue(importedFromFolder.allSatisfy { $0.fileFormat == .epub })

        // Verify ONLY the "Books" folder became a Group (NEVER "AlphaBook.epub" or "BetaBook.epub"!)
        let colsAfterFolder = try await manager.repository.fetchCollections()
        XCTAssertEqual(colsAfterFolder.map(\.name), ["Books"])

        // Verify stored files are canonical single-file EPUB ZIPs readable by quick shelf extractor & EPUBEngine
        for doc in importedFromFolder {
            let storedURL = manager.paths.resolveRelativePath(doc.fileRelPath)
            var isDir: ObjCBool = false
            XCTAssertTrue(FileManager.default.fileExists(atPath: storedURL.path, isDirectory: &isDir))
            XCTAssertFalse(isDir.boolValue)
            let quick = EPUBEngine.extractQuickShelfMetadata(epubURL: storedURL)
            XCTAssertEqual(quick?.title, doc.title)
        }

        // Case 2: Re-importing directly selected unpacked `.epub/` packages -> deduped & ZERO fake groups created!
        let bookC = srcDir.appendingPathComponent("GammaBook.epub", isDirectory: true)
        try makeUnpackedEPUB(at: bookC, title: "Gamma Book", author: "Carol", chapterText: "Chapter one of Gamma.")
        let directOutcomes = await manager.importURLs([bookA, bookC], autoEnrichMetadata: false)
        XCTAssertEqual(directOutcomes.count, 2)
        if case .duplicate = directOutcomes[0] {} else { XCTFail("Expected duplicate on re-imported unpacked EPUB") }
        if case let .imported(gammaDoc) = directOutcomes[1] {
            XCTAssertEqual(gammaDoc.title, "Gamma Book")
            XCTAssertEqual(gammaDoc.fileFormat, .epub)
        } else {
            XCTFail("Expected GammaBook.epub package to import directly as an EPUB document")
        }
        let colsAfterDirect = try await manager.repository.fetchCollections()
        XCTAssertEqual(colsAfterDirect.map(\.name), ["Books"])

        // Case 3: Importing an empty folder creates ZERO ghost groups
        let emptyDir = srcDir.appendingPathComponent("EmptyFolder", isDirectory: true)
        try FileManager.default.createDirectory(at: emptyDir, withIntermediateDirectories: true)
        let emptyOutcomes = await manager.importURLs([emptyDir], autoEnrichMetadata: false)
        XCTAssertTrue(emptyOutcomes.isEmpty)
        let colsAfterEmpty = try await manager.repository.fetchCollections()
        XCTAssertEqual(colsAfterEmpty.map(\.name), ["Books"])

        await manager.close()
    }
}
