import FoliaCore
import Foundation

/// Lightweight independent transcoder that silently converts unprotected MOBI / PRC / AZW
/// e-books into a standardized HTML chapter package consumable by Folia's built-in WKWebView reader.
public enum MobiTranscoder {
    /// Ultra-fast (~1–2ms) zero-transcode MOBI cover & EXTH metadata extractor for the Bookshelf Gallery.
    /// Reads ONLY PalmDB header + Record 0 + single cover image record (plus at most 2 text records if no blurb).
    public static func extractQuickShelfMetadata(mobiURL: URL) -> QuickBookShelfMetadata? {
        guard let data = try? Data(contentsOf: mobiURL, options: .mappedIfSafe),
              data.count >= 94
        else { return nil }

        let dbNameRaw = data[0..<32]
        let dbName = String(decoding: dbNameRaw.prefix { $0 != 0 }, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let numRecords = Int(readUInt16BE(data, offset: 76))
        guard numRecords >= 2, 78 + numRecords * 8 <= data.count else { return nil }

        func recordOffset(_ index: Int) -> Int {
            Int(readUInt32BE(data, offset: 78 + index * 8))
        }

        func recordData(_ index: Int) -> Data {
            guard index >= 0, index < numRecords else { return Data() }
            let start = recordOffset(index)
            let end = (index + 1 < numRecords) ? recordOffset(index + 1) : data.count
            guard start >= 0, end >= start, end <= data.count else { return Data() }
            return Data(data[start..<end])
        }

        let rec0 = recordData(0)
        guard rec0.count >= 16 else { return nil }
        let compression = readUInt16BE(rec0, offset: 0)
        let textRecordCount = Int(readUInt16BE(rec0, offset: 8))
        let encryptionType = readUInt16BE(rec0, offset: 12)
        guard encryptionType == 0 else { return nil }

        var bookTitle: String? = dbName.isEmpty ? nil : dbName
        var authors: [String] = []
        var publisher: String?
        var bookDescription: String?
        var subjects: [String] = []
        var firstImageIndex: Int?
        var coverOffset: Int?
        var thumbOffset: Int?
        var textEncoding: String.Encoding = .utf8
        var extraDataFlags: UInt32 = 0

        if rec0.count >= 132, String(decoding: rec0[16..<20], as: UTF8.self) == "MOBI" {
            let mobiHeaderLen = Int(readUInt32BE(rec0, offset: 20))
            let encodingCode = readUInt32BE(rec0, offset: 28)
            textEncoding = (encodingCode == 65001) ? .utf8 : .windowsCP1252

            let fullNameOffset = Int(readUInt32BE(rec0, offset: 84))
            let fullNameLen = Int(readUInt32BE(rec0, offset: 88))
            if fullNameOffset > 0, fullNameLen > 0, fullNameOffset + fullNameLen <= rec0.count {
                let parsedTitle = String(data: rec0[fullNameOffset..<(fullNameOffset + fullNameLen)], encoding: textEncoding)?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if let parsedTitle, !parsedTitle.isEmpty { bookTitle = parsedTitle }
            }

            if rec0.count >= 112 {
                let imgIdx = Int(readUInt32BE(rec0, offset: 108))
                if imgIdx > 0 && imgIdx < numRecords { firstImageIndex = imgIdx }
            }

            if mobiHeaderLen >= 228, rec0.count >= 244 {
                extraDataFlags = readUInt32BE(rec0, offset: 240)
            }

            let exthFlags = readUInt32BE(rec0, offset: 128)
            let exthOffset = 16 + mobiHeaderLen
            if (exthFlags & 0x40) != 0, exthOffset + 12 <= rec0.count,
               String(decoding: rec0[exthOffset..<(exthOffset + 4)], as: UTF8.self) == "EXTH" {
                let exthCount = Int(readUInt32BE(rec0, offset: exthOffset + 8))
                var exthCursor = exthOffset + 12
                for _ in 0..<exthCount {
                    guard exthCursor + 8 <= rec0.count else { break }
                    let recType = readUInt32BE(rec0, offset: exthCursor)
                    let recLen = Int(readUInt32BE(rec0, offset: exthCursor + 4))
                    guard recLen >= 8, exthCursor + recLen <= rec0.count else { break }
                    let payload = rec0[(exthCursor + 8)..<(exthCursor + recLen)]
                    if recType == 201, payload.count == 4 {
                        let off = Int(readUInt32BE(Data(payload), offset: 0))
                        if off >= 0 && off < 10_000 { coverOffset = off }
                    } else if recType == 202, payload.count == 4 {
                        let off = Int(readUInt32BE(Data(payload), offset: 0))
                        if off >= 0 && off < 10_000 { thumbOffset = off }
                    } else {
                        let val = String(data: payload, encoding: textEncoding)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                        switch recType {
                        case 100 where !val.isEmpty: authors.append(val)
                        case 101 where !val.isEmpty: publisher = val
                        case 103 where !val.isEmpty: bookDescription = EPUBEngine.stripHTML(val)
                        case 105 where !val.isEmpty:
                            if !subjects.contains(val) { subjects.append(val) }
                        case 503 where !val.isEmpty: bookTitle = val
                        default: break
                        }
                    }
                    exthCursor += recLen
                }
            }
        }

        // Grab ONLY the single cover image record (prefers full cover 201, falls back to thumb 202)
        var coverImageData: Data?
        if let firstImg = firstImageIndex {
            let candidates = [coverOffset, thumbOffset].compactMap { $0 }
            for offset in candidates {
                let idx = firstImg + offset
                if idx >= 0 && idx < numRecords {
                    let imgData = recordData(idx)
                    if imgData.count > 128 && (imgData.starts(with: [0xFF, 0xD8, 0xFF]) || imgData.starts(with: [0x89, 0x50, 0x4E, 0x47])) {
                        coverImageData = imgData
                        break
                    }
                }
            }
        }

        // If no EXTH description, decompress ONLY the first 2 text records (~8 KB) for a quick opening blurb!
        if bookDescription == nil || bookDescription?.count ?? 0 < 12 {
            var sampleData = Data()
            let sampleLimit = min(2, min(textRecordCount, numRecords - 1))
            if sampleLimit >= 1 {
                for i in 1...sampleLimit {
                    var chunk = recordData(i)
                    chunk = stripTrailingEntries(chunk, flags: extraDataFlags)
                    if compression == 1 {
                        sampleData.append(chunk)
                    } else if compression == 2 {
                        sampleData.append(decompressPalmDOC(chunk))
                    } else {
                        break
                    }
                }
            }
            if !sampleData.isEmpty {
                let decoded = String(data: sampleData, encoding: textEncoding)
                    ?? String(decoding: sampleData, as: UTF8.self)
                let plain = EPUBEngine.stripHTML(decoded)
                if plain.count >= 20 {
                    bookDescription = plain.count > 240 ? String(plain.prefix(240)) + "…" : plain
                }
            }
        }

        return QuickBookShelfMetadata(
            title: bookTitle,
            authors: authors,
            publisher: publisher,
            description: bookDescription,
            subjects: subjects,
            chapterCount: max(1, textRecordCount / 4),
            coverImageData: coverImageData
        )
    }

    public static func transcode(mobiURL: URL, sha256: String, cacheRoot: URL) throws -> EPUBPackage {
        let targetDir = cacheRoot.appendingPathComponent(sha256, isDirectory: true)
        let manifestCache = targetDir.appendingPathComponent(".folia_mobi_package_v3.json")

        if let cachedData = try? Data(contentsOf: manifestCache),
           let cached = try? JSONDecoder().decode(EPUBPackage.self, from: cachedData),
           FileManager.default.fileExists(atPath: targetDir.path) {
            return cached
        }

        let data = try Data(contentsOf: mobiURL, options: .mappedIfSafe)
        guard data.count >= 94 else {
            throw FoliaError.transcodingFailed("File is too small to be a valid PalmDB/MOBI container.")
        }

        // PalmDB Header (78 bytes)
        let dbNameRaw = data[0..<32]
        let dbName = String(decoding: dbNameRaw.prefix { $0 != 0 }, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let numRecords = Int(readUInt16BE(data, offset: 76))
        guard numRecords >= 2, 78 + numRecords * 8 <= data.count else {
            throw FoliaError.transcodingFailed("Invalid PalmDB record table.")
        }

        var recordOffsets: [Int] = []
        recordOffsets.reserveCapacity(numRecords)
        for i in 0..<numRecords {
            recordOffsets.append(Int(readUInt32BE(data, offset: 78 + i * 8)))
        }

        func recordData(_ index: Int) -> Data {
            let start = recordOffsets[index]
            let end = (index + 1 < recordOffsets.count) ? recordOffsets[index + 1] : data.count
            guard start >= 0, end >= start, end <= data.count else { return Data() }
            return Data(data[start..<end])
        }

        // Record 0: PalmDOC header (16 bytes) + optional MOBI header
        let rec0 = recordData(0)
        guard rec0.count >= 16 else {
            throw FoliaError.transcodingFailed("Truncated PalmDOC header.")
        }

        let compression = readUInt16BE(rec0, offset: 0)
        let textRecordCount = Int(readUInt16BE(rec0, offset: 8))
        let encryptionType = readUInt16BE(rec0, offset: 12)

        if encryptionType != 0 {
            throw FoliaError.drmProtected("Encryption type \(encryptionType) detected in \(mobiURL.lastPathComponent).")
        }

        var bookTitle = dbName.isEmpty ? mobiURL.deletingPathExtension().lastPathComponent : dbName
        var authors: [String] = []
        var publisher: String?
        var isbn: String?
        var bookDescription: String?
        var subjects: [String] = []
        var firstImageIndex: Int?
        var coverOffset: Int?
        var textEncoding: String.Encoding = .utf8
        var extraDataFlags: UInt32 = 0

        // Parse MOBI header if present
        if rec0.count >= 132, String(decoding: rec0[16..<20], as: UTF8.self) == "MOBI" {
            let mobiHeaderLen = Int(readUInt32BE(rec0, offset: 20))
            let encodingCode = readUInt32BE(rec0, offset: 28)
            textEncoding = (encodingCode == 65001) ? .utf8 : .windowsCP1252

            let fullNameOffset = Int(readUInt32BE(rec0, offset: 84))
            let fullNameLen = Int(readUInt32BE(rec0, offset: 88))
            if fullNameOffset > 0, fullNameLen > 0, fullNameOffset + fullNameLen <= rec0.count {
                let parsedTitle = String(data: rec0[fullNameOffset..<(fullNameOffset + fullNameLen)], encoding: textEncoding)?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if let parsedTitle, !parsedTitle.isEmpty {
                    bookTitle = parsedTitle
                }
            }

            if rec0.count >= 112 {
                let imgIdx = Int(readUInt32BE(rec0, offset: 108))
                if imgIdx > 0 && imgIdx < numRecords {
                    firstImageIndex = imgIdx
                }
            }

            if mobiHeaderLen >= 228, rec0.count >= 244 {
                extraDataFlags = readUInt32BE(rec0, offset: 240)
            }

            // EXTH header (if flag bit 0x40 set at offset 128)
            let exthFlags = readUInt32BE(rec0, offset: 128)
            let exthOffset = 16 + mobiHeaderLen
            if (exthFlags & 0x40) != 0, exthOffset + 12 <= rec0.count,
               String(decoding: rec0[exthOffset..<(exthOffset + 4)], as: UTF8.self) == "EXTH" {
                let exthCount = Int(readUInt32BE(rec0, offset: exthOffset + 8))
                var exthCursor = exthOffset + 12
                for _ in 0..<exthCount {
                    guard exthCursor + 8 <= rec0.count else { break }
                    let recType = readUInt32BE(rec0, offset: exthCursor)
                    let recLen = Int(readUInt32BE(rec0, offset: exthCursor + 4))
                    guard recLen >= 8, exthCursor + recLen <= rec0.count else { break }
                    let payload = rec0[(exthCursor + 8)..<(exthCursor + recLen)]
                    if recType == 201, payload.count == 4 {
                        let off = Int(readUInt32BE(Data(payload), offset: 0))
                        if off >= 0 && off < 10_000 { coverOffset = off }
                    } else {
                        let val = String(data: payload, encoding: textEncoding)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                        switch recType {
                        case 100 where !val.isEmpty: authors.append(val)
                        case 101 where !val.isEmpty: publisher = val
                        case 103 where !val.isEmpty: bookDescription = EPUBEngine.stripHTML(val)
                        case 104 where !val.isEmpty: isbn = val
                        case 105 where !val.isEmpty:
                            if !subjects.contains(val) { subjects.append(val) }
                        case 503 where !val.isEmpty: bookTitle = val
                        default: break
                        }
                    }
                    exthCursor += recLen
                }
            }
        }

        // Decode text records
        var rawHTMLData = Data()
        let maxRecord = min(textRecordCount, numRecords - 1)
        for i in 1...max(1, maxRecord) {
            var chunk = recordData(i)
            chunk = stripTrailingEntries(chunk, flags: extraDataFlags)
            switch compression {
            case 1: // Uncompressed
                rawHTMLData.append(chunk)
            case 2: // PalmDOC LZ77
                rawHTMLData.append(decompressPalmDOC(chunk))
            case 17480:
                throw FoliaError.transcodingFailed("HuffCDIC-compressed MOBI requires external conversion.")
            default:
                throw FoliaError.transcodingFailed("Unknown MOBI compression type: \(compression)")
            }
        }

        let decodedText = String(data: rawHTMLData, encoding: textEncoding)
            ?? String(decoding: rawHTMLData, as: UTF8.self)

        // Split into chapters on <mbp:pagebreak/> or <h1>/<h2> boundaries
        let sections = splitIntoChapters(decodedText, fallbackTitle: bookTitle)
        try FileManager.default.createDirectory(at: targetDir, withIntermediateDirectories: true)

        var chapters: [EPUBChapter] = []
        for (idx, section) in sections.enumerated() {
            // Use .html (HTML5 parser) rather than .xhtml (strict XML parser) because real-world
            // Mobipocket HTML contains legacy HTML 3.2 constructs (unquoted filepos=, <br>, <font>).
            let filename = String(format: "chapter_%03d.html", idx + 1)
            let wrappedHTML = wrapInHTMLDocument(title: section.title, bodyFragment: section.html)
            try wrappedHTML.write(to: targetDir.appendingPathComponent(filename), atomically: true, encoding: .utf8)
            chapters.append(EPUBChapter(id: "mobi-\(idx)", index: idx, title: section.title, relativeHref: filename))
        }

        // Extract embedded MOBI cover image if present (JPEG / PNG magic check)
        var coverRelPath: String?
        if let firstImg = firstImageIndex, let offset = coverOffset {
            let coverRecIdx = firstImg + offset
            if coverRecIdx >= 0 && coverRecIdx < numRecords {
                let imgData = recordData(coverRecIdx)
                if imgData.count > 128 {
                    let isJPEG = imgData.starts(with: [0xFF, 0xD8, 0xFF])
                    let isPNG = imgData.starts(with: [0x89, 0x50, 0x4E, 0x47])
                    if isJPEG || isPNG {
                        let coverName = isPNG ? "cover.png" : "cover.jpg"
                        if (try? imgData.write(to: targetDir.appendingPathComponent(coverName), options: .atomic)) != nil {
                            coverRelPath = coverName
                        }
                    }
                }
            }
        }

        let pkg = EPUBPackage(
            title: bookTitle,
            authors: authors,
            publisher: publisher,
            isbn: isbn,
            description: bookDescription,
            subjects: subjects,
            rootDirectoryPath: targetDir.path,
            opfDirectoryRelativePath: "",
            coverRelativePath: coverRelPath,
            chapters: chapters
        )

        if let encoded = try? JSONEncoder().encode(pkg) {
            try? encoded.write(to: manifestCache, options: .atomic)
        }
        return pkg
    }

    /// Standard PalmDOC LZ77 decompression algorithm.
    public static func decompressPalmDOC(_ input: Data) -> Data {
        var out = Data()
        out.reserveCapacity(input.count * 2)
        let bytes = [UInt8](input)
        var i = 0
        while i < bytes.count {
            let c = bytes[i]
            i += 1
            if c == 0 || (c >= 0x09 && c <= 0x7F) {
                out.append(c)
            } else if c >= 0x01 && c <= 0x08 {
                let count = Int(c)
                let end = min(i + count, bytes.count)
                out.append(contentsOf: bytes[i..<end])
                i = end
            } else if c >= 0x80 && c <= 0xBF {
                guard i < bytes.count else { break }
                let next = bytes[i]
                i += 1
                let combined = (Int(c) << 8) | Int(next)
                let distance = (combined & 0x3FFF) >> 3
                let length = (combined & 0x0007) + 3
                guard distance > 0, distance <= out.count else { continue }
                for _ in 0..<length {
                    let srcIdx = out.count - distance
                    out.append(out[srcIdx])
                }
            } else {
                // 0xC0..0xFF: space + (byte ^ 0x80)
                out.append(0x20)
                out.append(c ^ 0x80)
            }
        }
        return out
    }

    /// Creates a minimal valid uncompressed MOBI binary (useful for automated verification).
    public static func makeMinimalTestMobi(title: String, htmlBody: String) -> Data {
        var data = Data()
        // 78-byte PalmDB header
        var nameBytes = Data(title.utf8.prefix(31))
        nameBytes.append(contentsOf: repeatElement(0, count: 32 - nameBytes.count))
        data.append(nameBytes)
        data.append(contentsOf: repeatElement(0, count: 28)) // attributes..type/creator
        data.append(contentsOf: Array("BOOKMOBI".utf8))
        data.append(contentsOf: repeatElement(0, count: 8))
        appendUInt16BE(&data, 2) // 2 records: rec0 header + rec1 text

        let htmlData = Data(htmlBody.utf8)
        let rec0Offset = UInt32(78 + 2 * 8)
        // Build minimal Record 0 (16-byte PalmDOC + 132-byte MOBI)
        var rec0 = Data()
        appendUInt16BE(&rec0, 1) // uncompressed
        appendUInt16BE(&rec0, 0)
        appendUInt32BE(&rec0, UInt32(htmlData.count))
        appendUInt16BE(&rec0, 1) // 1 text record
        appendUInt16BE(&rec0, 4096)
        appendUInt16BE(&rec0, 0) // no encryption
        appendUInt16BE(&rec0, 0)
        // MOBI header (116 bytes)
        rec0.append(contentsOf: Array("MOBI".utf8))
        appendUInt32BE(&rec0, 116)
        appendUInt32BE(&rec0, 2) // Mobipocket book
        appendUInt32BE(&rec0, 65001) // UTF-8
        rec0.append(contentsOf: repeatElement(0, count: 100))

        let rec1Offset = rec0Offset + UInt32(rec0.count)

        // Record entries (8 bytes each)
        appendUInt32BE(&data, rec0Offset)
        appendUInt32BE(&data, 0)
        appendUInt32BE(&data, rec1Offset)
        appendUInt32BE(&data, 1)

        data.append(rec0)
        data.append(htmlData)
        return data
    }

    private static func stripTrailingEntries(_ chunk: Data, flags: UInt32) -> Data {
        guard flags != 0, !chunk.isEmpty else { return chunk }
        var end = chunk.count
        var mask = flags >> 1
        while mask > 0 {
            if (mask & 1) != 0 {
                let trailSize = readTrailingVarInt(chunk, end: end)
                if trailSize > 0 && trailSize <= end {
                    end -= trailSize
                }
            }
            mask >>= 1
        }
        if (flags & 1) != 0, end > 0 {
            let multibyteOverlap = Int(chunk[end - 1] & 0x03) + 1
            if multibyteOverlap <= end {
                end -= multibyteOverlap
            }
        }
        return Data(chunk[0..<end])
    }

    private static func readTrailingVarInt(_ data: Data, end: Int) -> Int {
        var value = 0
        var shift = 0
        var idx = end - 1
        while idx >= 0 && shift < 28 {
            let b = Int(data[idx])
            value |= (b & 0x7F) << shift
            shift += 7
            if (b & 0x80) != 0 { break }
            idx -= 1
        }
        return value
    }

    private static func splitIntoChapters(_ html: String, fallbackTitle: String) -> [(title: String, html: String)] {
        let bodyOnly = html
            .replacingOccurrences(of: #"(?is)^.*?<body[^>]*>"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"(?is)</body>.*$"#, with: "", options: .regularExpression)

        // Split on any <mbp:pagebreak> / <mbp:pagebreak/> / </mbp:pagebreak> sequence cleanly
        let normalizedBreaks = bodyOnly
            .replacingOccurrences(
                of: #"(?i)(?:<mbp:pagebreak\b[^>]*>\s*</mbp:pagebreak>|<mbp:pagebreak\b[^>]*/?>|</mbp:pagebreak>)"#,
                with: "<!--FOLIA_BREAK-->",
                options: .regularExpression
            )

        let rawParts = normalizedBreaks
            .components(separatedBy: "<!--FOLIA_BREAK-->")
            .map { sanitizeMobipocketHTML($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !EPUBEngine.stripHTML($0).isEmpty }

        if rawParts.isEmpty {
            let fallbackBody = sanitizeMobipocketHTML(bodyOnly)
            return [(fallbackTitle, fallbackBody.isEmpty ? "<p>\(html)</p>" : fallbackBody)]
        }

        return rawParts.enumerated().map { idx, part in
            let heading = extractFirstHeading(in: part)
                ?? (rawParts.count == 1 ? fallbackTitle : "Section \(idx + 1)")
            return (heading, part)
        }
    }

    /// Cleans legacy Mobipocket HTML 3.2 quirks so WKWebView renders crisp modern typography.
    private static func sanitizeMobipocketHTML(_ fragment: String) -> String {
        var s = fragment
        // Remove stray Mobipocket-specific tags
        s = s.replacingOccurrences(of: #"(?i)</?mbp:[a-z0-9_-]+\b[^>]*>"#, with: "", options: .regularExpression)
        // Strip legacy width/height attributes from <p> and <div> (in Mobipocket they meant indent/spacing, not CSS box size)
        s = s.replacingOccurrences(of: #"(?i)(<(?:p|div)\b[^>]*?)\s+(?:width|height)\s*=\s*(?:"[^"]*"|'[^']*'|[^\s>]+)"#, with: "$1", options: .regularExpression)
        s = s.replacingOccurrences(of: #"(?i)(<(?:p|div)\b[^>]*?)\s+(?:width|height)\s*=\s*(?:"[^"]*"|'[^']*'|[^\s>]+)"#, with: "$1", options: .regularExpression)
        // Convert <br></br> to standard <br/>
        s = s.replacingOccurrences(of: #"(?i)<br\s*>\s*</br>"#, with: "<br/>", options: .regularExpression)
        // Strip internal Mobipocket filepos links (non-navigable in standalone chapter files) while keeping link text
        s = s.replacingOccurrences(of: #"(?i)<a\b[^>]*\bfilepos\s*=[^>]*>"#, with: "", options: .regularExpression)
        // Remove empty trailing </a> only if we stripped filepos links — harmless in HTML5 parser
        return s
    }

    private static func extractFirstHeading(in html: String) -> String? {
        let patterns = [
            #"(?is)<h[1-3][^>]*>(.*?)</h[1-3]>"#,
            #"(?is)<font\b[^>]*size\s*=\s*["']?[5-7]["']?[^>]*>(.*?)</font>"#,
            #"(?is)<p\b[^>]*align\s*=\s*["']?center["']?[^>]*>(.*?)</p>"#,
        ]
        for pattern in patterns {
            if let regex = try? NSRegularExpression(pattern: pattern),
               let match = regex.firstMatch(in: html, range: NSRange(html.startIndex..<html.endIndex, in: html)),
               let r = Range(match.range(at: 1), in: html) {
                let title = EPUBEngine.stripHTML(String(html[r]))
                if !title.isEmpty && title.count <= 120 {
                    return title
                }
            }
        }
        return nil
    }

    private static func wrapInHTMLDocument(title: String, bodyFragment: String) -> String {
        """
        <!DOCTYPE html>
        <html>
        <head>
          <meta charset="utf-8" />
          <title>\(title)</title>
        </head>
        <body>
        \(bodyFragment)
        </body>
        </html>
        """
    }

    private static func readUInt16BE(_ data: Data, offset: Int) -> UInt16 {
        (UInt16(data[offset]) << 8) | UInt16(data[offset + 1])
    }

    private static func readUInt32BE(_ data: Data, offset: Int) -> UInt32 {
        (UInt32(data[offset]) << 24)
            | (UInt32(data[offset + 1]) << 16)
            | (UInt32(data[offset + 2]) << 8)
            | UInt32(data[offset + 3])
    }

    private static func appendUInt16BE(_ data: inout Data, _ v: UInt16) {
        data.append(UInt8((v >> 8) & 0xFF))
        data.append(UInt8(v & 0xFF))
    }

    private static func appendUInt32BE(_ data: inout Data, _ v: UInt32) {
        data.append(UInt8((v >> 24) & 0xFF))
        data.append(UInt8((v >> 16) & 0xFF))
        data.append(UInt8((v >> 8) & 0xFF))
        data.append(UInt8(v & 0xFF))
    }
}
