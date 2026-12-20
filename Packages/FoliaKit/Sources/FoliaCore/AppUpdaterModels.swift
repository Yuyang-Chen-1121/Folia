import Foundation

/// Parsed metadata for a GitHub Release of Folia.
public struct AppReleaseInfo: Equatable, Sendable {
    public let tagName: String
    public let version: String
    public let title: String
    public let notes: String
    public let htmlURL: URL
    public let downloadURL: URL
    public let downloadAssetName: String
    public let downloadSizeBytes: Int64
    public let checksumsURL: URL?
    public let publishedAt: String?

    public init(
        tagName: String,
        version: String,
        title: String,
        notes: String,
        htmlURL: URL,
        downloadURL: URL,
        downloadAssetName: String,
        downloadSizeBytes: Int64,
        checksumsURL: URL? = nil,
        publishedAt: String? = nil
    ) {
        self.tagName = tagName
        self.version = version
        self.title = title
        self.notes = notes
        self.htmlURL = htmlURL
        self.downloadURL = downloadURL
        self.downloadAssetName = downloadAssetName
        self.downloadSizeBytes = downloadSizeBytes
        self.checksumsURL = checksumsURL
        self.publishedAt = publishedAt
    }
}

/// Semantic version comparison for GitHub release tags (`v1.0.1` > `1.0.0`, `1.10.0` > `1.2.0`).
public enum ReleaseVersionComparator {
    public static func normalize(_ raw: String) -> String {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasPrefix("v") || trimmed.hasPrefix("V") {
            trimmed.removeFirst()
        }
        return trimmed
    }

    public static func isNewer(_ remoteRaw: String, than currentRaw: String) -> Bool {
        let remote = splitVersion(normalize(remoteRaw))
        let current = splitVersion(normalize(currentRaw))
        guard !remote.numbers.isEmpty, !current.numbers.isEmpty else {
            return false
        }

        let maxCount = max(remote.numbers.count, current.numbers.count)
        for i in 0..<maxCount {
            let r = i < remote.numbers.count ? remote.numbers[i] : 0
            let c = i < current.numbers.count ? current.numbers[i] : 0
            if r != c {
                return r > c
            }
        }

        // Same numeric core: stable release is newer than a prerelease (e.g. 1.0.1 > 1.0.1-beta.1)
        if remote.prerelease == nil && current.prerelease != nil {
            return true
        }
        if let rp = remote.prerelease, let cp = current.prerelease {
            return rp.localizedStandardCompare(cp) == .orderedDescending
        }
        return false
    }

    private static func splitVersion(_ normalized: String) -> (numbers: [Int], prerelease: String?) {
        let withoutBuild = normalized.split(separator: "+", maxSplits: 1).first.map(String.init) ?? normalized
        let parts = withoutBuild.split(separator: "-", maxSplits: 1)
        let core = String(parts[0])
        let prerelease = parts.count > 1 ? String(parts[1]) : nil
        let nums = core.split(separator: ".").compactMap { Int($0) }
        return (nums, prerelease)
    }
}

/// Parses GitHub `/releases/latest` JSON payload into an `AppReleaseInfo`.
public enum GitHubReleaseParser {
    private struct Payload: Decodable {
        struct Asset: Decodable {
            let name: String
            let size: Int64
            let browser_download_url: String
        }
        let tag_name: String
        let name: String?
        let body: String?
        let html_url: String
        let published_at: String?
        let draft: Bool?
        let prerelease: Bool?
        let assets: [Asset]
    }

    public static func parse(data: Data) throws -> AppReleaseInfo? {
        let payload = try JSONDecoder().decode(Payload.self, from: data)
        if payload.draft == true || payload.prerelease == true {
            return nil
        }

        // Prefer Universal ZIP (extracts cleanly via ditto without mounting a Finder DMG volume),
        // then any macOS ZIP, then Universal DMG, then any DMG.
        let bestAsset = payload.assets.first(where: {
            let low = $0.name.lowercased()
            return low.hasSuffix(".zip") && (low.contains("universal") || low.contains("macos"))
        }) ?? payload.assets.first(where: {
            $0.name.lowercased().hasSuffix(".zip")
        }) ?? payload.assets.first(where: {
            let low = $0.name.lowercased()
            return low.hasSuffix(".dmg") && (low.contains("universal") || low.contains("macos"))
        }) ?? payload.assets.first(where: {
            $0.name.lowercased().hasSuffix(".dmg")
        })

        guard let asset = bestAsset,
              let downloadURL = URL(string: asset.browser_download_url),
              let htmlURL = URL(string: payload.html_url)
        else {
            return nil
        }

        let checksumsURL = payload.assets.first(where: {
            let low = $0.name.lowercased()
            return low == "sha256sums.txt" || low.contains("sha256")
        }).flatMap { URL(string: $0.browser_download_url) }

        let normalizedVersion = ReleaseVersionComparator.normalize(payload.tag_name)
        let title = (payload.name?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
            ?? "Folia \(payload.tag_name)"

        return AppReleaseInfo(
            tagName: payload.tag_name,
            version: normalizedVersion,
            title: title,
            notes: payload.body ?? "",
            htmlURL: htmlURL,
            downloadURL: downloadURL,
            downloadAssetName: asset.name,
            downloadSizeBytes: asset.size,
            checksumsURL: checksumsURL,
            publishedAt: payload.published_at
        )
    }
}

/// Parses `shasum -a 256` output (`<64-hex>  <filename>`) to verify downloaded release assets.
public enum SHA256SumsParser {
    public static func expectedDigest(for filename: String, in content: String) -> String? {
        for rawLine in content.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }
            let parts = line.split(maxSplits: 1, whereSeparator: \.isWhitespace)
            guard parts.count == 2 else { continue }
            let digest = String(parts[0]).lowercased()
            var candidate = String(parts[1]).trimmingCharacters(in: .whitespaces)
            if candidate.hasPrefix("*") {
                candidate.removeFirst()
            }
            let baseName = (candidate as NSString).lastPathComponent
            if candidate == filename || baseName == filename, digest.count == 64 {
                return digest
            }
        }
        return nil
    }
}
