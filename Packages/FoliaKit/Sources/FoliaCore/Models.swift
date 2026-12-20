import Foundation

// MARK: - Document Format

public enum DocumentFormat: String, Codable, CaseIterable, Hashable, Sendable {
    case pdf
    case markdown
    case txt
    case epub
    case mobi
    case azw

    public init?(fileExtension: String) {
        switch fileExtension.lowercased() {
        case "pdf":
            self = .pdf
        case "md", "markdown", "mdown":
            self = .markdown
        case "txt", "text":
            self = .txt
        case "epub":
            self = .epub
        case "mobi", "prc":
            self = .mobi
        case "azw", "azw3", "kf8":
            self = .azw
        default:
            return nil
        }
    }

    public var badgeLabel: String {
        switch self {
        case .pdf: return "PDF"
        case .markdown: return "MD"
        case .txt: return "TXT"
        case .epub: return "EPUB"
        case .mobi: return "MOBI"
        case .azw: return "AZW"
        }
    }

    public var defaultExtension: String {
        switch self {
        case .pdf: return "pdf"
        case .markdown: return "md"
        case .txt: return "txt"
        case .epub: return "epub"
        case .mobi: return "mobi"
        case .azw: return "azw3"
        }
    }

    public var symbolName: String {
        switch self {
        case .pdf: return "doc.richtext"
        case .markdown: return "doc.text"
        case .txt: return "doc.plaintext"
        case .epub, .mobi, .azw: return "book.closed"
        }
    }

    public var defaultSubdirectory: String {
        switch self {
        case .pdf: return "Papers"
        case .markdown: return "Notes"
        case .txt: return "Documents"
        case .epub, .mobi, .azw: return "Books"
        }
    }

    public var isEbook: Bool {
        switch self {
        case .epub, .mobi, .azw: return true
        default: return false
        }
    }

    public var requiresTranscoding: Bool {
        self == .mobi || self == .azw
    }

    public var isEditableText: Bool {
        self == .markdown || self == .txt
    }
}

// MARK: - Metadata Status

public enum MetadataStatus: String, Codable, Hashable, Sendable {
    case pending
    case enriched
    case manual
    case failed
}

// MARK: - Reading Progress

public struct ReadingProgress: Codable, Hashable, Sendable {
    public var pageIndex: Int?
    public var chapterIndex: Int?
    public var scrollOffset: Double?
    public var lineNumber: Int?
    public var updatedAt: Date

    public init(
        pageIndex: Int? = nil,
        chapterIndex: Int? = nil,
        scrollOffset: Double? = nil,
        lineNumber: Int? = nil,
        updatedAt: Date = Date()
    ) {
        self.pageIndex = pageIndex
        self.chapterIndex = chapterIndex
        self.scrollOffset = scrollOffset
        self.lineNumber = lineNumber
        self.updatedAt = updatedAt
    }
}

// MARK: - Document

public struct Document: Identifiable, Codable, Hashable, Sendable {
    public var id: String
    public var citeKey: String
    public var title: String
    public var authors: [String]
    public var venue: String?
    public var year: Int?
    public var abstractText: String?
    public var doi: String?
    public var arxivID: String?
    public var isbn: String?
    public var citationCount: Int?
    public var fileRelPath: String
    public var fileFormat: DocumentFormat
    public var fileSize: Int64
    public var sha256: String
    public var isRead: Bool
    public var isStarred: Bool
    public var isCloudOnly: Bool
    public var readingProgress: ReadingProgress?
    public var coverRelPath: String?
    public var metadataStatus: MetadataStatus
    public var addedAt: Date
    public var updatedAt: Date
    public var trashedAt: Date?

    public var isTrashed: Bool { trashedAt != nil }

    public init(
        id: String = UUID().uuidString,
        citeKey: String? = nil,
        title: String,
        authors: [String] = [],
        venue: String? = nil,
        year: Int? = nil,
        abstractText: String? = nil,
        doi: String? = nil,
        arxivID: String? = nil,
        isbn: String? = nil,
        citationCount: Int? = nil,
        fileRelPath: String,
        fileFormat: DocumentFormat,
        fileSize: Int64 = 0,
        sha256: String,
        isRead: Bool = false,
        isStarred: Bool = false,
        isCloudOnly: Bool = false,
        readingProgress: ReadingProgress? = nil,
        coverRelPath: String? = nil,
        metadataStatus: MetadataStatus = .pending,
        addedAt: Date = Date(),
        updatedAt: Date = Date(),
        trashedAt: Date? = nil
    ) {
        self.id = id
        self.title = title
        self.authors = authors
        self.venue = venue
        self.year = year
        self.abstractText = abstractText
        self.doi = doi
        self.arxivID = arxivID
        self.isbn = isbn
        self.citationCount = citationCount
        self.fileRelPath = fileRelPath
        self.fileFormat = fileFormat
        self.fileSize = fileSize
        self.sha256 = sha256
        self.isRead = isRead
        self.isStarred = isStarred
        self.isCloudOnly = isCloudOnly
        self.readingProgress = readingProgress
        self.coverRelPath = coverRelPath
        self.metadataStatus = metadataStatus
        self.addedAt = addedAt
        self.updatedAt = updatedAt
        self.trashedAt = trashedAt
        self.citeKey = citeKey ?? Self.generateCiteKey(title: title, authors: authors, year: year, fallbackID: id)
    }

    public var firstAuthor: String {
        authors.first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    public var firstAuthorLastName: String {
        let author = firstAuthor
        guard !author.isEmpty else { return "Unknown" }
        if author.contains(",") {
            return author.split(separator: ",").first.map { String($0).trimmingCharacters(in: .whitespaces) } ?? author
        }
        let parts = author.split(separator: " ")
        return parts.last.map(String.init) ?? author
    }

    public var shortTitle: String {
        let cleaned = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return "Untitled" }
        let words = cleaned.split { $0.isWhitespace || $0 == ":" || $0 == "-" }
        if words.count > 1 {
            return words.prefix(6).joined(separator: " ")
        }
        return String(cleaned.prefix(40))
    }

    public static func generateCiteKey(title: String, authors: [String], year: Int?, fallbackID: String) -> String {
        let rawAuthor = authors.first ?? ""
        let family: String
        if rawAuthor.contains(",") {
            family = String(rawAuthor.split(separator: ",").first ?? "")
        } else {
            family = String(rawAuthor.split(separator: " ").last ?? "")
        }
        let cleanAuthor = family.lowercased().filter { $0.isLetter || $0.isNumber }
        let yearPart = year.map(String.init) ?? ""
        let firstWord = title
            .split { !$0.isLetter && !$0.isNumber }
            .first
            .map { String($0).lowercased() } ?? ""

        let combined = "\(cleanAuthor)\(yearPart)\(firstWord)"
        if combined.isEmpty {
            return "doc\(fallbackID.prefix(8).lowercased())"
        }
        return combined
    }
}

// MARK: - Unified Groups (Multi-Group Organization + Colored Tagging)

public struct CollectionItem: Identifiable, Codable, Hashable, Sendable {
    public var id: String
    public var parentID: String?
    public var name: String
    public var colorHex: String
    public var sortOrder: Int
    public var createdAt: Date

    public init(
        id: String = UUID().uuidString,
        parentID: String? = nil,
        name: String,
        colorHex: String = "#007AFF",
        sortOrder: Int = 0,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.parentID = parentID
        self.name = name
        self.colorHex = colorHex
        self.sortOrder = sortOrder
        self.createdAt = createdAt
    }

    public func fullPath(in all: [CollectionItem]) -> String {
        let map = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })
        var segments: [String] = [name]
        var cursor = parentID
        var guardDepth = 0
        while let pid = cursor, let parent = map[pid], guardDepth < 24 {
            segments.append(parent.name)
            cursor = parent.parentID
            guardDepth += 1
        }
        return segments.reversed().joined(separator: "/")
    }
}

public struct CollectionTreeNode: Identifiable, Hashable, Sendable {
    public var id: String { collection.id }
    public let collection: CollectionItem
    public var children: [CollectionTreeNode]

    public init(collection: CollectionItem, children: [CollectionTreeNode] = []) {
        self.collection = collection
        self.children = children
    }

    public static func buildTree(from items: [CollectionItem]) -> [CollectionTreeNode] {
        let grouped = Dictionary(grouping: items) { $0.parentID }
        func makeNodes(parentID: String?) -> [CollectionTreeNode] {
            let children = (grouped[parentID] ?? []).sorted {
                if $0.sortOrder != $1.sortOrder { return $0.sortOrder < $1.sortOrder }
                return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
            }
            return children.map { CollectionTreeNode(collection: $0, children: makeNodes(parentID: $0.id)) }
        }
        return makeNodes(parentID: nil)
    }
}

// MARK: - Nested Tags

public struct TagItem: Identifiable, Codable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var fullPath: String
    public var colorHex: String
    public var createdAt: Date

    public init(
        id: String = UUID().uuidString,
        fullPath: String,
        colorHex: String = "#007AFF",
        createdAt: Date = Date()
    ) {
        let normalized = Self.normalize(fullPath)
        self.id = id
        self.fullPath = normalized
        self.name = normalized.split(separator: "/").last.map(String.init) ?? normalized
        self.colorHex = colorHex
        self.createdAt = createdAt
    }

    public static func normalize(_ raw: String) -> String {
        let trimmed = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "#/"))
        let segments = trimmed
            .split(separator: "/")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return segments.joined(separator: "/")
    }
}

public struct TagTreeNode: Identifiable, Hashable, Sendable {
    public var id: String { fullPath }
    public let name: String
    public let fullPath: String
    public let colorHex: String
    public let tag: TagItem?
    public var children: [TagTreeNode]

    public init(name: String, fullPath: String, colorHex: String, tag: TagItem?, children: [TagTreeNode] = []) {
        self.name = name
        self.fullPath = fullPath
        self.colorHex = colorHex
        self.tag = tag
        self.children = children
    }

    public static func buildTree(from tags: [TagItem]) -> [TagTreeNode] {
        final class Builder {
            let name: String
            let fullPath: String
            var colorHex: String = "#007AFF"
            var tag: TagItem?
            var children: [String: Builder] = [:]

            init(name: String, fullPath: String) {
                self.name = name
                self.fullPath = fullPath
            }

            func build() -> TagTreeNode {
                let sortedChildren = children.values
                    .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
                    .map { $0.build() }
                return TagTreeNode(
                    name: name,
                    fullPath: fullPath,
                    colorHex: tag?.colorHex ?? colorHex,
                    tag: tag,
                    children: sortedChildren
                )
            }
        }

        let root = Builder(name: "", fullPath: "")
        for tag in tags {
            let parts = tag.fullPath.split(separator: "/").map(String.init)
            var current = root
            var pathAcc = ""
            for part in parts {
                pathAcc = pathAcc.isEmpty ? part : "\(pathAcc)/\(part)"
                if let existing = current.children[part] {
                    current = existing
                } else {
                    let next = Builder(name: part, fullPath: pathAcc)
                    next.colorHex = tag.colorHex
                    current.children[part] = next
                    current = next
                }
            }
            current.tag = tag
            current.colorHex = tag.colorHex
        }

        return root.children.values
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            .map { $0.build() }
    }
}

// MARK: - Annotations

public enum AnnotationKind: String, Codable, CaseIterable, Hashable, Sendable {
    case highlight
    case underline
    case note
    case excerpt
}

public struct AnnotationRect: Codable, Hashable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }
}

public struct AnnotationItem: Identifiable, Codable, Hashable, Sendable {
    public var id: String
    public var documentID: String
    public var kind: AnnotationKind
    public var pageIndex: Int
    public var bounds: [AnnotationRect]
    public var selectedText: String
    public var noteText: String?
    public var colorHex: String
    public var createdAt: Date
    public var updatedAt: Date

    public init(
        id: String = UUID().uuidString,
        documentID: String,
        kind: AnnotationKind,
        pageIndex: Int,
        bounds: [AnnotationRect] = [],
        selectedText: String = "",
        noteText: String? = nil,
        colorHex: String = "#FFD60A",
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.documentID = documentID
        self.kind = kind
        self.pageIndex = pageIndex
        self.bounds = bounds
        self.selectedText = selectedText
        self.noteText = noteText
        self.colorHex = colorHex
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

// MARK: - Bidirectional Links

public struct DocumentLink: Identifiable, Codable, Hashable, Sendable {
    public var id: String
    public var sourceDocID: String
    public var targetDocID: String
    public var anchorPage: Int?
    public var rawSyntax: String
    public var createdAt: Date

    public init(
        id: String = UUID().uuidString,
        sourceDocID: String,
        targetDocID: String,
        anchorPage: Int? = nil,
        rawSyntax: String,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.sourceDocID = sourceDocID
        self.targetDocID = targetDocID
        self.anchorPage = anchorPage
        self.rawSyntax = rawSyntax
        self.createdAt = createdAt
    }
}

// MARK: - Smart Views

public enum SmartViewField: String, Codable, CaseIterable, Hashable, Sendable {
    case format
    case isRead
    case isStarred
    case isCloudOnly
    case hasAnnotations
    case addedWithinDays
    case yearMin
    case yearMax
    case tagPrefix
    case titleContains
}

public enum SmartViewMatchMode: String, Codable, Hashable, Sendable {
    case all
    case any
}

public struct SmartViewCondition: Codable, Hashable, Sendable {
    public var field: SmartViewField
    public var value: String

    public init(field: SmartViewField, value: String) {
        self.field = field
        self.value = value
    }
}

public struct SmartViewRuleSet: Codable, Hashable, Sendable {
    public var matchMode: SmartViewMatchMode
    public var conditions: [SmartViewCondition]

    public init(matchMode: SmartViewMatchMode = .all, conditions: [SmartViewCondition] = []) {
        self.matchMode = matchMode
        self.conditions = conditions
    }
}

public struct SmartView: Identifiable, Codable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var iconName: String
    public var isBuiltin: Bool
    public var rules: SmartViewRuleSet
    public var sortOrder: Int

    public init(
        id: String = UUID().uuidString,
        name: String,
        iconName: String = "sparkles",
        isBuiltin: Bool = false,
        rules: SmartViewRuleSet,
        sortOrder: Int = 100
    ) {
        self.id = id
        self.name = name
        self.iconName = iconName
        self.isBuiltin = isBuiltin
        self.rules = rules
        self.sortOrder = sortOrder
    }

    public static let builtinViews: [SmartView] = [
        SmartView(
            id: "builtin.all",
            name: "全部文档",
            iconName: "tray.full",
            isBuiltin: true,
            rules: SmartViewRuleSet(matchMode: .all, conditions: []),
            sortOrder: 0
        ),
        SmartView(
            id: "builtin.recent",
            name: "最近导入",
            iconName: "clock",
            isBuiltin: true,
            rules: SmartViewRuleSet(matchMode: .all, conditions: [
                SmartViewCondition(field: .addedWithinDays, value: "14")
            ]),
            sortOrder: 1
        ),
        SmartView(
            id: "builtin.starred",
            name: "已加星标",
            iconName: "star",
            isBuiltin: true,
            rules: SmartViewRuleSet(matchMode: .all, conditions: [
                SmartViewCondition(field: .isStarred, value: "true")
            ]),
            sortOrder: 2
        ),
        SmartView(
            id: "builtin.annotated",
            name: "含批注文档",
            iconName: "highlighter",
            isBuiltin: true,
            rules: SmartViewRuleSet(matchMode: .all, conditions: [
                SmartViewCondition(field: .hasAnnotations, value: "true")
            ]),
            sortOrder: 3
        ),
        SmartView(
            id: "builtin.gallery",
            name: "书架",
            iconName: "books.vertical",
            isBuiltin: true,
            rules: SmartViewRuleSet(matchMode: .any, conditions: [
                SmartViewCondition(field: .format, value: "epub"),
                SmartViewCondition(field: .format, value: "mobi"),
                SmartViewCondition(field: .format, value: "azw"),
            ]),
            sortOrder: 4
        ),
        SmartView(
            id: "builtin.notes",
            name: "笔记",
            iconName: "note.text",
            isBuiltin: true,
            rules: SmartViewRuleSet(matchMode: .all, conditions: [
                SmartViewCondition(field: .format, value: "markdown")
            ]),
            sortOrder: 5
        ),
    ]
}

// MARK: - Search Result

public enum SearchSourceType: String, Codable, Hashable, Sendable {
    case metadata
    case body
    case annotation
    case note
}

public struct SearchResult: Identifiable, Hashable, Sendable {
    public var id: String { "\(documentID)::\(sourceType.rawValue)::\(location ?? -1)::\(snippet.hashValue)" }
    public let documentID: String
    public let documentTitle: String
    public let authors: [String]
    public let fileFormat: DocumentFormat
    public let sourceType: SearchSourceType
    public let location: Int?
    public let snippet: String
    public let score: Double

    public init(
        documentID: String,
        documentTitle: String,
        authors: [String],
        fileFormat: DocumentFormat,
        sourceType: SearchSourceType,
        location: Int?,
        snippet: String,
        score: Double
    ) {
        self.documentID = documentID
        self.documentTitle = documentTitle
        self.authors = authors
        self.fileFormat = fileFormat
        self.sourceType = sourceType
        self.location = location
        self.snippet = snippet
        self.score = score
    }
}

// MARK: - Errors

public enum FoliaError: Error, LocalizedError, Sendable {
    case duplicateDocument(existingTitle: String, existingID: String)
    case unsupportedFormat(String)
    case fileNotFound(String)
    case databaseError(String)
    case metadataFetchFailed(String)
    case transcodingFailed(String)
    case drmProtected(String)
    case syncAuthRequired
    case syncFailed(String)
    case invalidInput(String)

    public var errorDescription: String? {
        switch self {
        case let .duplicateDocument(title, _):
            return "库中已存在相同文件：「\(title)」，已拦截重复导入。"
        case let .unsupportedFormat(ext):
            return "不支持的文档格式：.\(ext)"
        case let .fileNotFound(path):
            return "找不到文件：\(path)"
        case let .databaseError(msg):
            return "数据库错误：\(msg)"
        case let .metadataFetchFailed(msg):
            return "元数据获取失败：\(msg)"
        case let .transcodingFailed(msg):
            return "电子书转码失败：\(msg)"
        case let .drmProtected(msg):
            return "该电子书受 DRM 保护，无法直接解析：\(msg)"
        case .syncAuthRequired:
            return "请先在设置中登录 Google 账号以启用云同步。"
        case let .syncFailed(msg):
            return "云同步失败：\(msg)"
        case let .invalidInput(msg):
            return "输入参数无效：\(msg)"
        }
    }
}
