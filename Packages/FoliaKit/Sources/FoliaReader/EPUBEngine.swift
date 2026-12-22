import Compression
import FoliaCore
import Foundation

public struct EPUBChapter: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public let index: Int
    public let title: String
    public let relativeHref: String

    public init(id: String, index: Int, title: String, relativeHref: String) {
        self.id = id
        self.index = index
        self.title = title
        self.relativeHref = relativeHref
    }
}

public struct EPUBPackage: Codable, Hashable, Sendable {
    public let title: String
    public let authors: [String]
    public let publisher: String?
    public let isbn: String?
    public let description: String?
    public let subjects: [String]
    public let rootDirectoryPath: String
    public let opfDirectoryRelativePath: String
    public let coverRelativePath: String?
    public let chapters: [EPUBChapter]

    public init(
        title: String,
        authors: [String],
        publisher: String?,
        isbn: String?,
        description: String? = nil,
        subjects: [String] = [],
        rootDirectoryPath: String,
        opfDirectoryRelativePath: String,
        coverRelativePath: String?,
        chapters: [EPUBChapter]
    ) {
        self.title = title
        self.authors = authors
        self.publisher = publisher
        self.isbn = isbn
        self.description = description
        self.subjects = subjects
        self.rootDirectoryPath = rootDirectoryPath
        self.opfDirectoryRelativePath = opfDirectoryRelativePath
        self.coverRelativePath = coverRelativePath
        self.chapters = chapters
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.title = try c.decode(String.self, forKey: .title)
        self.authors = try c.decode([String].self, forKey: .authors)
        self.publisher = try c.decodeIfPresent(String.self, forKey: .publisher)
        self.isbn = try c.decodeIfPresent(String.self, forKey: .isbn)
        self.description = try c.decodeIfPresent(String.self, forKey: .description)
        self.subjects = (try? c.decode([String].self, forKey: .subjects)) ?? []
        self.rootDirectoryPath = try c.decode(String.self, forKey: .rootDirectoryPath)
        self.opfDirectoryRelativePath = try c.decode(String.self, forKey: .opfDirectoryRelativePath)
        self.coverRelativePath = try c.decodeIfPresent(String.self, forKey: .coverRelativePath)
        self.chapters = try c.decode([EPUBChapter].self, forKey: .chapters)
    }

    public var rootURL: URL {
        URL(fileURLWithPath: rootDirectoryPath, isDirectory: true)
    }

    public var coverURL: URL? {
        guard let rel = coverRelativePath, !rel.isEmpty else { return nil }
        let base = opfDirectoryRelativePath.isEmpty
            ? rootURL
            : rootURL.appendingPathComponent(opfDirectoryRelativePath, isDirectory: true)
        let candidate = base.appendingPathComponent(rel)
        if FileManager.default.fileExists(atPath: candidate.path) {
            return candidate
        }
        let rootCandidate = rootURL.appendingPathComponent(rel)
        return FileManager.default.fileExists(atPath: rootCandidate.path) ? rootCandidate : nil
    }

    public func chapterURL(for chapter: EPUBChapter) -> URL {
        let base = opfDirectoryRelativePath.isEmpty
            ? rootURL
            : rootURL.appendingPathComponent(opfDirectoryRelativePath, isDirectory: true)
        return base.appendingPathComponent(chapter.relativeHref)
    }
}

/// Lightweight cover + metadata snapshot extracted in milliseconds without unzipping the whole EPUB
/// or transcoding the full MOBI text payload to disk.
public struct QuickBookShelfMetadata: Sendable {
    public let title: String?
    public let authors: [String]
    public let publisher: String?
    public let description: String?
    public let subjects: [String]
    public let chapterCount: Int
    public let coverImageData: Data?

    public init(
        title: String?,
        authors: [String],
        publisher: String?,
        description: String?,
        subjects: [String],
        chapterCount: Int,
        coverImageData: Data?
    ) {
        self.title = title
        self.authors = authors
        self.publisher = publisher
        self.description = description
        self.subjects = subjects
        self.chapterCount = chapterCount
        self.coverImageData = coverImageData
    }
}

/// Zero-dependency pure Swift ZIP extractor backed by Apple's Compression framework (ZLIB/DEFLATE).
public enum PureSwiftZIPExtractor {
    public struct EntryRecord: Sendable {
        public let name: String
        public let method: UInt16
        public let compressedSize: Int
        public let uncompressedSize: Int
        public let localHeaderOffset: Int
    }

    /// Parses ONLY the ZIP central directory (O(entries), <0.1ms) without decompressing any files.
    public static func indexEntries(in zipData: Data) -> [String: EntryRecord] {
        guard let eocdOffset = findEOCD(in: zipData) else { return [:] }
        let cdCount = Int(readUInt16LE(zipData, offset: eocdOffset + 10))
        let cdOffset = Int(readUInt32LE(zipData, offset: eocdOffset + 16))
        var cursor = cdOffset
        var result: [String: EntryRecord] = [:]
        result.reserveCapacity(cdCount)

        for _ in 0..<cdCount {
            guard cursor + 46 <= zipData.count,
                  readUInt32LE(zipData, offset: cursor) == 0x02014B50
            else { break }

            let method = readUInt16LE(zipData, offset: cursor + 10)
            let compressedSize = Int(readUInt32LE(zipData, offset: cursor + 20))
            let uncompressedSize = Int(readUInt32LE(zipData, offset: cursor + 24))
            let nameLen = Int(readUInt16LE(zipData, offset: cursor + 28))
            let extraLen = Int(readUInt16LE(zipData, offset: cursor + 30))
            let commentLen = Int(readUInt16LE(zipData, offset: cursor + 32))
            let localHeaderOffset = Int(readUInt32LE(zipData, offset: cursor + 42))

            let nameStart = cursor + 46
            guard nameStart + nameLen <= zipData.count else { break }
            let entryName = String(decoding: zipData[nameStart..<(nameStart + nameLen)], as: UTF8.self)
            cursor = nameStart + nameLen + extraLen + commentLen

            if !entryName.hasSuffix("/"), !entryName.hasPrefix("/"), !entryName.contains("..") {
                result[entryName] = EntryRecord(
                    name: entryName,
                    method: method,
                    compressedSize: compressedSize,
                    uncompressedSize: uncompressedSize,
                    localHeaderOffset: localHeaderOffset
                )
            }
        }
        return result
    }

    /// Inflates a single indexed ZIP entry directly into memory (zero disk writes).
    public static func extractEntry(_ entry: EntryRecord, from zipData: Data) -> Data? {
        guard entry.localHeaderOffset + 30 <= zipData.count,
              readUInt32LE(zipData, offset: entry.localHeaderOffset) == 0x04034B50
        else { return nil }

        let localNameLen = Int(readUInt16LE(zipData, offset: entry.localHeaderOffset + 26))
        let localExtraLen = Int(readUInt16LE(zipData, offset: entry.localHeaderOffset + 28))
        let dataStart = entry.localHeaderOffset + 30 + localNameLen + localExtraLen
        let dataEnd = dataStart + entry.compressedSize
        guard dataEnd <= zipData.count else { return nil }

        let slice = zipData[dataStart..<dataEnd]
        switch entry.method {
        case 0:
            return Data(slice)
        case 8:
            return try? inflateRawDeflate(Data(slice), expectedSize: entry.uncompressedSize)
        default:
            return nil
        }
    }
    public static func extract(zipURL: URL, to destinationURL: URL) throws {
        let data = try Data(contentsOf: zipURL, options: .mappedIfSafe)
        try extract(zipData: data, to: destinationURL)
    }

    public static func extract(zipData: Data, to destinationURL: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: destinationURL, withIntermediateDirectories: true)

        guard let eocdOffset = findEOCD(in: zipData) else {
            throw FoliaError.transcodingFailed("Invalid ZIP archive: missing End of Central Directory.")
        }

        let cdCount = Int(readUInt16LE(zipData, offset: eocdOffset + 10))
        let cdOffset = Int(readUInt32LE(zipData, offset: eocdOffset + 16))
        var cursor = cdOffset

        for _ in 0..<cdCount {
            guard cursor + 46 <= zipData.count,
                  readUInt32LE(zipData, offset: cursor) == 0x02014B50
            else {
                throw FoliaError.transcodingFailed("Malformed ZIP central directory header.")
            }

            let method = readUInt16LE(zipData, offset: cursor + 10)
            let compressedSize = Int(readUInt32LE(zipData, offset: cursor + 20))
            let uncompressedSize = Int(readUInt32LE(zipData, offset: cursor + 24))
            let nameLen = Int(readUInt16LE(zipData, offset: cursor + 28))
            let extraLen = Int(readUInt16LE(zipData, offset: cursor + 30))
            let commentLen = Int(readUInt16LE(zipData, offset: cursor + 32))
            let localHeaderOffset = Int(readUInt32LE(zipData, offset: cursor + 42))

            let nameStart = cursor + 46
            guard nameStart + nameLen <= zipData.count else { break }
            let entryName = String(decoding: zipData[nameStart..<(nameStart + nameLen)], as: UTF8.self)
            cursor = nameStart + nameLen + extraLen + commentLen

            // Prevent zip-slip path traversal
            guard !entryName.hasPrefix("/"), !entryName.contains("..") else { continue }
            let outURL = destinationURL.appendingPathComponent(entryName)

            if entryName.hasSuffix("/") {
                try fm.createDirectory(at: outURL, withIntermediateDirectories: true)
                continue
            }

            guard localHeaderOffset + 30 <= zipData.count,
                  readUInt32LE(zipData, offset: localHeaderOffset) == 0x04034B50
            else { continue }

            let localNameLen = Int(readUInt16LE(zipData, offset: localHeaderOffset + 26))
            let localExtraLen = Int(readUInt16LE(zipData, offset: localHeaderOffset + 28))
            let dataStart = localHeaderOffset + 30 + localNameLen + localExtraLen
            let dataEnd = dataStart + compressedSize
            guard dataEnd <= zipData.count else { continue }

            let compressedSlice = zipData[dataStart..<dataEnd]
            let decoded: Data
            switch method {
            case 0: // STORED
                decoded = Data(compressedSlice)
            case 8: // DEFLATE (raw deflate supported directly by COMPRESSION_ZLIB)
                decoded = try inflateRawDeflate(Data(compressedSlice), expectedSize: uncompressedSize)
            default:
                throw FoliaError.transcodingFailed("Unsupported ZIP compression method: \(method)")
            }

            try fm.createDirectory(at: outURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try decoded.write(to: outURL, options: .atomic)
        }
    }

    /// Creates a minimal valid STORED ZIP archive (helpful for tests and synthetic EPUB generation).
    public static func createStoredZIP(entries: [(path: String, data: Data)]) -> Data {
        var archive = Data()
        var centralDirectory = Data()

        for entry in entries {
            let nameData = Data(entry.path.utf8)
            let crc = crc32(entry.data)
            let localOffset = UInt32(archive.count)

            // Local file header
            appendUInt32LE(&archive, 0x04034B50)
            appendUInt16LE(&archive, 20)
            appendUInt16LE(&archive, 0)
            appendUInt16LE(&archive, 0) // STORED
            appendUInt16LE(&archive, 0)
            appendUInt16LE(&archive, 0)
            appendUInt32LE(&archive, crc)
            appendUInt32LE(&archive, UInt32(entry.data.count))
            appendUInt32LE(&archive, UInt32(entry.data.count))
            appendUInt16LE(&archive, UInt16(nameData.count))
            appendUInt16LE(&archive, 0)
            archive.append(nameData)
            archive.append(entry.data)

            // Central directory header
            appendUInt32LE(&centralDirectory, 0x02014B50)
            appendUInt16LE(&centralDirectory, 20)
            appendUInt16LE(&centralDirectory, 20)
            appendUInt16LE(&centralDirectory, 0)
            appendUInt16LE(&centralDirectory, 0)
            appendUInt16LE(&centralDirectory, 0)
            appendUInt16LE(&centralDirectory, 0)
            appendUInt32LE(&centralDirectory, crc)
            appendUInt32LE(&centralDirectory, UInt32(entry.data.count))
            appendUInt32LE(&centralDirectory, UInt32(entry.data.count))
            appendUInt16LE(&centralDirectory, UInt16(nameData.count))
            appendUInt16LE(&centralDirectory, 0)
            appendUInt16LE(&centralDirectory, 0)
            appendUInt16LE(&centralDirectory, 0)
            appendUInt16LE(&centralDirectory, 0)
            appendUInt32LE(&centralDirectory, 0)
            appendUInt32LE(&centralDirectory, localOffset)
            centralDirectory.append(nameData)
        }

        let cdOffset = UInt32(archive.count)
        archive.append(centralDirectory)

        // End of central directory
        appendUInt32LE(&archive, 0x06054B50)
        appendUInt16LE(&archive, 0)
        appendUInt16LE(&archive, 0)
        appendUInt16LE(&archive, UInt16(entries.count))
        appendUInt16LE(&archive, UInt16(entries.count))
        appendUInt32LE(&archive, UInt32(centralDirectory.count))
        appendUInt32LE(&archive, cdOffset)
        appendUInt16LE(&archive, 0)

        return archive
    }

    /// Deterministically packs an unpacked macOS/Apple Books `.epub/` directory bundle
    /// into a standard single-file EPUB ZIP archive (with `mimetype` stored first per OCF spec).
    public static func packEPUBDirectory(at directoryURL: URL) throws -> Data {
        let fm = FileManager.default
        let baseURL = directoryURL.resolvingSymlinksInPath().standardizedFileURL
        let basePath = baseURL.path

        var entries: [(path: String, data: Data)] = []
        var mimetypeData: Data?

        if let enumerator = fm.enumerator(
            at: baseURL,
            includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) {
            while let child = enumerator.nextObject() as? URL {
                let name = child.lastPathComponent
                if name == ".DS_Store" || name.hasPrefix("._") { continue }
                let resolved = child.resolvingSymlinksInPath().standardizedFileURL
                var isDir: ObjCBool = false
                guard fm.fileExists(atPath: resolved.path, isDirectory: &isDir), !isDir.boolValue else { continue }

                let fullPath = child.standardizedFileURL.path
                guard fullPath.hasPrefix(basePath + "/") else { continue }
                let relPath = String(fullPath.dropFirst(basePath.count + 1))
                guard !relPath.isEmpty, !relPath.contains("..") else { continue }
                if relPath.hasPrefix("__MACOSX/") { continue }

                let fileData = try Data(contentsOf: resolved)
                if relPath == "mimetype" {
                    mimetypeData = fileData
                } else {
                    entries.append((relPath, fileData))
                }
            }
        }

        entries.sort { $0.path < $1.path }
        let finalMimetype = mimetypeData ?? Data("application/epub+zip".utf8)
        var ordered: [(path: String, data: Data)] = [("mimetype", finalMimetype)]
        ordered.append(contentsOf: entries)
        return createStoredZIP(entries: ordered)
    }

    private static func inflateRawDeflate(_ compressed: Data, expectedSize: Int) throws -> Data {
        if expectedSize == 0 { return Data() }
        var bufferSize = max(expectedSize + 64, 4096)
        for _ in 0..<4 {
            var destination = Data(count: bufferSize)
            let decodedCount = destination.withUnsafeMutableBytes { dstPtr in
                compressed.withUnsafeBytes { srcPtr in
                    guard let dst = dstPtr.bindMemory(to: UInt8.self).baseAddress,
                          let src = srcPtr.bindMemory(to: UInt8.self).baseAddress
                    else { return 0 }
                    return compression_decode_buffer(dst, bufferSize, src, compressed.count, nil, COMPRESSION_ZLIB)
                }
            }
            if decodedCount > 0 && decodedCount < bufferSize {
                destination.count = decodedCount
                return destination
            }
            bufferSize *= 4
        }
        throw FoliaError.transcodingFailed("Failed to inflate DEFLATE stream in EPUB archive.")
    }

    private static func findEOCD(in data: Data) -> Int? {
        guard data.count >= 22 else { return nil }
        let minOffset = max(0, data.count - 65_557)
        var offset = data.count - 22
        while offset >= minOffset {
            if readUInt32LE(data, offset: offset) == 0x06054B50 {
                return offset
            }
            offset -= 1
        }
        return nil
    }

    private static func readUInt16LE(_ data: Data, offset: Int) -> UInt16 {
        UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
    }

    private static func readUInt32LE(_ data: Data, offset: Int) -> UInt32 {
        UInt32(data[offset])
            | (UInt32(data[offset + 1]) << 8)
            | (UInt32(data[offset + 2]) << 16)
            | (UInt32(data[offset + 3]) << 24)
    }

    private static func appendUInt16LE(_ data: inout Data, _ v: UInt16) {
        data.append(UInt8(v & 0xFF))
        data.append(UInt8((v >> 8) & 0xFF))
    }

    private static func appendUInt32LE(_ data: inout Data, _ v: UInt32) {
        data.append(UInt8(v & 0xFF))
        data.append(UInt8((v >> 8) & 0xFF))
        data.append(UInt8((v >> 16) & 0xFF))
        data.append(UInt8((v >> 24) & 0xFF))
    }

    private static let crc32Table: [UInt32] = {
        (0..<256).map { i -> UInt32 in
            var c = UInt32(i)
            for _ in 0..<8 {
                c = (c & 1) != 0 ? (0xEDB8_8320 ^ (c >> 1)) : (c >> 1)
            }
            return c
        }
    }()

    private static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data {
            let idx = Int((crc ^ UInt32(byte)) & 0xFF)
            crc = crc32Table[idx] ^ (crc >> 8)
        }
        return crc ^ 0xFFFF_FFFF
    }
}

public enum EPUBEngine {
    /// Ultra-fast (~2–4ms) in-memory EPUB cover & metadata extractor for the Bookshelf Gallery.
    /// Supports both standard single-file `.epub` ZIPs and unpacked macOS `.epub/` directory packages.
    public static func extractQuickShelfMetadata(epubURL: URL) -> QuickBookShelfMetadata? {
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: epubURL.path, isDirectory: &isDir), isDir.boolValue {
            return extractQuickShelfMetadataFromDirectory(epubURL)
        }
        guard let zipData = try? Data(contentsOf: epubURL, options: .mappedIfSafe) else { return nil }
        let entries = PureSwiftZIPExtractor.indexEntries(in: zipData)
        guard !entries.isEmpty else { return nil }

        func findEntry(_ relativePath: String) -> PureSwiftZIPExtractor.EntryRecord? {
            let normalized = relativePath
                .replacingOccurrences(of: "\\", with: "/")
                .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            if let direct = entries[normalized] { return direct }
            if let decoded = normalized.removingPercentEncoding, let match = entries[decoded] { return match }
            let lower = normalized.lowercased()
            return entries.values.first(where: { $0.name.lowercased() == lower })
        }

        let opfRelPath: String
        if let containerEntry = findEntry("META-INF/container.xml"),
           let containerData = PureSwiftZIPExtractor.extractEntry(containerEntry, from: zipData),
           let parsed = parseContainerOPFPath(containerData) {
            opfRelPath = parsed
        } else if let anyOPF = entries.values.first(where: { $0.name.lowercased().hasSuffix(".opf") }) {
            opfRelPath = anyOPF.name
        } else {
            return nil
        }

        guard let opfEntry = findEntry(opfRelPath),
              let opfData = PureSwiftZIPExtractor.extractEntry(opfEntry, from: zipData)
        else { return nil }

        let opfDirRel = (opfRelPath as NSString).deletingLastPathComponent
        func resolveRelative(_ href: String) -> String {
            let clean = href.removingPercentEncoding ?? href
            guard !opfDirRel.isEmpty else { return clean }
            let base = URL(fileURLWithPath: "/\(opfDirRel)", isDirectory: true)
            let resolved = URL(fileURLWithPath: clean, relativeTo: base).standardizedFileURL.path
            return resolved.hasPrefix("/") ? String(resolved.dropFirst()) : resolved
        }

        let opfParser = OPFParser()
        let xml = XMLParser(data: opfData)
        xml.delegate = opfParser
        xml.parse()

        var coverData: Data?
        let coverHref = opfParser.coverHref ?? opfParser.fallbackCoverHref
        if let coverHref {
            let resolved = resolveRelative(coverHref)
            if let entry = findEntry(resolved) ?? findEntry(coverHref) {
                coverData = PureSwiftZIPExtractor.extractEntry(entry, from: zipData)
            }
        }
        // Fallback: look for any entry named *cover*.jpg/jpeg/png if OPF omitted explicit cover tag
        if coverData == nil {
            if let fallbackImg = entries.values.first(where: {
                let low = $0.name.lowercased()
                return low.contains("cover") && (low.hasSuffix(".jpg") || low.hasSuffix(".jpeg") || low.hasSuffix(".png"))
            }) {
                coverData = PureSwiftZIPExtractor.extractEntry(fallbackImg, from: zipData)
            }
        }

        var description = opfParser.bookDescription.map { stripHTML($0) }.flatMap { $0.count >= 12 ? $0 : nil }
        if description == nil {
            let boilerplateMarkers = ["project gutenberg", "this ebook is for the use of anyone", "table of contents", "contents"]
            for itemID in opfParser.spineItemIDs.prefix(4) {
                guard let href = opfParser.manifestHrefByID[itemID],
                      let entry = findEntry(resolveRelative(href)) ?? findEntry(href),
                      entry.uncompressedSize < 450_000,
                      let data = PureSwiftZIPExtractor.extractEntry(entry, from: zipData)
                else { continue }
                let html = decodeHTMLData(data).text
                let plain = stripHTML(String(html.prefix(6000)))
                let lowered = plain.lowercased()
                if plain.count < 40 { continue }
                if boilerplateMarkers.contains(where: { lowered.hasPrefix($0) || lowered.prefix(120).contains($0) }) && opfParser.spineItemIDs.count > 1 {
                    continue
                }
                description = plain.count > 240 ? String(plain.prefix(240)) + "…" : plain
                break
            }
        }

        return QuickBookShelfMetadata(
            title: opfParser.title,
            authors: opfParser.authors,
            publisher: opfParser.publisher,
            description: description,
            subjects: opfParser.subjects,
            chapterCount: opfParser.spineItemIDs.count,
            coverImageData: coverData
        )
    }

    private static func extractQuickShelfMetadataFromDirectory(_ dirURL: URL) -> QuickBookShelfMetadata? {
        let fm = FileManager.default
        let containerURL = dirURL.appendingPathComponent("META-INF/container.xml")
        let opfRelPath: String
        if let containerData = try? Data(contentsOf: containerURL),
           let parsed = parseContainerOPFPath(containerData) {
            opfRelPath = parsed
        } else if let enumerator = fm.enumerator(at: dirURL, includingPropertiesForKeys: nil),
                  let found = enumerator.compactMap({ $0 as? URL }).first(where: { $0.pathExtension.lowercased() == "opf" }) {
            opfRelPath = String(found.path.dropFirst(dirURL.path.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        } else {
            return nil
        }

        let opfURL = dirURL.appendingPathComponent(opfRelPath)
        guard let opfData = try? Data(contentsOf: opfURL) else { return nil }
        let opfDirURL = opfURL.deletingLastPathComponent()

        let opfParser = OPFParser()
        let xml = XMLParser(data: opfData)
        xml.delegate = opfParser
        xml.parse()

        var coverData: Data?
        if let coverHref = opfParser.coverHref ?? opfParser.fallbackCoverHref {
            let clean = coverHref.removingPercentEncoding ?? coverHref
            let url = opfDirURL.appendingPathComponent(clean)
            coverData = try? Data(contentsOf: url)
        }

        let description = opfParser.bookDescription.map { stripHTML($0) }.flatMap { $0.count >= 12 ? $0 : nil }
        return QuickBookShelfMetadata(
            title: opfParser.title,
            authors: opfParser.authors,
            publisher: opfParser.publisher,
            description: description,
            subjects: opfParser.subjects,
            chapterCount: opfParser.spineItemIDs.count,
            coverImageData: coverData
        )
    }

    public static func prepareBook(epubURL: URL, sha256: String, cacheRoot: URL) throws -> EPUBPackage {
        let targetDir = cacheRoot.appendingPathComponent(sha256, isDirectory: true)
        let manifestCache = targetDir.appendingPathComponent(".folia_epub_package_v3.json")

        if let cachedData = try? Data(contentsOf: manifestCache),
           let cached = try? JSONDecoder().decode(EPUBPackage.self, from: cachedData),
           FileManager.default.fileExists(atPath: targetDir.path) {
            return cached
        }

        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: epubURL.path, isDirectory: &isDir), isDir.boolValue {
            if FileManager.default.fileExists(atPath: targetDir.path) {
                try? FileManager.default.removeItem(at: targetDir)
            }
            try FileManager.default.createDirectory(at: targetDir.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: epubURL, to: targetDir)
        } else {
            try PureSwiftZIPExtractor.extract(zipURL: epubURL, to: targetDir)
        }

        // Normalize chapter HTML/XHTML encodings to UTF-8 and ensure .html/.htm chapters declare
        // <meta charset="utf-8" /> within WebKit's 1024-byte prescan window (prevents ISO-8859-1 mojibake).
        normalizeCachedHTMLChapters(in: targetDir)

        let containerURL = targetDir.appendingPathComponent("META-INF/container.xml")
        let containerData = try Data(contentsOf: containerURL)
        let opfRelPath = parseContainerOPFPath(containerData) ?? "content.opf"
        let opfURL = targetDir.appendingPathComponent(opfRelPath)
        let opfDirRel = (opfRelPath as NSString).deletingLastPathComponent
        let opfData = try Data(contentsOf: opfURL)

        // Remove any stale combined scroll HTML from previous cache versions so Scroll Mode uses normalized text
        let opfBaseDir = opfDirRel.isEmpty
            ? targetDir
            : targetDir.appendingPathComponent(opfDirRel, isDirectory: true)
        let staleScrollHTML = opfBaseDir.appendingPathComponent("_folia_continuous_scroll_v1.html")
        if FileManager.default.fileExists(atPath: staleScrollHTML.path) {
            try? FileManager.default.removeItem(at: staleScrollHTML)
        }

        let opfParser = OPFParser()
        let xml = XMLParser(data: opfData)
        xml.delegate = opfParser
        xml.parse()

        // Try NCX TOC labels if available
        var titleByHref: [String: String] = [:]
        if let ncxHref = opfParser.ncxHref {
            let ncxURL = (opfDirRel.isEmpty ? targetDir : targetDir.appendingPathComponent(opfDirRel))
                .appendingPathComponent(ncxHref)
            if let ncxData = try? Data(contentsOf: ncxURL) {
                titleByHref = parseNCXLabels(ncxData)
            }
        }

        var chapters: [EPUBChapter] = []
        for (idx, itemID) in opfParser.spineItemIDs.enumerated() {
            guard let href = opfParser.manifestHrefByID[itemID] else { continue }
            let cleanHref = href.removingPercentEncoding ?? href
            let chapterTitle = titleByHref[cleanHref]
                ?? titleByHref[href]
                ?? "Chapter \(idx + 1)"
            chapters.append(EPUBChapter(id: itemID, index: idx, title: chapterTitle, relativeHref: cleanHref))
        }

        let resolvedCoverHref = opfParser.coverHref?.removingPercentEncoding
            ?? opfParser.fallbackCoverHref?.removingPercentEncoding

        let pkg = EPUBPackage(
            title: opfParser.title ?? epubURL.deletingPathExtension().lastPathComponent,
            authors: opfParser.authors,
            publisher: opfParser.publisher,
            isbn: opfParser.isbn,
            description: opfParser.bookDescription.map { stripHTML($0) }.flatMap { $0.isEmpty ? nil : $0 },
            subjects: opfParser.subjects,
            rootDirectoryPath: targetDir.path,
            opfDirectoryRelativePath: opfDirRel,
            coverRelativePath: resolvedCoverHref,
            chapters: chapters
        )

        if let encoded = try? JSONEncoder().encode(pkg) {
            try? encoded.write(to: manifestCache, options: .atomic)
        }
        return pkg
    }

    public static func extractPlainTextSegments(from package: EPUBPackage) -> [(location: Int, text: String)] {
        var segments: [(Int, String)] = []
        for chapter in package.chapters {
            let url = package.chapterURL(for: chapter)
            if let data = try? Data(contentsOf: url) {
                let html = decodeHTMLData(data).text
                let plain = stripHTML(html)
                if !plain.isEmpty {
                    segments.append((chapter.index + 1, plain))
                }
            }
        }
        return segments
    }

    /// Extracts a clean readable opening blurb from the book when metadata omits a formal description.
    public static func extractOpeningBlurb(from package: EPUBPackage, maxLength: Int = 220) -> String? {
        if let desc = package.description?.trimmingCharacters(in: .whitespacesAndNewlines), !desc.isEmpty {
            return desc.count > maxLength ? String(desc.prefix(maxLength)) + "…" : desc
        }
        let boilerplateMarkers = ["project gutenberg", "this ebook is for the use of anyone", "table of contents", "contents"]
        for chapter in package.chapters.prefix(5) {
            let url = package.chapterURL(for: chapter)
            guard let data = try? Data(contentsOf: url) else { continue }
            let html = decodeHTMLData(data).text
            let plain = stripHTML(html)
            let lowered = plain.lowercased()
            if plain.count < 40 { continue }
            if boilerplateMarkers.contains(where: { lowered.hasPrefix($0) || lowered.prefix(120).contains($0) }) && package.chapters.count > 1 {
                continue
            }
            return plain.count > maxLength ? String(plain.prefix(maxLength)) + "…" : plain
        }
        // Fallback to first chapter if every chapter had preamble text
        if let first = package.chapters.first,
           let data = try? Data(contentsOf: package.chapterURL(for: first)) {
            let html = decodeHTMLData(data).text
            let plain = stripHTML(html)
            if !plain.isEmpty {
                return plain.count > maxLength ? String(plain.prefix(maxLength)) + "…" : plain
            }
        }
        return nil
    }

    /// Stitches all spine chapters into a single continuous HTML5 document inside the book's OPF directory
    /// so Scroll Mode behaves like a seamless continuous PDF (no manual Next Chapter clicks needed!).
    public static func prepareContinuousScrollHTML(for package: EPUBPackage) throws -> URL {
        let baseDir = package.opfDirectoryRelativePath.isEmpty
            ? package.rootURL
            : package.rootURL.appendingPathComponent(package.opfDirectoryRelativePath, isDirectory: true)
        let combinedURL = baseDir.appendingPathComponent("_folia_continuous_scroll_v1.html")

        if FileManager.default.fileExists(atPath: combinedURL.path) {
            return combinedURL
        }

        var styleLinks: [String] = []
        var seenLinks = Set<String>()
        var inlineStyles: [String] = []
        var sectionsHTML: [String] = []
        let linkRegex = try NSRegularExpression(pattern: #"(?is)<link\b[^>]*rel\s*=\s*["']?stylesheet["']?[^>]*>"#)
        let styleRegex = try NSRegularExpression(pattern: #"(?is)<style\b[^>]*>(.*?)</style>"#)
        let openBody = try NSRegularExpression(pattern: #"(?is)^.*?<body[^>]*>"#)
        let closeBody = try NSRegularExpression(pattern: #"(?is)</body>.*$"#)

        for chapter in package.chapters {
            let chapterFileURL = package.chapterURL(for: chapter)
            guard let data = try? Data(contentsOf: chapterFileURL) else { continue }
            let rawHTML = decodeHTMLData(data).text

            let chapterSubDir = (chapter.relativeHref as NSString).deletingLastPathComponent

            let nsHTML = rawHTML as NSString
            let htmlRange = NSRange(location: 0, length: nsHTML.length)
            for match in linkRegex.matches(in: rawHTML, range: htmlRange) {
                var tag = nsHTML.substring(with: match.range)
                if !chapterSubDir.isEmpty {
                    tag = rewriteRelativeAttr(in: tag, attr: "href", prefixDir: chapterSubDir)
                }
                if seenLinks.insert(tag).inserted {
                    styleLinks.append(tag)
                }
            }

            for match in styleRegex.matches(in: rawHTML, range: htmlRange) {
                let css = nsHTML.substring(with: match.range(at: 1))
                if !css.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !inlineStyles.contains(css) {
                    inlineStyles.append(css)
                }
            }

            var body = openBody.stringByReplacingMatches(in: rawHTML, range: htmlRange, withTemplate: "")
            body = closeBody.stringByReplacingMatches(in: body, range: NSRange(body.startIndex..<body.endIndex, in: body), withTemplate: "")

            if !chapterSubDir.isEmpty {
                body = rewriteRelativeAttr(in: body, attr: "src", prefixDir: chapterSubDir)
                body = rewriteRelativeAttr(in: body, attr: "xlink:href", prefixDir: chapterSubDir)
            }

            sectionsHTML.append(
                """
                <section class="folia-chapter-section" id="folia-chapter-\(chapter.index)" data-chapter-index="\(chapter.index)">
                \(body)
                </section>
                """
            )
        }

        let joinedSections = sectionsHTML.joined(separator: "\n<hr class=\"folia-chapter-divider\" />\n")
        let stylesTag = inlineStyles.isEmpty ? "" : "<style>\n\(inlineStyles.joined(separator: "\n"))\n</style>"
        let escapedTitle = package.title
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")

        let combined = """
        <!DOCTYPE html>
        <html>
        <head>
          <meta charset="utf-8" />
          <title>\(escapedTitle)</title>
          \(styleLinks.joined(separator: "\n  "))
          \(stylesTag)
        </head>
        <body>
        \(joinedSections)
        </body>
        </html>
        """

        try combined.write(to: combinedURL, atomically: true, encoding: .utf8)
        return combinedURL
    }

    private static func rewriteRelativeAttr(in html: String, attr: String, prefixDir: String) -> String {
        let escapedAttr = NSRegularExpression.escapedPattern(for: attr)
        let pattern = #"(?i)(\b"# + escapedAttr + #"\s*=\s*)(["'])([^"']+)\2"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return html }
        let ns = html as NSString
        let matches = regex.matches(in: html, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return html }
        var output = html
        for m in matches.reversed() {
            let val = ns.substring(with: m.range(at: 3)).trimmingCharacters(in: .whitespaces)
            if val.isEmpty || val.hasPrefix("#") || val.hasPrefix("/") || val.contains("://") || val.hasPrefix("data:") {
                continue
            }
            let joined = (prefixDir as NSString).appendingPathComponent(val)
            let normalized = (joined as NSString).standardizingPath
            if let r = Range(m.range(at: 3), in: output) {
                output.replaceSubrange(r, with: normalized)
            }
        }
        return output
    }

    public static func resolvedPaperColors(
        theme: EPUBTheme,
        fallbackAppTheme: AppThemeMode = .multicolor,
        systemIsDark: Bool = false
    ) -> (bg: String, fg: String, link: String, isMonochrome: Bool) {
        let effective: EPUBTheme
        if theme == .followApp {
            if systemIsDark {
                switch fallbackAppTheme {
                case .crimson, .coral, .amber, .ochre:
                    return ("#1A1714", "#EFE7DC", "#E59B4E", false)
                case .ink:
                    return ("#171718", "#EAEAE6", "#B6B8BE", true)
                default:
                    return ("#15171F", "#ECEEF5", "#60A0FF", false)
                }
            }
            switch fallbackAppTheme {
            case .multicolor:
                return ("#FFFFFF", "#1D1D1F", "#0066CC", false)
            case .crimson:
                return ("#FCF9F6", "#251E1D", "#C93B34", false)
            case .coral:
                return ("#FDF8FA", "#261C20", "#D44D7D", false)
            case .amber:
                return ("#FAF2E4", "#2E2114", "#C8621E", false)
            case .ochre:
                return ("#FBF7EC", "#262118", "#B68216", false)
            case .olive:
                return ("#F7F9F1", "#1E2618", "#6C8E2E", false)
            case .celadon:
                return ("#F3F8F5", "#192620", "#1E8456", false)
            case .teal:
                return ("#F2F8F9", "#172528", "#0E8E98", false)
            case .sky:
                return ("#F5FAFE", "#16232E", "#1992D4", false)
            case .cobalt:
                return ("#F8FAFD", "#181E29", "#0066DD", false)
            case .indigo:
                return ("#F8F8FD", "#1B1B2B", "#5250CC", false)
            case .violet:
                return ("#FAF7FC", "#241B29", "#9A42C8", false)
            case .ink:
                return ("#F5F5F1", "#161615", "#242423", true)
            }
        } else {
            effective = theme
        }

        switch effective {
        case .followApp, .alabaster:
            return ("#FDFDFE", "#151820", "#1D6FE2", false)
        case .parchment:
            return ("#FBF7EE", "#26211B", "#C94A34", false)
        case .celadon:
            return ("#F2F7F4", "#182620", "#1E7D5E", false)
        case .amber:
            return ("#F9F1E1", "#302113", "#C85A26", false)
        case .eink:
            return ("#F3F3EF", "#141413", "#1F1F1E", true)
        case .midnight:
            return ("#141720", "#EEF0F6", "#5C9CFF", false)
        case .obsidian:
            return ("#181512", "#EFE7DC", "#E5A14A", false)
        }
    }

    public static func readerCSS(
        fontFamily: String,
        fontSize: Double,
        lineHeight: Double,
        theme: EPUBTheme,
        fallbackAppTheme: AppThemeMode = .multicolor,
        systemIsDark: Bool = false,
        paginated: Bool = false
    ) -> String {
        let colors = resolvedPaperColors(theme: theme, fallbackAppTheme: fallbackAppTheme, systemIsDark: systemIsDark)
        let mediaFilter = colors.isMonochrome ? "filter: grayscale(100%) contrast(105%) !important;" : "filter: none !important;"

        let scrollBodyRules = """
        body {
            background-color: transparent !important;
            color: \(colors.fg) !important;
            font-family: \(fontFamily) !important;
            font-size: \(fontSize)px !important;
            line-height: \(lineHeight) !important;
            max-width: 720px !important;
            width: auto !important;
            margin: 0 auto !important;
            padding: 36px 40px 84px 40px !important;
            box-sizing: border-box !important;
            overflow-wrap: break-word !important;
            word-wrap: break-word !important;
            -webkit-font-smoothing: antialiased;
        }
        """

        let paginatedBodyRules = """
        html, body {
            overflow: hidden !important;
            height: 100vh !important;
            width: 100vw !important;
            margin: 0 !important;
            padding: 0 !important;
        }
        body {
            background-color: transparent !important;
            color: \(colors.fg) !important;
            font-family: \(fontFamily) !important;
            font-size: \(fontSize)px !important;
            line-height: \(lineHeight) !important;
            box-sizing: border-box !important;
            -webkit-font-smoothing: antialiased;
        }
        /* Neutralize forced print/epub page-breaks (e.g. Gutenberg div.chapter, h2, .x-ebookmaker-cover)
           that otherwise manufacture empty blank columns inside CSS multi-column pagination. */
        div, section, article, main, header, footer, h1, h2, h3, h4, h5, h6, p, blockquote, .chapter, .x-ebookmaker-cover {
            break-before: auto !important;
            break-after: auto !important;
            page-break-before: auto !important;
            page-break-after: auto !important;
            -webkit-column-break-before: auto !important;
            -webkit-column-break-after: auto !important;
        }
        .x-ebookmaker-cover {
            height: auto !important;
            max-height: calc(100vh - 96px) !important;
        }
        """

        // Never apply CSS filter or max-width to <html>! Doing so causes contrast() to stack twice on html+body
        // (creating a visible two-tone frame under E-Ink) and clips wide lines on the right edge.
        return """
        html {
            background-color: \(paginated ? "transparent" : colors.bg) !important;
            color: \(colors.fg) !important;
            margin: 0 !important;
            padding: 0 !important;
            width: 100% !important;
            min-height: 100% !important;
            box-sizing: border-box !important;
            filter: none !important;
        }
        \(paginated ? paginatedBodyRules : scrollBodyRules)
        *, *::before, *::after {
            box-sizing: border-box !important;
        }
        body, div:not(#folia-top-layer):not(#folia-under-layer):not(.folia-book-spine), section, article, main, p, span, li, td, th, blockquote {
            background-color: transparent !important;
            color: inherit !important;
            max-width: 100% !important;
            overflow-wrap: break-word !important;
        }
        #folia-top-layer, #folia-under-layer {
            background-color: \(colors.bg) !important;
            background: \(colors.bg) !important;
        }
        #folia-curl-canvas {
            position: fixed !important;
            inset: 0 !important;
            width: 100vw !important;
            height: 100vh !important;
            max-width: none !important;
            max-height: none !important;
            pointer-events: none !important;
        }
        font {
            font-family: inherit !important;
            color: inherit !important;
            font-size: inherit !important;
        }
        font[size="6"], font[size="7"] {
            font-size: 1.55em !important;
            font-weight: 700 !important;
            line-height: 1.3 !important;
        }
        font[size="5"] {
            font-size: 1.25em !important;
            font-weight: 600 !important;
            line-height: 1.35 !important;
        }
        h1, h2, h3, h4 {
            color: \(colors.fg) !important;
            line-height: 1.32 !important;
            break-after: avoid;
            page-break-after: avoid;
        }
        p {
            margin-top: 0.55em !important;
            margin-bottom: 0.75em !important;
        }
        a { color: \(colors.link) !important; }
        img, svg, canvas:not(#folia-curl-canvas), video {
            max-width: 100% !important;
            max-height: calc(100vh - 140px) !important;
            height: auto !important;
            object-fit: contain;
            \(mediaFilter)
        }
        table {
            width: auto !important;
            max-width: 100% !important;
            border-collapse: collapse;
        }
        pre, code {
            white-space: pre-wrap !important;
            overflow-wrap: anywhere !important;
        }
        .folia-chapter-section {
            display: block;
            margin: 0;
            padding: 0;
        }
        hr.folia-chapter-divider {
            border: none !important;
            height: 1px !important;
            margin: 3.2em auto 2.8em auto !important;
            width: 36% !important;
            background: currentColor !important;
            opacity: 0.14 !important;
        }
        """
    }

    public static func stripHTML(_ html: String) -> String {
        html.replacingOccurrences(of: #"<script[\s\S]*?</script>"#, with: " ", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: #"<style[\s\S]*?</style>"#, with: " ", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: #"<[^>]+>"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func parseContainerOPFPath(_ data: Data) -> String? {
        let delegate = ContainerXMLParser()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.parse()
        return delegate.fullPath
    }

    private static func parseNCXLabels(_ data: Data) -> [String: String] {
        let delegate = NCXParser()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.parse()
        return delegate.labelsByHref
    }

    // MARK: - Chapter HTML/XHTML Encoding Detection & UTF-8 Charset Normalization

    /// Decodes EPUB chapter bytes with BOM detection, strict UTF-8 validation, declared-charset sniffing
    /// (GB18030/GBK/GB2312/Big5/Shift-JIS/EUC-KR/Windows-1252), and `PlainTextEngine` fallback.
    public static func decodeHTMLData(_ data: Data) -> (text: String, wasUTF8: Bool) {
        if data.isEmpty {
            return ("", true)
        }
        if data.starts(with: [0xEF, 0xBB, 0xBF]),
           let str = String(data: data.dropFirst(3), encoding: .utf8) {
            return (str, true)
        }
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]),
           let str = String(data: data, encoding: .utf16) {
            return (str, false)
        }
        if let str = String(data: data, encoding: .utf8) {
            return (str, true)
        }

        // Sniff explicit declared charset/encoding in header bytes (ASCII-compatible prefix)
        let headerBytes = data.prefix(2048)
        if let headerASCII = String(data: headerBytes, encoding: .isoLatin1),
           let declaredName = extractDeclaredCharsetName(from: headerASCII),
           let enc = stringEncoding(forCharsetName: declaredName),
           let decoded = String(data: data, encoding: enc) {
            return (decoded, false)
        }

        let fallback = PlainTextEngine.decode(data: data)
        return (fallback.text, fallback.encoding == .utf8)
    }

    /// Ensures cached `.html`/`.htm`/`.xhtml` chapters inside the unpacked EPUB cache directory are UTF-8
    /// and that `.html`/`.htm` chapters explicitly declare `<meta charset="utf-8" />` inside WebKit's
    /// 1024-byte prescan window. Never modifies the user's original EPUB file.
    private static func normalizeCachedHTMLChapters(in directoryURL: URL) {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: directoryURL,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return }

        while let fileURL = enumerator.nextObject() as? URL {
            let ext = fileURL.pathExtension.lowercased()
            guard ext == "html" || ext == "htm" || ext == "xhtml" else { continue }
            if fileURL.lastPathComponent == "_folia_continuous_scroll_v1.html" { continue }

            guard let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey]),
                  values.isRegularFile == true,
                  let data = try? Data(contentsOf: fileURL)
            else { continue }

            let decoded = decodeHTMLData(data)
            if let normalized = normalizeHTMLDocument(decoded.text, isXHTML: ext == "xhtml", wasUTF8: decoded.wasUTF8) {
                try? normalized.write(to: fileURL, atomically: true, encoding: .utf8)
            }
        }
    }

    /// Returns a normalized UTF-8 HTML/XHTML string if modification is needed, or `nil` when already safe.
    static func normalizeHTMLDocument(_ text: String, isXHTML: Bool, wasUTF8: Bool) -> String? {
        let prescanSlice = utf8PrefixString(text, maxBytes: 1024)
        let headInspectSlice = String(text.prefix(4096))

        let hasUTF8MetaInPrescan = containsUTF8MetaCharset(in: prescanSlice)
        let hasNonUTF8Meta = containsNonUTF8MetaCharset(in: headInspectSlice)
        let hasNonUTF8XMLDecl = containsNonUTF8XMLDeclaration(in: headInspectSlice)

        if isXHTML {
            // XML parser defaults to UTF-8 automatically; only touch .xhtml if it was non-UTF-8 or declared non-UTF-8
            guard !wasUTF8 || hasNonUTF8XMLDecl || hasNonUTF8Meta else { return nil }
            var out = text
            if hasNonUTF8XMLDecl {
                out = rewriteXMLDeclarationToUTF8(in: out)
            }
            if hasNonUTF8Meta {
                out = rewriteMetaCharsetsToUTF8(in: out)
            }
            return out
        }

        // .html / .htm loaded via WKWebView.loadFileURL uses HTML5 parser with NO HTTP Content-Type header:
        // it MUST be UTF-8 AND declare <meta charset="utf-8" /> within the first 1024 bytes.
        if wasUTF8 && hasUTF8MetaInPrescan && !hasNonUTF8Meta && !hasNonUTF8XMLDecl {
            return nil
        }

        var out = text
        if hasNonUTF8XMLDecl {
            out = rewriteXMLDeclarationToUTF8(in: out)
        }
        if hasNonUTF8Meta {
            out = rewriteMetaCharsetsToUTF8(in: out)
        }

        if !containsUTF8MetaCharset(in: utf8PrefixString(out, maxBytes: 1024)) {
            out = injectUTF8MetaCharset(into: out)
        }
        return out
    }

    private static func utf8PrefixString(_ text: String, maxBytes: Int) -> String {
        let utf8 = text.utf8
        if utf8.count <= maxBytes { return text }
        var idx = utf8.index(utf8.startIndex, offsetBy: maxBytes)
        while idx > utf8.startIndex && idx.samePosition(in: text) == nil {
            idx = utf8.index(before: idx)
        }
        return String(text[..<(idx.samePosition(in: text) ?? text.startIndex)])
    }

    private static func extractDeclaredCharsetName(from header: String) -> String? {
        let patterns = [
            #"(?i)<meta\b[^>]*\bcharset\s*=\s*["']?\s*([a-z0-9_\-]+)"#,
            #"(?i)<meta\b[^>]*\bcontent\s*=\s*["'][^"']*charset\s*=\s*([a-z0-9_\-]+)"#,
            #"(?i)<\?xml\b[^>]*\bencoding\s*=\s*["']([a-z0-9_\-]+)["']"#,
        ]
        let ns = header as NSString
        let full = NSRange(location: 0, length: ns.length)
        for pattern in patterns {
            if let regex = try? NSRegularExpression(pattern: pattern),
               let m = regex.firstMatch(in: header, range: full) {
                return ns.substring(with: m.range(at: 1)).lowercased()
            }
        }
        return nil
    }

    private static func stringEncoding(forCharsetName name: String) -> String.Encoding? {
        switch name.lowercased() {
        case "utf-8", "utf8":
            return .utf8
        case "utf-16", "utf16":
            return .utf16
        case "utf-16le":
            return .utf16LittleEndian
        case "utf-16be":
            return .utf16BigEndian
        case "gbk", "gb2312", "gb18030", "gb_2312-80", "x-gbk", "csgb2312":
            return DetectedTextEncoding.gb18030.stringEncoding
        case "big5", "big5-hkscs", "x-big5":
            let cf = CFStringEncoding(CFStringEncodings.big5_HKSCS_1999.rawValue)
            return String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cf))
        case "shift_jis", "shift-jis", "sjis", "x-sjis":
            return .shiftJIS
        case "euc-jp":
            return .japaneseEUC
        case "euc-kr", "ks_c_5601-1987":
            let cf = CFStringEncoding(CFStringEncodings.EUC_KR.rawValue)
            return String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cf))
        case "windows-1252", "cp1252":
            return .windowsCP1252
        case "iso-8859-1", "latin1":
            return .isoLatin1
        default:
            return nil
        }
    }

    private static func containsUTF8MetaCharset(in slice: String) -> Bool {
        let patterns = [
            #"(?i)<meta\b[^>]*\bcharset\s*=\s*["']?\s*utf-?8\b"#,
            #"(?i)<meta\b[^>]*\bcontent\s*=\s*["'][^"']*charset\s*=\s*utf-?8\b"#,
        ]
        let ns = slice as NSString
        let full = NSRange(location: 0, length: ns.length)
        return patterns.contains { pattern in
            (try? NSRegularExpression(pattern: pattern))?.firstMatch(in: slice, range: full) != nil
        }
    }

    private static func containsNonUTF8MetaCharset(in slice: String) -> Bool {
        guard let regex = try? NSRegularExpression(
            pattern: #"(?i)<meta\b[^>]*\bcharset\s*=\s*["']?\s*([a-z0-9_\-]+)"#
        ) else { return false }
        let ns = slice as NSString
        let matches = regex.matches(in: slice, range: NSRange(location: 0, length: ns.length))
        for m in matches {
            let val = ns.substring(with: m.range(at: 1)).lowercased()
            if val != "utf-8" && val != "utf8" {
                return true
            }
        }
        return false
    }

    private static func containsNonUTF8XMLDeclaration(in slice: String) -> Bool {
        guard let regex = try? NSRegularExpression(
            pattern: #"(?i)<\?xml\b[^>]*\bencoding\s*=\s*["']([a-z0-9_\-]+)["']"#
        ) else { return false }
        let ns = slice as NSString
        guard let m = regex.firstMatch(in: slice, range: NSRange(location: 0, length: ns.length)) else { return false }
        let val = ns.substring(with: m.range(at: 1)).lowercased()
        return val != "utf-8" && val != "utf8"
    }

    private static func rewriteXMLDeclarationToUTF8(in text: String) -> String {
        guard let regex = try? NSRegularExpression(
            pattern: #"(?i)(<\?xml\b[^>]*\bencoding\s*=\s*["'])([a-z0-9_\-]+)(["'])"#
        ) else { return text }
        let limit = min((text as NSString).length, 512)
        return regex.stringByReplacingMatches(
            in: text,
            range: NSRange(location: 0, length: limit),
            withTemplate: "$1UTF-8$3"
        )
    }

    private static func rewriteMetaCharsetsToUTF8(in text: String) -> String {
        guard let regex = try? NSRegularExpression(
            pattern: #"(?i)(<meta\b[^>]*\bcharset\s*=\s*["']?\s*)([a-z0-9_\-]+)"#
        ) else { return text }
        let limit = min((text as NSString).length, 4096)
        return regex.stringByReplacingMatches(
            in: text,
            range: NSRange(location: 0, length: limit),
            withTemplate: "$1utf-8"
        )
    }

    private static func injectUTF8MetaCharset(into text: String) -> String {
        let ns = text as NSString
        let searchLimit = min(ns.length, 4096)
        let searchRange = NSRange(location: 0, length: searchLimit)

        // 1. Best placement: immediately inside <head...> so it is guaranteed within the first 1024 bytes
        if let headRegex = try? NSRegularExpression(pattern: #"(?i)<head(?:\s+[^>]*)?>"#),
           let m = headRegex.firstMatch(in: text, range: searchRange) {
            let insertAt = NSMaxRange(m.range)
            var out = text
            if let r = Range(NSRange(location: insertAt, length: 0), in: out) {
                out.replaceSubrange(r, with: "<meta charset=\"utf-8\" />")
                return out
            }
        }

        // 2. Fallback: immediately after <html...>
        if let htmlRegex = try? NSRegularExpression(pattern: #"(?i)<html(?:\s+[^>]*)?>"#),
           let m = htmlRegex.firstMatch(in: text, range: searchRange) {
            let insertAt = NSMaxRange(m.range)
            var out = text
            if let r = Range(NSRange(location: insertAt, length: 0), in: out) {
                out.replaceSubrange(r, with: "<head><meta charset=\"utf-8\" /></head>")
                return out
            }
        }

        // 3. Bare fragment fallback
        return "<meta charset=\"utf-8\" />\n" + text
    }
}

private final class ContainerXMLParser: NSObject, XMLParserDelegate {
    var fullPath: String?
    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes: [String: String] = [:]) {
        if elementName == "rootfile", let path = attributes["full-path"] {
            fullPath = path
        }
    }
}

private final class OPFParser: NSObject, XMLParserDelegate {
    var title: String?
    var authors: [String] = []
    var publisher: String?
    var isbn: String?
    var bookDescription: String?
    var subjects: [String] = []
    var manifestHrefByID: [String: String] = [:]
    var spineItemIDs: [String] = []
    var ncxHref: String?
    var coverHref: String?
    var fallbackCoverHref: String?

    private var coverMetaID: String?
    private var currentElement = ""
    private var currentText = ""

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes: [String: String] = [:]) {
        currentElement = elementName.lowercased()
        currentText = ""

        if currentElement == "item", let id = attributes["id"], let href = attributes["href"] {
            manifestHrefByID[id] = href
            let mediaType = attributes["media-type"]?.lowercased() ?? ""
            if mediaType == "application/x-dtbncx+xml" {
                ncxHref = href
            }
            if attributes["properties"]?.contains("cover-image") == true || id == coverMetaID {
                coverHref = href
            } else if mediaType.hasPrefix("image/") {
                let lowerID = id.lowercased()
                let lowerHref = href.lowercased()
                if lowerID.contains("cover") || lowerHref.contains("cover") {
                    if fallbackCoverHref == nil { fallbackCoverHref = href }
                }
            }
        } else if currentElement == "itemref", let idref = attributes["idref"] {
            spineItemIDs.append(idref)
        } else if currentElement == "meta", attributes["name"] == "cover", let content = attributes["content"] {
            coverMetaID = content
            if let existing = manifestHrefByID[content] {
                coverHref = existing
            }
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        currentText += string
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        let local = elementName.lowercased().split(separator: ":").last.map(String.init) ?? elementName.lowercased()
        let text = currentText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }

        switch local {
        case "title":
            if title == nil { title = text }
        case "creator":
            authors.append(text)
        case "publisher":
            if publisher == nil { publisher = text }
        case "description":
            if bookDescription == nil { bookDescription = text }
        case "subject":
            if !subjects.contains(text) { subjects.append(text) }
        case "identifier":
            let digits = text.filter { $0.isNumber || $0 == "X" || $0 == "x" }
            if digits.count == 13 || digits.count == 10 {
                isbn = digits.uppercased()
            }
        default:
            break
        }
        currentText = ""
    }
}

private final class NCXParser: NSObject, XMLParserDelegate {
    var labelsByHref: [String: String] = [:]
    private var currentLabel: String?
    private var collectingText = false
    private var buffer = ""

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes: [String: String] = [:]) {
        let local = elementName.lowercased().split(separator: ":").last.map(String.init) ?? elementName.lowercased()
        if local == "text" {
            collectingText = true
            buffer = ""
        } else if local == "content", let src = attributes["src"], let label = currentLabel {
            let cleanHref = src.split(separator: "#").first.map(String.init) ?? src
            if labelsByHref[cleanHref] == nil {
                labelsByHref[cleanHref] = label
            }
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if collectingText { buffer += string }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        let local = elementName.lowercased().split(separator: ":").last.map(String.init) ?? elementName.lowercased()
        if local == "text" {
            collectingText = false
            let trimmed = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { currentLabel = trimmed }
        }
    }
}
