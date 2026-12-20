import FoliaCore
import Foundation

public enum DetectedTextEncoding: String, CaseIterable, Identifiable, Sendable {
    case utf8 = "UTF-8"
    case utf16 = "UTF-16"
    case gb18030 = "GBK / GB18030"
    case isoLatin1 = "ISO-8859-1"

    public var id: String { rawValue }

    public var stringEncoding: String.Encoding {
        switch self {
        case .utf8:
            return .utf8
        case .utf16:
            return .utf16
        case .gb18030:
            let cfEnc = CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
            return String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cfEnc))
        case .isoLatin1:
            return .isoLatin1
        }
    }
}

public enum PlainTextEngine {
    public static func read(url: URL) throws -> (text: String, encoding: DetectedTextEncoding) {
        let data = try Data(contentsOf: url)
        return decode(data: data)
    }

    public static func decode(data: Data) -> (text: String, encoding: DetectedTextEncoding) {
        if data.isEmpty {
            return ("", .utf8)
        }

        // Check UTF-8 BOM
        if data.starts(with: [0xEF, 0xBB, 0xBF]),
           let str = String(data: data.dropFirst(3), encoding: .utf8) {
            return (str, .utf8)
        }

        // Check UTF-16 BOM
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]),
           let str = String(data: data, encoding: .utf16) {
            return (str, .utf16)
        }

        // Strict UTF-8 check
        if let str = String(data: data, encoding: .utf8) {
            return (str, .utf8)
        }

        // GB18030 / GBK check (very common for Chinese .txt files)
        if let str = String(data: data, encoding: DetectedTextEncoding.gb18030.stringEncoding) {
            return (str, .gb18030)
        }

        // Fallback ISO-8859-1
        let fallback = String(data: data, encoding: .isoLatin1) ?? ""
        return (fallback, .isoLatin1)
    }

    public static func write(_ text: String, to url: URL, encoding: DetectedTextEncoding = .utf8) throws {
        guard let data = text.data(using: encoding.stringEncoding) ?? text.data(using: .utf8) else {
            throw FoliaError.invalidInput("Unable to encode text with \(encoding.rawValue)")
        }
        try data.write(to: url, options: .atomic)
    }

    /// Splits text into line-anchored chunks (1-based starting line number) for FTS5 search jump-to-line.
    public static func extractLineChunks(from text: String, linesPerChunk: Int = 20) -> [(location: Int, text: String)] {
        let lines = text.components(separatedBy: .newlines)
        var chunks: [(Int, String)] = []
        var idx = 0
        while idx < lines.count {
            let end = min(idx + linesPerChunk, lines.count)
            let chunkText = lines[idx..<end].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !chunkText.isEmpty {
                chunks.append((idx + 1, chunkText))
            }
            idx = end
        }
        return chunks
    }
}
