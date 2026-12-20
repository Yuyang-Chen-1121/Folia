import AppKit
import FoliaCore
import Foundation

public enum AppUpdateState: Equatable, Sendable {
    case idle
    case checking
    case upToDate
    case updateAvailable(AppReleaseInfo)
    case downloading(progress: Double, release: AppReleaseInfo)
    case installing(AppReleaseInfo)

    public var isBusy: Bool {
        switch self {
        case .checking, .downloading, .installing:
            return true
        default:
            return false
        }
    }

    public var availableRelease: AppReleaseInfo? {
        switch self {
        case let .updateAvailable(r), let .downloading(_, r), let .installing(r):
            return r
        default:
            return nil
        }
    }
}

public enum FoliaUpdateError: LocalizedError, Sendable {
    case invalidEndpoint
    case httpStatus(Int)
    case noInstallableAsset
    case readOnlyInstallLocation(String)
    case checksumMismatch
    case invalidAppBundle
    case extractionFailed(String)
    case codeSignatureInvalid

    public var errorDescription: String? {
        switch self {
        case .invalidEndpoint:
            return "Invalid release endpoint."
        case let .httpStatus(code):
            return "GitHub API returned HTTP \(code)."
        case .noInstallableAsset:
            return "No macOS release archive found."
        case let .readOnlyInstallLocation(path):
            return "Cannot update in read-only location: \(path)"
        case .checksumMismatch:
            return "SHA-256 verification failed."
        case .invalidAppBundle:
            return "Downloaded archive does not contain a valid Folia.app bundle."
        case let .extractionFailed(msg):
            return msg
        case .codeSignatureInvalid:
            return "Downloaded Folia.app failed code signature verification."
        }
    }
}

/// Zero-dependency native macOS in-place updater backed by GitHub Releases.
public enum FoliaUpdateService {
    public static let repoSlug = "Yuyang-Chen-1121/Folia"
    public static let latestReleaseAPI = URL(string: "https://api.github.com/repos/\(repoSlug)/releases/latest")!

    public static var currentAppVersion: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? "1.0.0"
    }

    public static func fetchLatestRelease() async throws -> AppReleaseInfo? {
        var req = URLRequest(url: latestReleaseAPI, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("Folia/\(currentAppVersion)", forHTTPHeaderField: "User-Agent")

        let (data, response) = try await URLSession.shared.data(for: req)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw FoliaUpdateError.httpStatus(http.statusCode)
        }
        return try GitHubReleaseParser.parse(data: data)
    }

    /// Downloads, verifies (SHA-256 + bundle ID + codesign), extracts, and prepares an atomic swap script.
    /// Returns the path of the ready-to-launch swap shell script (caller closes library & terminates cleanly).
    public static func prepareInPlaceUpdate(
        _ release: AppReleaseInfo,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws -> (scriptURL: URL, targetAppURL: URL) {
        let targetAppURL = Bundle.main.bundleURL.standardizedFileURL
        let parentDir = targetAppURL.deletingLastPathComponent()

        // Guard against running directly from a read-only mounted DMG volume
        if targetAppURL.path.hasPrefix("/Volumes/Folia")
            || !FileManager.default.isWritableFile(atPath: parentDir.path) {
            throw FoliaUpdateError.readOnlyInstallLocation(parentDir.path)
        }

        let stagingDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("folia-update-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: stagingDir, withIntermediateDirectories: true)

        let archiveURL = stagingDir.appendingPathComponent(release.downloadAssetName)

        do {
            // 1. Streaming download with real progress
            try await downloadFile(from: release.downloadURL, to: archiveURL, expectedBytes: release.downloadSizeBytes, onProgress: onProgress)

            // 2. Verify SHA-256 against SHA256SUMS.txt if published alongside the release
            if let checksumsURL = release.checksumsURL {
                var sumReq = URLRequest(url: checksumsURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
                sumReq.setValue("Folia/\(currentAppVersion)", forHTTPHeaderField: "User-Agent")
                let (sumData, sumResp) = try await URLSession.shared.data(for: sumReq)
                if let http = sumResp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                   let sumText = String(data: sumData, encoding: .utf8),
                   let expected = SHA256SumsParser.expectedDigest(for: release.downloadAssetName, in: sumText) {
                    let actual = try FileHasher.sha256(of: archiveURL)
                    guard actual.caseInsensitiveCompare(expected) == .orderedSame else {
                        throw FoliaUpdateError.checksumMismatch
                    }
                }
            }

            // 3. Extract archive cleanly using native macOS ditto / hdiutil
            let extractDir = stagingDir.appendingPathComponent("extracted", isDirectory: true)
            try FileManager.default.createDirectory(at: extractDir, withIntermediateDirectories: true)
            let extractedAppURL: URL

            if release.downloadAssetName.lowercased().hasSuffix(".zip") {
                try await runProcess("/usr/bin/ditto", arguments: ["-x", "-k", archiveURL.path, extractDir.path])
                extractedAppURL = try locateAppBundle(in: extractDir)
            } else if release.downloadAssetName.lowercased().hasSuffix(".dmg") {
                let mountDir = stagingDir.appendingPathComponent("mount", isDirectory: true)
                try FileManager.default.createDirectory(at: mountDir, withIntermediateDirectories: true)
                try await runProcess(
                    "/usr/bin/hdiutil",
                    arguments: ["attach", archiveURL.path, "-nobrowse", "-readonly", "-mountpoint", mountDir.path]
                )
                defer {
                    let detach = Process()
                    detach.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
                    detach.arguments = ["detach", mountDir.path, "-force"]
                    try? detach.run()
                    detach.waitUntilExit()
                }
                let mountedApp = try locateAppBundle(in: mountDir)
                let copiedApp = extractDir.appendingPathComponent("Folia.app", isDirectory: true)
                try await runProcess("/usr/bin/ditto", arguments: [mountedApp.path, copiedApp.path])
                extractedAppURL = copiedApp
            } else {
                throw FoliaUpdateError.noInstallableAsset
            }

            // 4. Validate extracted bundle identity & strict signature integrity
            let extractedBundle = Bundle(url: extractedAppURL)
            let expectedID = Bundle.main.bundleIdentifier ?? "com.folia.app"
            let executableURL = extractedAppURL.appendingPathComponent("Contents/MacOS/Folia")
            guard extractedBundle?.bundleIdentifier == expectedID,
                  FileManager.default.isExecutableFile(atPath: executableURL.path) else {
                throw FoliaUpdateError.invalidAppBundle
            }
            do {
                try await runProcess("/usr/bin/codesign", arguments: ["--verify", "--deep", "--strict", extractedAppURL.path])
            } catch {
                throw FoliaUpdateError.codeSignatureInvalid
            }

            // 5. Write atomic swap-and-relaunch shell script
            let scriptURL = stagingDir.appendingPathComponent("apply_update.sh")
            let pid = ProcessInfo.processInfo.processIdentifier
            let script = """
            #!/bin/sh
            set -e
            PID="\(pid)"
            NEW_APP=\(shellQuote(extractedAppURL.path))
            TARGET_APP=\(shellQuote(targetAppURL.path))
            BACKUP_APP="${TARGET_APP}.folia-backup"
            STAGING=\(shellQuote(stagingDir.path))

            # Wait up to 15s for the current Folia process to terminate cleanly
            TRIES=0
            while kill -0 "$PID" 2>/dev/null && [ "$TRIES" -lt 75 ]; do
                sleep 0.2
                TRIES=$((TRIES + 1))
            done

            rm -rf "$BACKUP_APP"
            if [ -e "$TARGET_APP" ]; then
                mv "$TARGET_APP" "$BACKUP_APP"
            fi

            if mv "$NEW_APP" "$TARGET_APP"; then
                rm -rf "$BACKUP_APP"
            else
                if [ -e "$BACKUP_APP" ]; then
                    mv "$BACKUP_APP" "$TARGET_APP"
                fi
                rm -rf "$STAGING"
                exit 1
            fi

            touch "$TARGET_APP"
            /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$TARGET_APP" >/dev/null 2>&1 || true
            /usr/bin/open -n "$TARGET_APP"
            rm -rf "$STAGING"
            """
            try script.write(to: scriptURL, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)
            return (scriptURL, targetAppURL)
        } catch {
            try? FileManager.default.removeItem(at: stagingDir)
            throw error
        }
    }

    public static func launchSwapScript(_ scriptURL: URL) throws {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/sh")
        proc.arguments = [scriptURL.path]
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        try proc.run()
    }

    // MARK: - Helpers

    private static func downloadFile(
        from url: URL,
        to destination: URL,
        expectedBytes: Int64,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws {
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 120)
        req.setValue("Folia/\(currentAppVersion)", forHTTPHeaderField: "User-Agent")

        let (asyncBytes, response) = try await URLSession.shared.bytes(for: req)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw FoliaUpdateError.httpStatus(http.statusCode)
        }

        let totalBytes = max(response.expectedContentLength, expectedBytes)
        FileManager.default.createFile(atPath: destination.path, contents: nil)
        let handle = try FileHandle(forWritingTo: destination)
        defer { try? handle.close() }

        var buffer = Data()
        buffer.reserveCapacity(65_536)
        var downloaded: Int64 = 0
        var lastReported: Double = -1

        for try await byte in asyncBytes {
            buffer.append(byte)
            if buffer.count >= 65_536 {
                try handle.write(contentsOf: buffer)
                downloaded += Int64(buffer.count)
                buffer.removeAll(keepingCapacity: true)
                if totalBytes > 0 {
                    let ratio = min(max(Double(downloaded) / Double(totalBytes), 0), 0.99)
                    if ratio - lastReported >= 0.02 {
                        lastReported = ratio
                        onProgress(ratio)
                    }
                }
            }
        }
        if !buffer.isEmpty {
            try handle.write(contentsOf: buffer)
        }
        onProgress(1.0)
    }

    private static func locateAppBundle(in root: URL) throws -> URL {
        let fm = FileManager.default
        let direct = root.appendingPathComponent("Folia.app", isDirectory: true)
        if fm.fileExists(atPath: direct.path) {
            return direct
        }
        if let enumerator = fm.enumerator(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) {
            while let item = enumerator.nextObject() as? URL {
                if item.pathExtension.lowercased() == "app" {
                    return item
                }
            }
        }
        throw FoliaUpdateError.invalidAppBundle
    }

    private static func runProcess(_ executable: String, arguments: [String]) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let proc = Process()
            let errPipe = Pipe()
            proc.executableURL = URL(fileURLWithPath: executable)
            proc.arguments = arguments
            proc.standardOutput = FileHandle.nullDevice
            proc.standardError = errPipe
            proc.terminationHandler = { finished in
                if finished.terminationStatus == 0 {
                    continuation.resume(returning: ())
                } else {
                    let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                    let msg = String(data: errData, encoding: .utf8)?
                        .trimmingCharacters(in: .whitespacesAndNewlines) ?? "Process failed (\(finished.terminationStatus))"
                    continuation.resume(throwing: FoliaUpdateError.extractionFailed(msg))
                }
            }
            do {
                try proc.run()
            } catch {
                continuation.resume(throwing: error)
            }
        }
    }

    private static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
