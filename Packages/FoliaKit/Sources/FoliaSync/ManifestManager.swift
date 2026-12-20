import FoliaCore
import Foundation

public struct ManifestEntry: Codable, Hashable, Sendable {
    public var relativePath: String
    public var sha256: String
    public var fileSize: Int64
    public var modifiedAt: TimeInterval
    public var remoteFileID: String?

    public init(
        relativePath: String,
        sha256: String,
        fileSize: Int64,
        modifiedAt: TimeInterval,
        remoteFileID: String? = nil
    ) {
        self.relativePath = relativePath
        self.sha256 = sha256
        self.fileSize = fileSize
        self.modifiedAt = modifiedAt
        self.remoteFileID = remoteFileID
    }
}

public struct SyncManifest: Codable, Hashable, Sendable {
    public var version: Int
    public var updatedAt: Date
    public var deviceName: String
    public var entries: [String: ManifestEntry]

    public init(
        version: Int = 1,
        updatedAt: Date = Date(),
        deviceName: String = Host.current().localizedName ?? "Mac",
        entries: [String: ManifestEntry] = [:]
    ) {
        self.version = version
        self.updatedAt = updatedAt
        self.deviceName = deviceName
        self.entries = entries
    }
}

public struct ManifestDiff: Hashable, Sendable {
    public let filesToUpload: [ManifestEntry]
    public let filesToDownload: [ManifestEntry]
    public let unchangedCount: Int

    public init(filesToUpload: [ManifestEntry], filesToDownload: [ManifestEntry], unchangedCount: Int) {
        self.filesToUpload = filesToUpload
        self.filesToDownload = filesToDownload
        self.unchangedCount = unchangedCount
    }
}

public enum ManifestManager {
    public static func scanLibrary(paths: LibraryPaths, existingManifest: SyncManifest? = nil) throws -> SyncManifest {
        let fm = FileManager.default
        var entries: [String: ManifestEntry] = [:]

        let syncableDirs = [
            paths.papersURL,
            paths.booksURL,
            paths.documentsURL,
            paths.notesURL,
            paths.assetsURL,
        ]

        for dir in syncableDirs where fm.fileExists(atPath: dir.path) {
            guard let enumerator = fm.enumerator(
                at: dir,
                includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey],
                options: [.skipsHiddenFiles]
            ) else { continue }

            while let fileURL = enumerator.nextObject() as? URL {
                let name = fileURL.lastPathComponent
                if name.hasPrefix("._") || name == ".DS_Store" { continue }
                let resource = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey])
                guard resource?.isRegularFile == true else { continue }

                let relPath = paths.relativePath(for: fileURL)
                let size = Int64(resource?.fileSize ?? 0)
                let mtime = resource?.contentModificationDate?.timeIntervalSince1970 ?? 0

                // Reuse cached hash if size and mtime match for instant incremental scanning
                let sha256: String
                let existingRemoteID: String?
                if let cached = existingManifest?.entries[relPath],
                   cached.fileSize == size,
                   abs(cached.modifiedAt - mtime) < 1.0 {
                    sha256 = cached.sha256
                    existingRemoteID = cached.remoteFileID
                } else {
                    sha256 = try FileHasher.sha256(of: fileURL)
                    existingRemoteID = existingManifest?.entries[relPath]?.remoteFileID
                }

                entries[relPath] = ManifestEntry(
                    relativePath: relPath,
                    sha256: sha256,
                    fileSize: size,
                    modifiedAt: mtime,
                    remoteFileID: existingRemoteID
                )
            }
        }

        return SyncManifest(entries: entries)
    }

    public static func diff(local: SyncManifest, remote: SyncManifest?) -> ManifestDiff {
        let remoteEntries = remote?.entries ?? [:]
        var toUpload: [ManifestEntry] = []
        var toDownload: [ManifestEntry] = []
        var unchanged = 0

        for (path, localEntry) in local.entries {
            if let remoteEntry = remoteEntries[path] {
                if localEntry.sha256 == remoteEntry.sha256 {
                    unchanged += 1
                } else {
                    var updated = localEntry
                    updated.remoteFileID = remoteEntry.remoteFileID ?? localEntry.remoteFileID
                    toUpload.append(updated)
                }
            } else {
                toUpload.append(localEntry)
            }
        }

        for (path, remoteEntry) in remoteEntries where local.entries[path] == nil {
            toDownload.append(remoteEntry)
        }

        return ManifestDiff(
            filesToUpload: toUpload.sorted { $0.relativePath < $1.relativePath },
            filesToDownload: toDownload.sorted { $0.relativePath < $1.relativePath },
            unchangedCount: unchanged
        )
    }

    public static func load(from url: URL) -> SyncManifest? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(SyncManifest.self, from: data)
    }

    public static func save(_ manifest: SyncManifest, to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(manifest)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }
}
