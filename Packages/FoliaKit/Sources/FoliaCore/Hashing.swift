import CryptoKit
import Foundation

public enum FileHasher {
    private static let chunkSize = 1_048_576 // 1 MB streaming buffer

    public static func sha256(of url: URL) throws -> String {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw FoliaError.fileNotFound(url.path)
        }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }

        var hasher = SHA256()
        while autoreleasepool(invoking: {
            guard let chunk = try? handle.read(upToCount: chunkSize), !chunk.isEmpty else {
                return false
            }
            hasher.update(data: chunk)
            return true
        }) {}

        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    public static func sha256(of data: Data) -> String {
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    public static func sha256(of string: String) -> String {
        sha256(of: Data(string.utf8))
    }
}
