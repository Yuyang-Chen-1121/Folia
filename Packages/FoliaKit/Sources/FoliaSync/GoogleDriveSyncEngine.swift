import FoliaCore
import FoliaStorage
import Foundation

public struct RemoteDBSnapshot: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let createdAt: Date
    public let sizeBytes: Int64

    public init(id: String, name: String, createdAt: Date, sizeBytes: Int64) {
        self.id = id
        self.name = name
        self.createdAt = createdAt
        self.sizeBytes = sizeBytes
    }
}

public struct BackupSummary: Hashable, Sendable {
    public let uploadedFiles: Int
    public let skippedFiles: Int
    public let snapshotName: String
    public let retainedSnapshots: Int
    public let completedAt: Date
}

public struct RestoreSummary: Hashable, Sendable {
    public let restoredDatabaseSnapshot: String
    public let eagerlyDownloadedNotes: Int
    public let cloudPlaceholderDocuments: Int
}

/// Abstract cloud storage backend enabling clean unit tests, zero-config mounted Cloud Drive sync
/// (Google Drive for Desktop / iCloud Drive / OneDrive / Dropbox), and Google Drive REST v3 transport.
public protocol CloudDriveTransport: Sendable {
    func downloadManifest() async throws -> SyncManifest?
    func uploadManifest(_ manifest: SyncManifest) async throws
    func uploadFile(localURL: URL, relativePath: String, existingFileID: String?) async throws -> String
    func downloadFile(remoteFileID: String?, relativePath: String, to localURL: URL) async throws
    func uploadDatabaseSnapshot(localURL: URL, name: String) async throws -> RemoteDBSnapshot
    func listDatabaseSnapshots() async throws -> [RemoteDBSnapshot]
    func deleteDatabaseSnapshot(id: String) async throws
    func downloadDatabaseSnapshot(id: String, to localURL: URL) async throws
}

// MARK: - Zero-Config Auto-Detection of Mounted macOS Cloud Drives (Zero API Keys, Open-Source Safe)

public struct DetectedCloudDrive: Identifiable, Hashable, Sendable {
    public let id: String
    public let providerName: String
    public let accountLabel: String
    public let rootURL: URL
    public let iconName: String

    public var displayName: String {
        accountLabel.isEmpty ? providerName : "\(providerName) (\(accountLabel))"
    }

    public init(id: String, providerName: String, accountLabel: String, rootURL: URL, iconName: String) {
        self.id = id
        self.providerName = providerName
        self.accountLabel = accountLabel
        self.rootURL = rootURL
        self.iconName = iconName
    }
}

public enum CloudDriveDetector {
    /// Auto-discovers mounted Google Drive, iCloud Drive, OneDrive, and Dropbox folders on this Mac
    /// without storing any user credentials or requiring API keys.
    public static func detectInstalledDrives() -> [DetectedCloudDrive] {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        var drives: [DetectedCloudDrive] = []

        // 1. Google Drive / OneDrive / Dropbox under ~/Library/CloudStorage/
        let cloudStorage = home.appendingPathComponent("Library/CloudStorage", isDirectory: true)
        if let entries = try? fm.contentsOfDirectory(
            at: cloudStorage,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) {
            for entry in entries.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                let name = entry.lastPathComponent
                if name.hasPrefix("GoogleDrive-") {
                    let email = String(name.dropFirst("GoogleDrive-".count))
                    let myDrive = resolveGoogleMyDriveRoot(in: entry)
                    drives.append(DetectedCloudDrive(
                        id: "gdrive:\(entry.path)",
                        providerName: "Google Drive",
                        accountLabel: email,
                        rootURL: myDrive,
                        iconName: "externaldrive.badge.icloud"
                    ))
                } else if name.hasPrefix("OneDrive-") {
                    let label = String(name.dropFirst("OneDrive-".count))
                    drives.append(DetectedCloudDrive(
                        id: "onedrive:\(entry.path)",
                        providerName: "OneDrive",
                        accountLabel: label,
                        rootURL: entry,
                        iconName: "cloud"
                    ))
                } else if name.hasPrefix("Dropbox") {
                    drives.append(DetectedCloudDrive(
                        id: "dropbox:\(entry.path)",
                        providerName: "Dropbox",
                        accountLabel: "",
                        rootURL: entry,
                        iconName: "shippingbox"
                    ))
                }
            }
        }

        // 2. iCloud Drive
        let icloud = home.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs", isDirectory: true)
        if fm.fileExists(atPath: icloud.path) {
            drives.append(DetectedCloudDrive(
                id: "icloud:\(icloud.path)",
                providerName: "iCloud Drive",
                accountLabel: "",
                rootURL: icloud,
                iconName: "icloud"
            ))
        }

        // 3. Legacy ~/Dropbox
        let legacyDropbox = home.appendingPathComponent("Dropbox", isDirectory: true)
        if fm.fileExists(atPath: legacyDropbox.path) && !drives.contains(where: { $0.providerName == "Dropbox" }) {
            drives.append(DetectedCloudDrive(
                id: "dropbox:\(legacyDropbox.path)",
                providerName: "Dropbox",
                accountLabel: "",
                rootURL: legacyDropbox,
                iconName: "shippingbox"
            ))
        }

        return drives
    }

    private static func resolveGoogleMyDriveRoot(in mountURL: URL) -> URL {
        let fm = FileManager.default
        let candidates = ["My Drive", "我的云端硬盘", "我的雲端硬碟"]
        for name in candidates {
            let sub = mountURL.appendingPathComponent(name, isDirectory: true)
            if fm.fileExists(atPath: sub.path) {
                return sub
            }
        }
        return mountURL
    }
}

/// Zero-config CloudDriveTransport backed by any mounted Cloud Drive folder
/// (Google Drive for Desktop / iCloud Drive / OneDrive / Dropbox / NAS).
/// Preserves clean human-readable folder hierarchy, atomic SQLite snapshots, and 3-version rolling rollback.
public actor CloudFolderDriveTransport: CloudDriveTransport {
    public nonisolated let backupRootURL: URL
    private var filesRootURL: URL { backupRootURL.appendingPathComponent("Files", isDirectory: true) }
    private var snapshotsRootURL: URL { backupRootURL.appendingPathComponent("Snapshots", isDirectory: true) }
    private var manifestURL: URL { backupRootURL.appendingPathComponent("manifest.json") }

    public init(backupRootURL: URL) {
        self.backupRootURL = backupRootURL
    }

    private func ensureFolders() throws {
        let fm = FileManager.default
        try fm.createDirectory(at: backupRootURL, withIntermediateDirectories: true)
        try fm.createDirectory(at: filesRootURL, withIntermediateDirectories: true)
        try fm.createDirectory(at: snapshotsRootURL, withIntermediateDirectories: true)
    }

    public func downloadManifest() async throws -> SyncManifest? {
        guard FileManager.default.fileExists(atPath: manifestURL.path) else { return nil }
        let data = try Data(contentsOf: manifestURL)
        return try JSONDecoder().decode(SyncManifest.self, from: data)
    }

    public func uploadManifest(_ manifest: SyncManifest) async throws {
        try ensureFolders()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(manifest)
        try data.write(to: manifestURL, options: .atomic)
    }

    public func uploadFile(localURL: URL, relativePath: String, existingFileID: String?) async throws -> String {
        try ensureFolders()
        let dest = filesRootURL.appendingPathComponent(relativePath)
        let fm = FileManager.default
        try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try Data(contentsOf: localURL)
        try data.write(to: dest, options: .atomic)
        return relativePath
    }

    public func downloadFile(remoteFileID: String?, relativePath: String, to localURL: URL) async throws {
        let remotePath = remoteFileID ?? relativePath
        let src = filesRootURL.appendingPathComponent(remotePath)
        guard FileManager.default.fileExists(atPath: src.path) else {
            throw FoliaError.fileNotFound("Cloud backup file missing: \(remotePath)")
        }
        try FileManager.default.createDirectory(at: localURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try Data(contentsOf: src)
        try data.write(to: localURL, options: .atomic)
    }

    public func uploadDatabaseSnapshot(localURL: URL, name: String) async throws -> RemoteDBSnapshot {
        try ensureFolders()
        let dest = snapshotsRootURL.appendingPathComponent(name)
        let data = try Data(contentsOf: localURL)
        try data.write(to: dest, options: .atomic)
        return RemoteDBSnapshot(id: name, name: name, createdAt: Date(), sizeBytes: Int64(data.count))
    }

    public func listDatabaseSnapshots() async throws -> [RemoteDBSnapshot] {
        guard FileManager.default.fileExists(atPath: snapshotsRootURL.path) else { return [] }
        let files = (try? FileManager.default.contentsOfDirectory(
            at: snapshotsRootURL,
            includingPropertiesForKeys: [.creationDateKey, .contentModificationDateKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        )) ?? []

        var result: [RemoteDBSnapshot] = []
        for url in files where url.pathExtension.lowercased() == "sqlite" {
            let vals = try? url.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey, .fileSizeKey])
            let date = vals?.contentModificationDate ?? vals?.creationDate ?? Date()
            let size = Int64(vals?.fileSize ?? 0)
            result.append(RemoteDBSnapshot(id: url.lastPathComponent, name: url.lastPathComponent, createdAt: date, sizeBytes: size))
        }
        return result.sorted { $0.createdAt > $1.createdAt }
    }

    public func deleteDatabaseSnapshot(id: String) async throws {
        let target = snapshotsRootURL.appendingPathComponent(id)
        if FileManager.default.fileExists(atPath: target.path) {
            try FileManager.default.removeItem(at: target)
        }
    }

    public func downloadDatabaseSnapshot(id: String, to localURL: URL) async throws {
        let src = snapshotsRootURL.appendingPathComponent(id)
        guard FileManager.default.fileExists(atPath: src.path) else {
            throw FoliaError.fileNotFound("Snapshot not found: \(id)")
        }
        let data = try Data(contentsOf: src)
        try FileManager.default.createDirectory(at: localURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: localURL, options: .atomic)
    }
}

/// Production Google Drive REST API v3 client backed by Keychain OAuth 2.0 tokens.
public actor GoogleDriveAPIClient: CloudDriveTransport {
    private let oauth: GoogleOAuthClient
    private let session: URLSession
    private var rootFolderID: String?
    private var snapshotsFolderID: String?

    public init(oauth: GoogleOAuthClient, session: URLSession = .shared) {
        self.oauth = oauth
        self.session = session
    }

    public func downloadManifest() async throws -> SyncManifest? {
        let rootID = try await ensureRootFolder()
        guard let fileID = try await findFile(named: "manifest.json", inParent: rootID) else {
            return nil
        }
        let data = try await downloadMedia(fileID: fileID)
        return try JSONDecoder().decode(SyncManifest.self, from: data)
    }

    public func uploadManifest(_ manifest: SyncManifest) async throws {
        let rootID = try await ensureRootFolder()
        let data = try JSONEncoder().encode(manifest)
        let existingID = try await findFile(named: "manifest.json", inParent: rootID)
        _ = try await uploadData(data, name: "manifest.json", mimeType: "application/json", parentID: rootID, existingFileID: existingID)
    }

    public func uploadFile(localURL: URL, relativePath: String, existingFileID: String?) async throws -> String {
        let rootID = try await ensureRootFolder()
        let data = try Data(contentsOf: localURL)
        let targetID: String?
        if let existingFileID {
            targetID = existingFileID
        } else {
            targetID = try await findFile(named: relativePath, inParent: rootID)
        }
        return try await uploadData(data, name: relativePath, mimeType: "application/octet-stream", parentID: rootID, existingFileID: targetID)
    }

    public func downloadFile(remoteFileID: String?, relativePath: String, to localURL: URL) async throws {
        let fileID: String
        if let remoteFileID {
            fileID = remoteFileID
        } else {
            let rootID = try await ensureRootFolder()
            guard let found = try await findFile(named: relativePath, inParent: rootID) else {
                throw FoliaError.fileNotFound("Cloud file missing: \(relativePath)")
            }
            fileID = found
        }
        let data = try await downloadMedia(fileID: fileID)
        try FileManager.default.createDirectory(at: localURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: localURL, options: .atomic)
    }

    public func uploadDatabaseSnapshot(localURL: URL, name: String) async throws -> RemoteDBSnapshot {
        let folderID = try await ensureSnapshotsFolder()
        let data = try Data(contentsOf: localURL)
        let fileID = try await uploadData(data, name: name, mimeType: "application/x-sqlite3", parentID: folderID, existingFileID: nil)
        return RemoteDBSnapshot(id: fileID, name: name, createdAt: Date(), sizeBytes: Int64(data.count))
    }

    public func listDatabaseSnapshots() async throws -> [RemoteDBSnapshot] {
        let folderID = try await ensureSnapshotsFolder()
        let token = try await oauth.validAccessToken()
        let q = "'\(folderID)' in parents and trashed = false"
        var comps = URLComponents(string: "https://www.googleapis.com/drive/v3/files")!
        comps.queryItems = [
            URLQueryItem(name: "q", value: q),
            URLQueryItem(name: "orderBy", value: "createdTime desc"),
            URLQueryItem(name: "fields", value: "files(id,name,createdTime,size)"),
        ]
        var req = URLRequest(url: comps.url!)
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await session.data(for: req)
        try validateHTTP(response, context: "list snapshots")

        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let files = (json?["files"] as? [[String: Any]]) ?? []
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]

        return files.compactMap { obj -> RemoteDBSnapshot? in
            guard let id = obj["id"] as? String, let name = obj["name"] as? String else { return nil }
            let createdStr = obj["createdTime"] as? String ?? ""
            let date = iso.date(from: createdStr) ?? Date()
            let size = Int64(obj["size"] as? String ?? "0") ?? 0
            return RemoteDBSnapshot(id: id, name: name, createdAt: date, sizeBytes: size)
        }
    }

    public func deleteDatabaseSnapshot(id: String) async throws {
        let token = try await oauth.validAccessToken()
        var req = URLRequest(url: URL(string: "https://www.googleapis.com/drive/v3/files/\(id)")!)
        req.httpMethod = "DELETE"
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (_, response) = try await session.data(for: req)
        try validateHTTP(response, context: "delete snapshot")
    }

    public func downloadDatabaseSnapshot(id: String, to localURL: URL) async throws {
        let data = try await downloadMedia(fileID: id)
        try FileManager.default.createDirectory(at: localURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: localURL, options: .atomic)
    }

    // MARK: - Drive v3 Low-Level Helpers

    private func ensureRootFolder() async throws -> String {
        if let rootFolderID { return rootFolderID }
        if let existing = try await findFile(named: "FoliaBackup", inParent: nil, isFolder: true) {
            rootFolderID = existing
            return existing
        }
        let created = try await createFolder(named: "FoliaBackup", parentID: nil)
        rootFolderID = created
        return created
    }

    private func ensureSnapshotsFolder() async throws -> String {
        if let snapshotsFolderID { return snapshotsFolderID }
        let rootID = try await ensureRootFolder()
        if let existing = try await findFile(named: "db_snapshots", inParent: rootID, isFolder: true) {
            snapshotsFolderID = existing
            return existing
        }
        let created = try await createFolder(named: "db_snapshots", parentID: rootID)
        snapshotsFolderID = created
        return created
    }

    private func findFile(named name: String, inParent parentID: String?, isFolder: Bool = false) async throws -> String? {
        let token = try await oauth.validAccessToken()
        let escaped = name.replacingOccurrences(of: "'", with: "\\'")
        var clauses = ["name = '\(escaped)'", "trashed = false"]
        if let parentID { clauses.append("'\(parentID)' in parents") }
        if isFolder { clauses.append("mimeType = 'application/vnd.google-apps.folder'") }

        var comps = URLComponents(string: "https://www.googleapis.com/drive/v3/files")!
        comps.queryItems = [
            URLQueryItem(name: "q", value: clauses.joined(separator: " and ")),
            URLQueryItem(name: "fields", value: "files(id)"),
            URLQueryItem(name: "pageSize", value: "1"),
        ]
        var req = URLRequest(url: comps.url!)
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await session.data(for: req)
        try validateHTTP(response, context: "find \(name)")
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        return (json?["files"] as? [[String: Any]])?.first?["id"] as? String
    }

    private func createFolder(named name: String, parentID: String?) async throws -> String {
        let token = try await oauth.validAccessToken()
        var meta: [String: Any] = [
            "name": name,
            "mimeType": "application/vnd.google-apps.folder",
        ]
        if let parentID { meta["parents"] = [parentID] }
        var req = URLRequest(url: URL(string: "https://www.googleapis.com/drive/v3/files")!)
        req.httpMethod = "POST"
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: meta)
        let (data, response) = try await session.data(for: req)
        try validateHTTP(response, context: "create folder \(name)")
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        guard let id = json?["id"] as? String else {
            throw FoliaError.syncFailed("Drive create folder response missing ID.")
        }
        return id
    }

    private func uploadData(
        _ data: Data,
        name: String,
        mimeType: String,
        parentID: String,
        existingFileID: String?
    ) async throws -> String {
        let token = try await oauth.validAccessToken()
        let boundary = "FoliaBoundary-\(UUID().uuidString)"
        let urlString: String
        let method: String
        var meta: [String: Any] = ["name": name]
        if let existingFileID {
            urlString = "https://www.googleapis.com/upload/drive/v3/files/\(existingFileID)?uploadType=multipart"
            method = "PATCH"
        } else {
            urlString = "https://www.googleapis.com/upload/drive/v3/files?uploadType=multipart"
            method = "POST"
            meta["parents"] = [parentID]
        }

        let metaData = try JSONSerialization.data(withJSONObject: meta)
        var body = Data()
        body.append(Data("--\(boundary)\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n".utf8))
        body.append(metaData)
        body.append(Data("\r\n--\(boundary)\r\nContent-Type: \(mimeType)\r\n\r\n".utf8))
        body.append(data)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))

        var req = URLRequest(url: URL(string: urlString)!)
        req.httpMethod = method
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("multipart/related; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        req.httpBody = body

        let (respData, response) = try await session.data(for: req)
        try validateHTTP(response, context: "upload \(name)")
        let json = try JSONSerialization.jsonObject(with: respData) as? [String: Any]
        guard let id = json?["id"] as? String else {
            throw FoliaError.syncFailed("Upload response missing file ID for \(name).")
        }
        return id
    }

    private func downloadMedia(fileID: String) async throws -> Data {
        let token = try await oauth.validAccessToken()
        var req = URLRequest(url: URL(string: "https://www.googleapis.com/drive/v3/files/\(fileID)?alt=media")!)
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await session.data(for: req)
        try validateHTTP(response, context: "download \(fileID)")
        return data
    }

    private func validateHTTP(_ response: URLResponse, context: String) throws {
        guard let http = response as? HTTPURLResponse else {
            throw FoliaError.syncFailed("Non-HTTP response during \(context)")
        }
        guard (200..<300).contains(http.statusCode) else {
            throw FoliaError.syncFailed("Google Drive HTTP \(http.statusCode) during \(context)")
        }
    }
}

/// Orchestrates incremental snapshots, 3-version DB rollback, and new-device on-demand restore.
public actor GoogleDriveBackupCoordinator {
    public static let maxRetainedSnapshots = 3

    private let paths: LibraryPaths
    private let repository: FoliaRepository
    private let transport: any CloudDriveTransport

    public init(paths: LibraryPaths, repository: FoliaRepository, transport: any CloudDriveTransport) {
        self.paths = paths
        self.repository = repository
        self.transport = transport
    }

    public func performIncrementalBackup(progress: (@Sendable (Double, String) -> Void)? = nil) async throws -> BackupSummary {
        progress?(0.05, "扫描本地文献库清单…")
        let previousLocal = ManifestManager.load(from: paths.manifestURL)
        var localManifest = try ManifestManager.scanLibrary(paths: paths, existingManifest: previousLocal)

        progress?(0.15, "获取云端清单比对增量…")
        let remoteManifest = try await transport.downloadManifest()
        let diff = ManifestManager.diff(local: localManifest, remote: remoteManifest)

        // Upload only added or modified physical files
        let totalUploads = max(diff.filesToUpload.count, 1)
        for (idx, entry) in diff.filesToUpload.enumerated() {
            let fraction = 0.2 + 0.55 * (Double(idx) / Double(totalUploads))
            progress?(fraction, "上传增量文件 (\(idx + 1)/\(diff.filesToUpload.count))：\(entry.relativePath)")
            let localFile = paths.resolveRelativePath(entry.relativePath)
            let remoteID = try await transport.uploadFile(
                localURL: localFile,
                relativePath: entry.relativePath,
                existingFileID: entry.remoteFileID
            )
            var updatedEntry = entry
            updatedEntry.remoteFileID = remoteID
            localManifest.entries[entry.relativePath] = updatedEntry
        }

        // Preserve remoteFileIDs for unchanged entries
        if let remoteEntries = remoteManifest?.entries {
            for (path, remoteEntry) in remoteEntries where localManifest.entries[path]?.remoteFileID == nil {
                localManifest.entries[path]?.remoteFileID = remoteEntry.remoteFileID
            }
        }

        // Consistent SQLite VACUUM INTO snapshot
        progress?(0.80, "生成 SQLite 一致性快照…")
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd_HHmmss"
        let snapName = "folia_\(formatter.string(from: Date())).sqlite"
        let tmpSnapURL = FileManager.default.temporaryDirectory.appendingPathComponent("folia_snap_\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: tmpSnapURL) }

        try await repository.createSnapshot(to: tmpSnapURL)

        progress?(0.88, "上传数据库快照并维护 3 版本轮转…")
        _ = try await transport.uploadDatabaseSnapshot(localURL: tmpSnapURL, name: snapName)

        // Retain strictly the latest 3 database snapshots
        let snapshots = try await transport.listDatabaseSnapshots().sorted { $0.createdAt > $1.createdAt }
        if snapshots.count > Self.maxRetainedSnapshots {
            for stale in snapshots.dropFirst(Self.maxRetainedSnapshots) {
                try await transport.deleteDatabaseSnapshot(id: stale.id)
            }
        }
        let retainedCount = min(snapshots.count, Self.maxRetainedSnapshots)

        progress?(0.95, "更新云端与本地清单…")
        localManifest.updatedAt = Date()
        try await transport.uploadManifest(localManifest)
        try ManifestManager.save(localManifest, to: paths.manifestURL)
        try await repository.setSyncValue(ISO8601DateFormatter().string(from: localManifest.updatedAt), for: "last_backup_at")

        progress?(1.0, "云备份完成")
        return BackupSummary(
            uploadedFiles: diff.filesToUpload.count,
            skippedFiles: diff.unchangedCount,
            snapshotName: snapName,
            retainedSnapshots: retainedCount,
            completedAt: Date()
        )
    }

    public func listSnapshots() async throws -> [RemoteDBSnapshot] {
        try await transport.listDatabaseSnapshots().sorted { $0.createdAt > $1.createdAt }
    }

    /// Rolls back the local SQLite database to one of the last 3 cloud snapshots.
    public func rollbackDatabase(to snapshot: RemoteDBSnapshot) async throws {
        let tmpRestore = FileManager.default.temporaryDirectory.appendingPathComponent("folia_rollback_\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: tmpRestore) }

        try await transport.downloadDatabaseSnapshot(id: snapshot.id, to: tmpRestore)

        let safetyCopy = paths.metadataDirURL.appendingPathComponent("folia_pre_rollback.sqlite")
        let fm = FileManager.default
        await repository.close()

        if fm.fileExists(atPath: safetyCopy.path) {
            try? fm.removeItem(at: safetyCopy)
        }
        if fm.fileExists(atPath: paths.databaseURL.path) {
            try fm.copyItem(at: paths.databaseURL, to: safetyCopy)
            try fm.removeItem(at: paths.databaseURL)
        }
        // Clean stale WAL/SHM sidecars if present
        try? fm.removeItem(atPath: paths.databaseURL.path + "-wal")
        try? fm.removeItem(atPath: paths.databaseURL.path + "-shm")

        try fm.copyItem(at: tmpRestore, to: paths.databaseURL)
    }

    /// One-click new-device restore: downloads manifest, latest DB snapshot, and all Markdown notes/assets
    /// immediately while marking large PDFs/ebooks as on-demand cloud placeholders.
    public func restoreToNewDevice(progress: (@Sendable (Double, String) -> Void)? = nil) async throws -> RestoreSummary {
        try paths.ensureDirectoriesExist()
        progress?(0.1, "拉取云端清单…")
        guard let remoteManifest = try await transport.downloadManifest() else {
            throw FoliaError.syncFailed("云端未找到 manifest.json 备份。")
        }

        progress?(0.25, "拉取最新数据库快照…")
        let snapshots = try await listSnapshots()
        guard let latestSnapshot = snapshots.first else {
            throw FoliaError.syncFailed("云端未找到可恢复的数据库快照。")
        }

        try await rollbackDatabase(to: latestSnapshot)

        // Open restored DB to mark cloud-only docs
        let restoredRepo = try await FoliaRepository(databaseURL: paths.databaseURL)
        defer { Task { await restoredRepo.close() } }

        progress?(0.5, "优先恢复全部 Markdown 笔记与图片资源…")
        var eagerCount = 0
        for (_, entry) in remoteManifest.entries {
            let isEager = entry.relativePath.hasPrefix("Notes/")
                || entry.relativePath.hasPrefix("assets/")
                || entry.relativePath.lowercased().hasSuffix(".md")
            if isEager {
                let target = paths.resolveRelativePath(entry.relativePath)
                try await transport.downloadFile(remoteFileID: entry.remoteFileID, relativePath: entry.relativePath, to: target)
                eagerCount += 1
            }
        }

        progress?(0.85, "标记大型 PDF 与电子书为按需下载…")
        let allDocs = try await restoredRepo.fetchAllDocuments()
        var cloudOnlyCount = 0
        for doc in allDocs {
            let localURL = paths.resolveRelativePath(doc.fileRelPath)
            let existsLocally = FileManager.default.fileExists(atPath: localURL.path)
            try await restoredRepo.markCloudOnly(documentID: doc.id, isCloudOnly: !existsLocally)
            if !existsLocally { cloudOnlyCount += 1 }
        }

        try ManifestManager.save(remoteManifest, to: paths.manifestURL)
        progress?(1.0, "新设备恢复完成")
        return RestoreSummary(
            restoredDatabaseSnapshot: latestSnapshot.name,
            eagerlyDownloadedNotes: eagerCount,
            cloudPlaceholderDocuments: cloudOnlyCount
        )
    }

    /// Downloads a cloud-only PDF/ebook on-demand when the user double-clicks it.
    public func downloadOnDemand(document: Document) async throws -> URL {
        let localURL = paths.resolveRelativePath(document.fileRelPath)
        let manifest = ManifestManager.load(from: paths.manifestURL)
        let remoteID = manifest?.entries[document.fileRelPath]?.remoteFileID

        try await transport.downloadFile(remoteFileID: remoteID, relativePath: document.fileRelPath, to: localURL)

        let downloadedHash = try FileHasher.sha256(of: localURL)
        if !document.sha256.isEmpty && downloadedHash != document.sha256 {
            try? FileManager.default.removeItem(at: localURL)
            throw FoliaError.syncFailed("按需下载文件哈希校验失败：\(document.title)")
        }

        try await repository.markCloudOnly(documentID: document.id, isCloudOnly: false)
        return localURL
    }
}
