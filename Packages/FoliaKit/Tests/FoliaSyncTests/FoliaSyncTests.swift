@testable import FoliaCore
@testable import FoliaStorage
@testable import FoliaSync
import XCTest

private actor MockCloudDriveTransport: CloudDriveTransport {
    var manifest: SyncManifest?
    var files: [String: Data] = [:]
    var snapshots: [(meta: RemoteDBSnapshot, data: Data)] = []
    var uploadCount = 0

    func downloadManifest() async throws -> SyncManifest? { manifest }
    func uploadManifest(_ manifest: SyncManifest) async throws { self.manifest = manifest }

    func uploadFile(localURL: URL, relativePath: String, existingFileID: String?) async throws -> String {
        uploadCount += 1
        let data = try Data(contentsOf: localURL)
        let id = existingFileID ?? "remote-\(relativePath)"
        files[relativePath] = data
        return id
    }

    func downloadFile(remoteFileID: String?, relativePath: String, to localURL: URL) async throws {
        guard let data = files[relativePath] else {
            throw FoliaError.fileNotFound(relativePath)
        }
        try FileManager.default.createDirectory(at: localURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: localURL, options: .atomic)
    }

    func uploadDatabaseSnapshot(localURL: URL, name: String) async throws -> RemoteDBSnapshot {
        let data = try Data(contentsOf: localURL)
        let meta = RemoteDBSnapshot(
            id: "snap-\(snapshots.count + 1)",
            name: name,
            createdAt: Date().addingTimeInterval(Double(snapshots.count) * 10),
            sizeBytes: Int64(data.count)
        )
        snapshots.append((meta, data))
        return meta
    }

    func listDatabaseSnapshots() async throws -> [RemoteDBSnapshot] {
        snapshots.map(\.meta)
    }

    func deleteDatabaseSnapshot(id: String) async throws {
        snapshots.removeAll { $0.meta.id == id }
    }

    func downloadDatabaseSnapshot(id: String, to localURL: URL) async throws {
        guard let match = snapshots.first(where: { $0.meta.id == id }) else {
            throw FoliaError.fileNotFound(id)
        }
        try FileManager.default.createDirectory(at: localURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try match.data.write(to: localURL, options: .atomic)
    }
}

final class FoliaSyncTests: XCTestCase {
    func testIncrementalBackupThreeVersionRetentionAndOnDemandRestore() async throws {
        let deviceA = FileManager.default.temporaryDirectory.appendingPathComponent("folia_devA_\(UUID().uuidString)")
        let deviceB = FileManager.default.temporaryDirectory.appendingPathComponent("folia_devB_\(UUID().uuidString)")
        defer {
            try? FileManager.default.removeItem(at: deviceA)
            try? FileManager.default.removeItem(at: deviceB)
        }

        let pathsA = LibraryPaths(rootURL: deviceA)
        try pathsA.ensureDirectoriesExist()
        let repoA = try await FoliaRepository(databaseURL: pathsA.databaseURL)

        // Add a Markdown note and a large PDF file
        let noteURL = pathsA.notesURL.appendingPathComponent("idea.md")
        try "# Research Note\nKey insight.".write(to: noteURL, atomically: true, encoding: .utf8)
        let pdfURL = pathsA.papersURL.appendingPathComponent("paper.pdf")
        let pdfPayload = Data(repeating: 0x25, count: 65_536)
        try pdfPayload.write(to: pdfURL)

        let noteDoc = Document(
            id: "note-1",
            title: "Research Note",
            fileRelPath: "Notes/idea.md",
            fileFormat: .markdown,
            fileSize: 28,
            sha256: try FileHasher.sha256(of: noteURL)
        )
        let pdfDoc = Document(
            id: "pdf-1",
            title: "Large Paper",
            fileRelPath: "Papers/paper.pdf",
            fileFormat: .pdf,
            fileSize: Int64(pdfPayload.count),
            sha256: try FileHasher.sha256(of: pdfURL)
        )
        try await repoA.upsertDocument(noteDoc)
        try await repoA.upsertDocument(pdfDoc)

        let transport = MockCloudDriveTransport()
        let coordA = GoogleDriveBackupCoordinator(paths: pathsA, repository: repoA, transport: transport)

        // Backup #1 uploads both files
        let sum1 = try await coordA.performIncrementalBackup()
        XCTAssertEqual(sum1.uploadedFiles, 2)

        // Backup #2 without changes uploads 0 files!
        let sum2 = try await coordA.performIncrementalBackup()
        XCTAssertEqual(sum2.uploadedFiles, 0)
        XCTAssertEqual(sum2.skippedFiles, 2)

        // Backups #3 and #4 verify retention stays capped at 3 DB snapshots
        _ = try await coordA.performIncrementalBackup()
        let sum4 = try await coordA.performIncrementalBackup()
        XCTAssertEqual(sum4.retainedSnapshots, 3)
        let remainingSnaps = try await transport.listDatabaseSnapshots()
        XCTAssertEqual(remainingSnaps.count, 3)
        await repoA.close()

        // Restore onto brand-new Device B
        let pathsB = LibraryPaths(rootURL: deviceB)
        try pathsB.ensureDirectoriesExist()
        let repoBInitial = try await FoliaRepository(databaseURL: pathsB.databaseURL)
        let coordB = GoogleDriveBackupCoordinator(paths: pathsB, repository: repoBInitial, transport: transport)

        let restore = try await coordB.restoreToNewDevice()
        XCTAssertEqual(restore.eagerlyDownloadedNotes, 1)
        XCTAssertEqual(restore.cloudPlaceholderDocuments, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: pathsB.resolveRelativePath("Notes/idea.md").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: pathsB.resolveRelativePath("Papers/paper.pdf").path))

        // Open restored repo & verify on-demand PDF download
        let repoB = try await FoliaRepository(databaseURL: pathsB.databaseURL)
        let fetchedRestoredPDF = try await repoB.fetchDocument(id: "pdf-1")
        let restoredPDF = try XCTUnwrap(fetchedRestoredPDF)
        XCTAssertTrue(restoredPDF.isCloudOnly)

        let coordB2 = GoogleDriveBackupCoordinator(paths: pathsB, repository: repoB, transport: transport)
        let downloadedURL = try await coordB2.downloadOnDemand(document: restoredPDF)
        XCTAssertTrue(FileManager.default.fileExists(atPath: downloadedURL.path))
        let fetchedUpdatedPDF = try await repoB.fetchDocument(id: "pdf-1")
        let updatedPDF = try XCTUnwrap(fetchedUpdatedPDF)
        XCTAssertFalse(updatedPDF.isCloudOnly)
        await repoB.close()
    }

    func testZeroConfigCloudFolderDriveTransportBackupAndSnapshots() async throws {
        let libRoot = FileManager.default.temporaryDirectory.appendingPathComponent("folia_cf_lib_\(UUID().uuidString)")
        let cloudRoot = FileManager.default.temporaryDirectory.appendingPathComponent("folia_cf_cloud_\(UUID().uuidString)/FoliaBackup")
        defer {
            try? FileManager.default.removeItem(at: libRoot)
            try? FileManager.default.removeItem(at: cloudRoot.deletingLastPathComponent())
        }

        let paths = LibraryPaths(rootURL: libRoot)
        try paths.ensureDirectoriesExist()
        let repo = try await FoliaRepository(databaseURL: paths.databaseURL)

        let noteURL = paths.notesURL.appendingPathComponent("summary.md")
        try "# Cloud Sync Test".write(to: noteURL, atomically: true, encoding: .utf8)
        let note = Document(
            id: "cf-note-1",
            title: "Summary",
            fileRelPath: "Notes/summary.md",
            fileFormat: .markdown,
            fileSize: 17,
            sha256: try FileHasher.sha256(of: noteURL)
        )
        try await repo.upsertDocument(note)

        let transport = CloudFolderDriveTransport(backupRootURL: cloudRoot)
        let coordinator = GoogleDriveBackupCoordinator(paths: paths, repository: repo, transport: transport)

        let sum1 = try await coordinator.performIncrementalBackup()
        XCTAssertEqual(sum1.uploadedFiles, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: cloudRoot.appendingPathComponent("Files/Notes/summary.md").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: cloudRoot.appendingPathComponent("manifest.json").path))

        let snaps = try await coordinator.listSnapshots()
        XCTAssertEqual(snaps.count, 1)

        // Second incremental run uploads 0 unchanged files
        let sum2 = try await coordinator.performIncrementalBackup()
        XCTAssertEqual(sum2.uploadedFiles, 0)
        XCTAssertEqual(sum2.skippedFiles, 1)
        await repo.close()
    }
}
