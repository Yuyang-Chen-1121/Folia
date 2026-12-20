import FoliaCore
import FoliaMetadata
import FoliaReader
import FoliaStorage
import Foundation

public enum ImportOutcome: Sendable {
    case imported(Document)
    case duplicate(sourceURL: URL, existing: Document)
    case unsupported(sourceURL: URL)
    case failed(sourceURL: URL, reason: String)
}

public actor LibraryManager {
    public nonisolated let paths: LibraryPaths
    public nonisolated let repository: FoliaRepository
    public nonisolated let enricher: MetadataEnricher
    private let renameEngine = RenameTemplateEngine()

    public init(
        rootURL: URL,
        enricher: MetadataEnricher = MetadataEnricher()
    ) async throws {
        self.paths = LibraryPaths(rootURL: rootURL)
        try self.paths.ensureDirectoriesExist()
        self.repository = try await FoliaRepository(databaseURL: paths.databaseURL)
        self.enricher = enricher
    }

    public func close() async {
        await repository.close()
    }

    // MARK: - Import Pipeline (Files & Folders + Collection Mirroring + SHA-256 Deduplication)

    public func importURLs(
        _ urls: [URL],
        autoEnrichMetadata: Bool = true,
        renameTemplate: String? = nil,
        collectionID: String? = nil,
        mirrorFolderCollections: Bool = true
    ) async -> [ImportOutcome] {
        // Hold security-scoped access across BOTH planning and file reading/copying
        var scopedURLs: [URL] = []
        for url in urls {
            if url.startAccessingSecurityScopedResource() {
                scopedURLs.append(url)
            }
        }
        defer {
            for url in scopedURLs {
                url.stopAccessingSecurityScopedResource()
            }
        }

        let planned = await planImports(
            from: urls,
            baseCollectionID: collectionID,
            mirrorFolderCollections: mirrorFolderCollections
        )
        var outcomes: [ImportOutcome] = []

        for item in planned {
            let outcome = await importSingleFile(
                item.fileURL,
                autoEnrichMetadata: autoEnrichMetadata,
                renameTemplate: renameTemplate,
                collectionID: item.collectionID
            )
            // Even when a file is already in the library, still link it into the folder collection if requested
            if case let .duplicate(_, existing) = outcome, let targetCol = item.collectionID {
                try? await repository.addDocument(existing.id, toCollection: targetCol)
            }
            outcomes.append(outcome)
        }
        return outcomes
    }

    private func importSingleFile(
        _ sourceURL: URL,
        autoEnrichMetadata: Bool,
        renameTemplate: String?,
        collectionID: String?
    ) async -> ImportOutcome {
        let ext = sourceURL.pathExtension
        guard let format = DocumentFormat(fileExtension: ext) else {
            return .unsupported(sourceURL: sourceURL)
        }

        do {
            let fm = FileManager.default
            var srcIsDir: ObjCBool = false
            guard fm.fileExists(atPath: sourceURL.path, isDirectory: &srcIsDir) else {
                return .failed(sourceURL: sourceURL, reason: FoliaError.fileNotFound(sourceURL.path).localizedDescription)
            }

            // Apple Books & macOS often store `.epub` books as unpacked directory packages.
            // Deterministically repackage them into standard single-file EPUB ZIP archives so
            // hashing, deduplication, fast cover extraction, reading, and cloud backup all work cleanly.
            let packedEPUBData: Data?
            let hash: String
            if srcIsDir.boolValue {
                guard format == .epub else {
                    return .unsupported(sourceURL: sourceURL)
                }
                let data = try PureSwiftZIPExtractor.packEPUBDirectory(at: sourceURL)
                packedEPUBData = data
                hash = FileHasher.sha256(of: data)
            } else {
                packedEPUBData = nil
                hash = try FileHasher.sha256(of: sourceURL)
            }

            // 1. Streaming SHA-256 hash & deduplication check
            if let existing = try await repository.fetchDocument(sha256: hash) {
                if existing.isTrashed, let restored = try await restoreDocumentFromTrash(id: existing.id) {
                    if let collectionID {
                        try await repository.addDocument(restored.id, toCollection: collectionID)
                    }
                    return .imported(restored)
                }
                return .duplicate(sourceURL: sourceURL, existing: existing)
            }

            // 2. Copy/write raw file into Group-organized directory (or default format directory if ungrouped)
            let destDir: URL
            if let collectionID, let groupDir = await physicalDirectory(forCollectionID: collectionID) {
                destDir = groupDir
            } else {
                destDir = paths.directory(for: format)
            }
            try fm.createDirectory(at: destDir, withIntermediateDirectories: true)
            let destURL = renameEngine.uniqueURL(for: sourceURL.lastPathComponent, in: destDir)
            if let packedEPUBData {
                try packedEPUBData.write(to: destURL, options: .atomic)
            } else {
                try fm.copyItem(at: sourceURL, to: destURL)
            }

            let fileSize = (try? FileManager.default.attributesOfItem(atPath: destURL.path)[.size] as? Int64) ?? 0
            let relPath = paths.relativePath(for: destURL)
            var title = destURL.deletingPathExtension().lastPathComponent
            var authors: [String] = []
            var venue: String?
            var isbn: String?
            var preparedEbook: EPUBPackage?

            // 3. E-book preparation / MOBI silent transcoding on import
            if format == .epub {
                if let pkg = try? EPUBEngine.prepareBook(epubURL: destURL, sha256: hash, cacheRoot: paths.epubCacheURL) {
                    preparedEbook = pkg
                    if !pkg.title.isEmpty { title = pkg.title }
                    authors = pkg.authors
                    venue = pkg.publisher
                    isbn = pkg.isbn
                }
            } else if format.requiresTranscoding {
                if let pkg = try? MobiTranscoder.transcode(mobiURL: destURL, sha256: hash, cacheRoot: paths.mobiCacheURL) {
                    preparedEbook = pkg
                    if !pkg.title.isEmpty { title = pkg.title }
                    authors = pkg.authors
                    venue = pkg.publisher
                    isbn = pkg.isbn
                }
            }

            var doc = Document(
                title: title,
                authors: authors,
                venue: venue,
                isbn: isbn,
                fileRelPath: relPath,
                fileFormat: format,
                fileSize: fileSize,
                sha256: hash,
                metadataStatus: autoEnrichMetadata ? .pending : .manual
            )
            try await repository.upsertDocument(doc)

            if let collectionID {
                try await repository.addDocument(doc.id, toCollection: collectionID)
            }

            // 4. Index full-text content & existing annotations / links
            try await indexDocumentContent(doc, preloadedEbook: preparedEbook)

            // 5. Optional metadata enrichment & auto-rename
            if autoEnrichMetadata && (format == .pdf || format.isEbook) {
                if let enriched = await enrichDocumentMetadata(doc, renameTemplate: renameTemplate) {
                    doc = enriched
                }
            }

            return .imported(doc)
        } catch {
            return .failed(sourceURL: sourceURL, reason: error.localizedDescription)
        }
    }

    // MARK: - Metadata Enrichment & Auto-Renaming

    public func enrichDocumentMetadata(
        _ doc: Document,
        explicitHints: ExtractedIdentifiers? = nil,
        renameTemplate: String? = nil
    ) async -> Document? {
        let fileURL = paths.resolveRelativePath(doc.fileRelPath)
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return nil }

        let hints = explicitHints ?? ExtractedIdentifiers(doi: doc.doi, arxivID: doc.arxivID, isbn: doc.isbn)
        var sampleText: String?
        if doc.fileFormat.isEditableText {
            sampleText = try? String(PlainTextEngine.read(url: fileURL).text.prefix(4000))
        }

        guard let meta = await enricher.enrich(
            fileURL: fileURL,
            format: doc.fileFormat,
            explicitHints: hints,
            textSample: sampleText
        ) else {
            return nil
        }

        var updated = doc
        if let t = meta.title, IdentifierExtractor.isPlausibleTitle(t) { updated.title = t }
        if !meta.authors.isEmpty { updated.authors = meta.authors }
        if let v = meta.venue, !v.isEmpty { updated.venue = v }
        if let y = meta.year { updated.year = y }
        if let a = meta.abstractText, !a.isEmpty { updated.abstractText = a }
        if let d = meta.doi, !d.isEmpty { updated.doi = d }
        if let ax = meta.arxivID, !ax.isEmpty { updated.arxivID = ax }
        if let i = meta.isbn, !i.isEmpty { updated.isbn = i }
        if let cc = meta.citationCount { updated.citationCount = cc }

        updated.citeKey = Document.generateCiteKey(
            title: updated.title,
            authors: updated.authors,
            year: updated.year,
            fallbackID: updated.id
        )
        let isAuthoritative = meta.source != "filesystem" && meta.source != "pdf-embedded"
        updated.metadataStatus = isAuthoritative ? .enriched : .manual
        updated.updatedAt = Date()

        do {
            try await repository.upsertDocument(updated)
            // Only auto-rename on metadata fetch if we have meaningful metadata (avoid renaming to 2024_Unknown.pdf!)
            let hasReliableMeta = isAuthoritative || (!updated.authors.isEmpty && IdentifierExtractor.isPlausibleTitle(updated.title))
            if let template = renameTemplate, !template.isEmpty, updated.fileFormat != .markdown, hasReliableMeta {
                updated = try await renamePhysicalFile(for: updated, template: template)
            }
            return updated
        } catch {
            return updated
        }
    }

    public func renamePhysicalFile(for doc: Document, template: String) async throws -> Document {
        let currentURL = paths.resolveRelativePath(doc.fileRelPath)
        guard FileManager.default.fileExists(atPath: currentURL.path) else {
            return doc
        }
        let targetFilename = renameEngine.renderFilename(for: doc, template: template)
        let parentDir = currentURL.deletingLastPathComponent()
        let destinationURL = renameEngine.uniqueURL(for: targetFilename, in: parentDir, excluding: currentURL)

        if currentURL.standardizedFileURL == destinationURL.standardizedFileURL {
            return doc
        }

        try FileManager.default.moveItem(at: currentURL, to: destinationURL)
        var updated = doc
        updated.fileRelPath = paths.relativePath(for: destinationURL)
        updated.updatedAt = Date()
        try await repository.upsertDocument(updated)
        return updated
    }

    /// Renames a document's title and cleanly updates its physical filename in place.
    public func renameDocument(_ doc: Document, newTitle: String) async throws -> Document {
        let cleanTitle = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTitle.isEmpty else {
            throw FoliaError.invalidInput("Document title cannot be empty.")
        }

        var updated = doc
        updated.title = cleanTitle
        updated.metadataStatus = .manual
        updated.updatedAt = Date()

        let currentURL = paths.resolveRelativePath(doc.fileRelPath)
        if !doc.isTrashed && FileManager.default.fileExists(atPath: currentURL.path) {
            let ext = currentURL.pathExtension.isEmpty ? doc.fileFormat.defaultExtension : currentURL.pathExtension
            let safeStem = renameEngine.sanitizeComponent(cleanTitle)
            if !safeStem.isEmpty {
                let targetFilename = "\(safeStem).\(ext)"
                let parentDir = currentURL.deletingLastPathComponent()
                let destinationURL = renameEngine.uniqueURL(for: targetFilename, in: parentDir, excluding: currentURL)
                if currentURL.standardizedFileURL != destinationURL.standardizedFileURL {
                    try FileManager.default.moveItem(at: currentURL, to: destinationURL)
                    updated.fileRelPath = paths.relativePath(for: destinationURL)
                }
            }
        }

        try await repository.upsertDocument(updated)
        return updated
    }

    // MARK: - Markdown Notes & Bidirectional Links

    public func createMarkdownNote(
        title: String,
        linkedTo targetDocument: Document? = nil,
        initialContent: String? = nil
    ) async throws -> Document {
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "未命名笔记" : title
        let safeStem = renameEngine.sanitizeComponent(cleanTitle)
        let filename = "\(safeStem.isEmpty ? "Note" : safeStem).md"
        let destURL = renameEngine.uniqueURL(for: filename, in: paths.notesURL)

        let body: String
        let defaultLinkSyntax: String?
        if let target = targetDocument {
            let safeLabel = target.title
                .replacingOccurrences(of: "[", with: "(")
                .replacingOccurrences(of: "]", with: ")")
            defaultLinkSyntax = "[\(safeLabel)](folia://doc/\(target.id)#p1)"
        } else {
            defaultLinkSyntax = nil
        }

        if let initialContent {
            body = initialContent
        } else if let linkSyntax = defaultLinkSyntax {
            body = """
            # \(cleanTitle)

            关联文献：\(linkSyntax)

            ## 核心要点

            - 

            ## 思考与批注

            """
        } else {
            body = "# \(cleanTitle)\n\n"
        }

        try body.write(to: destURL, atomically: true, encoding: .utf8)
        let hash = FileHasher.sha256(of: body)
        let size = Int64(body.utf8.count)

        let note = Document(
            title: cleanTitle,
            fileRelPath: paths.relativePath(for: destURL),
            fileFormat: .markdown,
            fileSize: size,
            sha256: hash,
            isRead: true,
            metadataStatus: .manual
        )
        try await repository.upsertDocument(note)
        try await indexDocumentContent(note)

        if let target = targetDocument, let linkSyntax = defaultLinkSyntax {
            let link = DocumentLink(
                sourceDocID: note.id,
                targetDocID: target.id,
                anchorPage: 1,
                rawSyntax: linkSyntax
            )
            try await repository.addLink(link)
        }
        return note
    }

    public func saveTextDocument(
        _ doc: Document,
        content: String,
        encoding: DetectedTextEncoding = .utf8
    ) async throws -> Document {
        let fileURL = paths.resolveRelativePath(doc.fileRelPath)
        try PlainTextEngine.write(content, to: fileURL, encoding: encoding)

        let hash = try FileHasher.sha256(of: fileURL)
        let size = (try? FileManager.default.attributesOfItem(atPath: fileURL.path)[.size] as? Int64) ?? Int64(content.utf8.count)

        var updated = doc
        updated.sha256 = hash
        updated.fileSize = size
        updated.updatedAt = Date()
        try await repository.upsertDocument(updated)
        try await indexDocumentContent(updated)
        return updated
    }

    public func syncMarkdownLinks(for noteDoc: Document, content: String) async throws {
        let parsedRefs = MarkdownEngine.extractReferences(from: content)
        var resolvedLinks: [DocumentLink] = []
        var seenKeys = Set<String>()

        for ref in parsedRefs {
            var target: Document?
            if let byID = try await repository.fetchDocument(id: ref.targetKey) {
                target = byID
            } else if let byCiteKey = try await repository.fetchDocument(citeKey: ref.targetKey) {
                target = byCiteKey
            }
            if let target, target.id != noteDoc.id {
                let dedupKey = "\(target.id)#\(ref.anchorPage ?? -1)"
                guard seenKeys.insert(dedupKey).inserted else { continue }
                resolvedLinks.append(DocumentLink(
                    sourceDocID: noteDoc.id,
                    targetDocID: target.id,
                    anchorPage: ref.anchorPage,
                    rawSyntax: ref.rawSyntax
                ))
            }
        }
        try await repository.replaceOutgoingLinks(from: noteDoc.id, links: resolvedLinks)
    }

    // MARK: - Full-Text Indexing Pipeline

    public func indexDocumentContent(_ doc: Document, preloadedEbook: EPUBPackage? = nil) async throws {
        let fileURL = paths.resolveRelativePath(doc.fileRelPath)
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return }

        switch doc.fileFormat {
        case .pdf:
            let pages = PDFEngine.extractPageSegments(from: fileURL)
            try await repository.indexBodySegments(for: doc, segments: pages, sourceType: .body)
            let existingAnns = PDFEngine.extractStandardAnnotations(from: fileURL, documentID: doc.id)
            for ann in existingAnns {
                try await repository.upsertAnnotation(ann)
            }
        case .markdown:
            let (text, _) = try PlainTextEngine.read(url: fileURL)
            let chunks = PlainTextEngine.extractLineChunks(from: text)
            try await repository.indexBodySegments(for: doc, segments: chunks, sourceType: .note)
            try await syncMarkdownLinks(for: doc, content: text)
        case .txt:
            let (text, _) = try PlainTextEngine.read(url: fileURL)
            let chunks = PlainTextEngine.extractLineChunks(from: text)
            try await repository.indexBodySegments(for: doc, segments: chunks, sourceType: .body)
        case .epub:
            let pkg = try preloadedEbook ?? EPUBEngine.prepareBook(epubURL: fileURL, sha256: doc.sha256, cacheRoot: paths.epubCacheURL)
            let chapters = EPUBEngine.extractPlainTextSegments(from: pkg)
            try await repository.indexBodySegments(for: doc, segments: chapters, sourceType: .body)
        case .mobi, .azw:
            if let pkg = try? preloadedEbook ?? MobiTranscoder.transcode(mobiURL: fileURL, sha256: doc.sha256, cacheRoot: paths.mobiCacheURL) {
                let chapters = EPUBEngine.extractPlainTextSegments(from: pkg)
                try await repository.indexBodySegments(for: doc, segments: chapters, sourceType: .body)
            }
        }
    }

    // MARK: - Group-Organized Physical Storage (Zero Hash Folders, Single File Multi-Group Tagging)

    /// Resolves the human-readable filesystem directory for a Group (e.g. `<LibraryRoot>/AI/LLM/RAG`).
    public func physicalDirectory(forCollectionID collectionID: String) async -> URL? {
        guard let all = try? await repository.fetchCollections() else { return nil }
        let byID = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })
        guard let target = byID[collectionID] else { return nil }

        var segments: [String] = []
        var cursor: CollectionItem? = target
        var depth = 0
        while let current = cursor, depth < 24 {
            let safe = renameEngine.sanitizeComponent(current.name)
            if !safe.isEmpty { segments.append(safe) }
            cursor = current.parentID.flatMap { byID[$0] }
            depth += 1
        }
        guard !segments.isEmpty else { return nil }

        var dir = paths.rootURL
        for seg in segments.reversed() {
            dir = dir.appendingPathComponent(seg, isDirectory: true)
        }
        return dir
    }

    private func isInDefaultUncategorizedDirectory(_ relPath: String) -> Bool {
        let top = relPath.split(separator: "/").first.map(String.init) ?? ""
        return ["Papers", "Books", "Documents", "Notes"].contains(top) || !relPath.contains("/")
    }

    /// Assigns a document to a Group/Tag. Keeps ONE physical file on disk:
    /// - If the file is currently uncategorized, moves it cleanly into the Group's physical directory.
    /// - If the file already belongs to another Group, keeps the single original file untouched while tagging it in this Group too.
    @discardableResult
    public func assignDocument(_ docID: String, toGroup collectionID: String) async throws -> Document? {
        try await repository.addDocument(docID, toCollection: collectionID)
        guard var doc = try await repository.fetchDocument(id: docID), !doc.isTrashed else { return nil }

        if isInDefaultUncategorizedDirectory(doc.fileRelPath),
           let targetDir = await physicalDirectory(forCollectionID: collectionID) {
            doc = try await relocatePhysicalFile(doc, toDirectory: targetDir)
        }
        return doc
    }

    /// Removes a document from a Group/Tag. If its single physical file lived inside that Group's folder,
    /// smoothly relocates it into its next remaining Group (or default folder if now ungrouped).
    @discardableResult
    public func removeDocument(_ docID: String, fromGroup collectionID: String) async throws -> Document? {
        let oldGroupDir = await physicalDirectory(forCollectionID: collectionID)
        try await repository.removeDocument(docID, fromCollection: collectionID)
        guard var doc = try await repository.fetchDocument(id: docID), !doc.isTrashed else { return nil }

        let currentURL = paths.resolveRelativePath(doc.fileRelPath)
        if let oldDir = oldGroupDir,
           currentURL.deletingLastPathComponent().standardizedFileURL == oldDir.standardizedFileURL {
            let remaining = (try? await repository.fetchCollections(forDocument: docID)) ?? []
            let destDir: URL
            if let firstRemaining = remaining.first, let nextDir = await physicalDirectory(forCollectionID: firstRemaining.id) {
                destDir = nextDir
            } else {
                destDir = paths.directory(for: doc.fileFormat)
            }
            doc = try await relocatePhysicalFile(doc, toDirectory: destDir)
        }
        return doc
    }

    /// Creates nested groups from a slash-separated path like "AI/LLM/RAG" and returns the leaf Group.
    public func findOrCreateNestedGroup(path rawPath: String, colorHex: String = "#007AFF") async throws -> CollectionItem? {
        let segments = rawPath
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "#/"))
            .split(separator: "/")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !segments.isEmpty else { return nil }

        var cache = (try? await repository.fetchCollections()) ?? []
        var parentID: String?
        var leaf: CollectionItem?

        for (idx, seg) in segments.enumerated() {
            if let existing = cache.first(where: { $0.parentID == parentID && $0.name.caseInsensitiveCompare(seg) == .orderedSame }) {
                parentID = existing.id
                leaf = existing
            } else {
                let item = CollectionItem(
                    parentID: parentID,
                    name: seg,
                    colorHex: idx == segments.count - 1 ? colorHex : colorHex
                )
                try await repository.upsertCollection(item)
                cache.append(item)
                parentID = item.id
                leaf = item
            }
        }
        return leaf
    }

    private func relocatePhysicalFile(_ doc: Document, toDirectory targetDir: URL) async throws -> Document {
        let fm = FileManager.default
        let currentURL = paths.resolveRelativePath(doc.fileRelPath)
        guard fm.fileExists(atPath: currentURL.path) else { return doc }

        try fm.createDirectory(at: targetDir, withIntermediateDirectories: true)
        let destURL = renameEngine.uniqueURL(for: currentURL.lastPathComponent, in: targetDir, excluding: currentURL)
        guard currentURL.standardizedFileURL != destURL.standardizedFileURL else { return doc }

        try fm.moveItem(at: currentURL, to: destURL)
        var updated = doc
        updated.fileRelPath = paths.relativePath(for: destURL)
        updated.updatedAt = Date()
        try await repository.upsertDocument(updated)
        return updated
    }

    // MARK: - Trash, Restore, Deletion & Inbox Consumption

    /// Soft-deletes a document into Folia's in-app Trash using a clean human-readable filename (zero hash folders),
    /// while preserving its original Group path, multi-group tags, and annotations for exact restoration.
    public func moveDocumentToTrash(id: String) async throws {
        guard let doc = try await repository.fetchDocument(id: id), !doc.isTrashed else { return }
        let fm = FileManager.default
        let originalURL = paths.resolveRelativePath(doc.fileRelPath)

        if fm.fileExists(atPath: originalURL.path) {
            try fm.createDirectory(at: paths.trashURL, withIntermediateDirectories: true)
            let trashedFileURL = renameEngine.uniqueURL(for: originalURL.lastPathComponent, in: paths.trashURL)
            try fm.moveItem(at: originalURL, to: trashedFileURL)
            try await repository.setSyncValue(trashedFileURL.lastPathComponent, for: "trash_file:\(doc.id)")
        }

        try await repository.setDocumentTrashed(id: id, trashedAt: Date())
    }

    /// Restores a trashed document back to its exact original Group folder, tags, annotations, and search index.
    public func restoreDocumentFromTrash(id: String) async throws -> Document? {
        guard var doc = try await repository.fetchDocument(id: id) else { return nil }
        let fm = FileManager.default
        let originalURL = paths.resolveRelativePath(doc.fileRelPath)

        var trashedFile: URL?
        if let recordedName = try? await repository.getSyncValue(for: "trash_file:\(doc.id)") {
            let candidate = paths.trashURL.appendingPathComponent(recordedName)
            if fm.fileExists(atPath: candidate.path) { trashedFile = candidate }
        }
        // Backward compatibility with legacy trash/<docID>/<filename>
        if trashedFile == nil {
            let legacyDir = paths.trashURL.appendingPathComponent(doc.id, isDirectory: true)
            trashedFile = (try? fm.contentsOfDirectory(at: legacyDir, includingPropertiesForKeys: nil))?.first
        }

        if let trashedFile {
            let parentDir = originalURL.deletingLastPathComponent()
            try fm.createDirectory(at: parentDir, withIntermediateDirectories: true)
            let restoreDest = fm.fileExists(atPath: originalURL.path)
                ? renameEngine.uniqueURL(for: originalURL.lastPathComponent, in: parentDir)
                : originalURL
            try fm.moveItem(at: trashedFile, to: restoreDest)
            doc.fileRelPath = paths.relativePath(for: restoreDest)
            let legacyDir = paths.trashURL.appendingPathComponent(doc.id, isDirectory: true)
            if fm.fileExists(atPath: legacyDir.path) { try? fm.removeItem(at: legacyDir) }
        }

        doc.trashedAt = nil
        doc.updatedAt = Date()
        try await repository.upsertDocument(doc)
        try? await indexDocumentContent(doc)
        return doc
    }

    /// Permanently deletes a document from Folia Trash (moving physical file to macOS system Trash as final safety net).
    public func permanentlyDeleteDocument(id: String) async throws {
        guard let doc = try await repository.fetchDocument(id: id) else { return }
        let fm = FileManager.default
        let recordedName = try? await repository.getSyncValue(for: "trash_file:\(doc.id)")
        let legacyDir = paths.trashURL.appendingPathComponent(doc.id, isDirectory: true)
        let originalURL = paths.resolveRelativePath(doc.fileRelPath)

        try await repository.deleteDocument(id: id)

        if let recordedName {
            let trashedFile = paths.trashURL.appendingPathComponent(recordedName)
            if fm.fileExists(atPath: trashedFile.path) {
                var resultingURL: NSURL?
                if (try? fm.trashItem(at: trashedFile, resultingItemURL: &resultingURL)) == nil {
                    try? fm.removeItem(at: trashedFile)
                }
            }
        } else if fm.fileExists(atPath: legacyDir.path) {
            if let files = try? fm.contentsOfDirectory(at: legacyDir, includingPropertiesForKeys: nil) {
                for file in files {
                    var resultingURL: NSURL?
                    if (try? fm.trashItem(at: file, resultingItemURL: &resultingURL)) == nil {
                        try? fm.removeItem(at: file)
                    }
                }
            }
            try? fm.removeItem(at: legacyDir)
        } else if fm.fileExists(atPath: originalURL.path) {
            var resultingURL: NSURL?
            if (try? fm.trashItem(at: originalURL, resultingItemURL: &resultingURL)) == nil {
                try? fm.removeItem(at: originalURL)
            }
        }
    }

    /// Empties all documents currently in Folia Trash.
    public func emptyTrash() async throws {
        let trashed = try await repository.fetchTrashedDocuments()
        for doc in trashed {
            try await permanentlyDeleteDocument(id: doc.id)
        }
    }

    public func deleteDocument(id: String, moveFileToTrash: Bool = true) async throws {
        guard let doc = try await repository.fetchDocument(id: id) else { return }
        let fileURL = paths.resolveRelativePath(doc.fileRelPath)
        try await repository.deleteDocument(id: id)

        if FileManager.default.fileExists(atPath: fileURL.path) {
            if moveFileToTrash {
                var resultingURL: NSURL?
                do {
                    try FileManager.default.trashItem(at: fileURL, resultingItemURL: &resultingURL)
                } catch {
                    try? FileManager.default.removeItem(at: fileURL)
                }
            } else {
                try? FileManager.default.removeItem(at: fileURL)
            }
        }
    }

    /// Consumes files dropped into `.folia/inbox/` by the Share Extension or Shortcuts.
    public func consumeInbox(renameTemplate: String? = nil) async -> [ImportOutcome] {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(
            at: paths.inboxURL,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ), !items.isEmpty else {
            return []
        }

        let outcomes = await importURLs(items, autoEnrichMetadata: true, renameTemplate: renameTemplate)
        for item in items {
            try? fm.removeItem(at: item)
        }
        return outcomes
    }

    private struct PlannedImport {
        let fileURL: URL
        let collectionID: String?
    }

    private func findOrCreateCollection(
        named name: String,
        parentID: String?,
        cache: inout [CollectionItem]
    ) async -> String? {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return parentID }
        if let existing = cache.first(where: {
            $0.parentID == parentID && $0.name.localizedCaseInsensitiveCompare(clean) == .orderedSame
        }) {
            return existing.id
        }
        let created = CollectionItem(parentID: parentID, name: clean)
        do {
            try await repository.upsertCollection(created)
            cache.append(created)
            return created.id
        } catch {
            return parentID
        }
    }

    /// Returns true when a directory is actually a document package (e.g. Apple Books unpacked `.epub/` bundle),
    /// NOT an organizational folder that should be mirrored as a Group.
    private static func isDocumentPackageDirectory(_ url: URL) -> Bool {
        DocumentFormat(fileExtension: url.pathExtension) == .epub
    }

    private func planImports(
        from urls: [URL],
        baseCollectionID: String?,
        mirrorFolderCollections: Bool
    ) async -> [PlannedImport] {
        let fm = FileManager.default
        var collected: [PlannedImport] = []
        var existingCollections = (try? await repository.fetchCollections()) ?? []

        for rawURL in urls {
            let resolvedURL = ((rawURL as NSURL).filePathURL ?? rawURL).resolvingSymlinksInPath().standardizedFileURL

            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: resolvedURL.path, isDirectory: &isDir) else { continue }

            // Unpacked `.epub/` packages are single e-books — NEVER treat them as Group folders!
            if isDir.boolValue && !Self.isDocumentPackageDirectory(resolvedURL) {
                // Collect directory entries synchronously first (avoid holding NSDirectoryEnumerator across awaits)
                var discoveredFiles: [(url: URL, relativeFolderParts: [String])] = []
                if let enumerator = fm.enumerator(
                    at: resolvedURL,
                    includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey, .isPackageKey, .isSymbolicLinkKey],
                    options: [.skipsHiddenFiles, .skipsPackageDescendants]
                ) {
                    let basePath = resolvedURL.path
                    while let child = enumerator.nextObject() as? URL {
                        let name = child.lastPathComponent
                        if name.hasPrefix("._") || name == ".DS_Store" { continue }

                        let targetURL = child.resolvingSymlinksInPath().standardizedFileURL
                        var childIsDir: ObjCBool = false
                        guard fm.fileExists(atPath: targetURL.path, isDirectory: &childIsDir) else { continue }

                        if childIsDir.boolValue {
                            if Self.isDocumentPackageDirectory(targetURL) {
                                // Stop enumerating internal OEBPS/META-INF contents and import this `.epub/` bundle as one book
                                enumerator.skipDescendants()
                            } else {
                                continue
                            }
                        } else {
                            guard DocumentFormat(fileExtension: targetURL.pathExtension) != nil else { continue }
                        }

                        let parentPath = child.deletingLastPathComponent().standardizedFileURL.path
                        let relParts: [String]
                        if parentPath.hasPrefix(basePath + "/") {
                            let rel = String(parentPath.dropFirst(basePath.count + 1))
                            relParts = rel.split(separator: "/").map(String.init).filter { !$0.isEmpty }
                        } else {
                            relParts = []
                        }
                        discoveredFiles.append((targetURL, relParts))
                    }
                }

                // Never create an empty ghost Group when a selected folder has zero supported documents
                guard !discoveredFiles.isEmpty else { continue }

                discoveredFiles.sort { $0.url.path < $1.url.path }

                let rootFolderCollectionID: String?
                if mirrorFolderCollections {
                    rootFolderCollectionID = await findOrCreateCollection(
                        named: resolvedURL.lastPathComponent,
                        parentID: baseCollectionID,
                        cache: &existingCollections
                    )
                } else {
                    rootFolderCollectionID = baseCollectionID
                }

                for entry in discoveredFiles {
                    var targetColID = rootFolderCollectionID
                    if mirrorFolderCollections {
                        for folderName in entry.relativeFolderParts {
                            targetColID = await findOrCreateCollection(
                                named: folderName,
                                parentID: targetColID,
                                cache: &existingCollections
                            )
                        }
                    }
                    collected.append(PlannedImport(fileURL: entry.url, collectionID: targetColID))
                }
            } else if !resolvedURL.lastPathComponent.hasPrefix("._") {
                collected.append(PlannedImport(fileURL: resolvedURL, collectionID: baseCollectionID))
            }
        }
        return collected
    }
}
