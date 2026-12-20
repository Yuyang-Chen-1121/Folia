import AppKit
import FoliaCore
import FoliaLibrary
import FoliaReader
import ImageIO
import Observation
import SwiftUI

// MARK: - Bookshelf Grouping Mode

enum BookshelfGroupingMode: String, CaseIterable, Identifiable {
    case smart
    case groups
    case author
    case all

    var id: String { rawValue }

    func title(english: Bool) -> String {
        switch self {
        case .smart: return english ? "Smart" : "智能分类"
        case .groups: return english ? "Groups" : "按分组"
        case .author: return english ? "Author" : "按作者"
        case .all: return english ? "All" : "全部书籍"
        }
    }
}

// MARK: - Bookshelf Metadata and Cover Cache

private struct BookShelfBookMeta: Codable, Sendable {
    let blurb: String
    let subjects: [String]
    let chapterCount: Int
    let publisher: String?
    let packageAuthors: [String]
    let packageTitle: String?
    let hasCover: Bool
}

@MainActor
@Observable
private final class BookShelfAssetCache {
    @ObservationIgnored private var entries: [String: BookShelfBookMeta] = [:]
    private(set) var revision = 0

    @ObservationIgnored private let covers: NSCache<NSURL, NSImage> = {
        let cache = NSCache<NSURL, NSImage>()
        cache.totalCostLimit = 16 * 1024 * 1024
        return cache
    }()

    func metadata(for doc: Document) -> BookShelfBookMeta? {
        _ = revision
        return entries[Self.key(for: doc)]
    }

    nonisolated static func key(for doc: Document) -> String {
        "\(doc.sha256)::\(doc.isCloudOnly)"
    }

    @ObservationIgnored private var libraryRoot: URL?

    func loadMetadata(for books: [Document], paths: LibraryPaths) async {
        if libraryRoot != paths.rootURL {
            libraryRoot = paths.rootURL
            entries.removeAll()
            covers.removeAllObjects()
            revision &+= 1
        }
        let pending = books.filter { entries[Self.key(for: $0)] == nil }
        guard !pending.isEmpty else { return }

        let directory = Self.cacheDirectory(in: paths)
        await withTaskGroup(of: (String, BookShelfBookMeta?).self) { group in
            var remaining = pending.makeIterator()
            func enqueueNext() {
                guard !Task.isCancelled, let doc = remaining.next() else { return }
                let key = Self.key(for: doc)
                group.addTask {
                    guard !Task.isCancelled else { return (key, nil) }
                    return (key, Self.readMetadata(for: doc, paths: paths, directory: directory))
                }
            }

            for _ in 0..<min(4, pending.count) { enqueueNext() }

            var hasUpdates = false
            var nextRefresh = ContinuousClock.now
            for await (key, metadata) in group {
                guard !Task.isCancelled else {
                    group.cancelAll()
                    break
                }
                if let metadata {
                    entries[key] = metadata
                    hasUpdates = true
                    let now = ContinuousClock.now
                    if now >= nextRefresh {
                        revision &+= 1
                        hasUpdates = false
                        nextRefresh = now + .milliseconds(180)
                    }
                }
                enqueueNext()
            }
            if hasUpdates { revision &+= 1 }
        }
    }

    func cover(for doc: Document, paths: LibraryPaths) async -> NSImage? {
        let url = Self.cacheDirectory(in: paths).appendingPathComponent("\(doc.sha256).jpg")
        if let cached = covers.object(forKey: url as NSURL) { return cached }

        let image = await Task.detached(priority: .userInitiated) { () -> CGImage? in
            if let source = CGImageSourceCreateWithURL(url as CFURL, nil),
               let thumbnail = Self.thumbnail(from: source) {
                return thumbnail
            }
            let fileURL = paths.resolveRelativePath(doc.fileRelPath)
            guard let data = Self.quickMetadata(at: fileURL, format: doc.fileFormat)?.coverImageData,
                  let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let thumbnail = Self.thumbnail(from: source) else { return nil }
            let bitmap = NSBitmapImageRep(cgImage: thumbnail)
            if let jpeg = bitmap.representation(using: .jpeg, properties: [.compressionFactor: 0.84]) {
                try? jpeg.write(to: url, options: .atomic)
            }
            return thumbnail
        }.value
        guard !Task.isCancelled, let image else { return nil }

        let cover = NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
        covers.setObject(cover, forKey: url as NSURL, cost: image.bytesPerRow * image.height)
        return cover
    }

    private nonisolated static func cacheDirectory(in paths: LibraryPaths) -> URL {
        paths.metadataDirURL.appendingPathComponent("cache/shelf", isDirectory: true)
    }

    private nonisolated static func readMetadata(
        for doc: Document,
        paths: LibraryPaths,
        directory: URL
    ) -> BookShelfBookMeta {
        let sidecar = directory.appendingPathComponent("\(doc.sha256).json")
        if let data = try? Data(contentsOf: sidecar),
           let metadata = try? JSONDecoder().decode(BookShelfBookMeta.self, from: data) {
            return metadata
        }

        let fileURL = paths.resolveRelativePath(doc.fileRelPath)
        guard let book = quickMetadata(at: fileURL, format: doc.fileFormat) else {
            return BookShelfBookMeta(
                blurb: "", subjects: [], chapterCount: 0, publisher: nil,
                packageAuthors: [], packageTitle: nil, hasCover: false
            )
        }

        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let metadata = BookShelfBookMeta(
            blurb: cleanBlurbText(book.description) ?? "",
            subjects: book.subjects,
            chapterCount: book.chapterCount,
            publisher: book.publisher,
            packageAuthors: book.authors,
            packageTitle: book.title,
            hasCover: book.coverImageData != nil
        )
        if let encoded = try? JSONEncoder().encode(metadata) {
            try? encoded.write(to: sidecar, options: .atomic)
        }
        return metadata
    }

    private nonisolated static func quickMetadata(at url: URL, format: DocumentFormat) -> QuickBookShelfMetadata? {
        if format.requiresTranscoding {
            return MobiTranscoder.extractQuickShelfMetadata(mobiURL: url)
        }
        return EPUBEngine.extractQuickShelfMetadata(epubURL: url)
    }

    nonisolated static func cleanBlurbText(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let stripped = raw
            .replacingOccurrences(of: #"<[^>]+>"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return stripped.count >= 12 ? stripped : nil
    }

    private nonisolated static func thumbnail(from source: CGImageSource) -> CGImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: 320,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}

// MARK: - Smart Metadata Bookshelf Classifier

struct BookshelfSection: Identifiable {
    let id: String
    let title: String
    let icon: String
    let books: [Document]
}

private enum GalleryShelfClassifier {
    private struct DomainBucket {
        let id: String
        let zhTitle: String
        let enTitle: String
        let icon: String
        let keywords: [String]
    }

    private static let buckets: [DomainBucket] = [
        DomainBucket(
            id: "philosophy",
            zhTitle: "哲学与思想",
            enTitle: "Philosophy & Strategy",
            icon: "sparkles.rectangle.stack",
            keywords: [
                "philosophy", "ethics", "metaphysics", "strategy", "art of war", "military",
                "tao", "dao", "taoism", "confucian", "buddh", "stoic", "sunzi", "sun tzu",
                "laozi", "lao tzu", "meditation", "meditations", "aurelius", "logic", "treatise",
                "哲学", "思想", "道德", "道德经", "兵法", "孙子", "老子", "庄子", "论语",
                "禅", "逻辑", "伦理", "战略", "军事", "心学", "国学", "经史",
            ]
        ),
        DomainBucket(
            id: "literature",
            zhTitle: "文学与小说",
            enTitle: "Literature & Fiction",
            icon: "book.pages",
            keywords: [
                "fiction", "novel", "fantasy", "adventure", "fairy", "wonderland", "alice",
                "story", "stories", "tale", "tales", "poetry", "poem", "drama", "literature",
                "classic", "romance", "mystery", "detective", "sherlock", "holmes", "doyle",
                "sci-fi", "science fiction", "verne", "leagues", "novella", "fable", "mythology",
                "carroll", "shakespeare", "dickens", "austen", "hong lou",
                "小说", "文学", "童话", "奇遇", "散文", "诗", "戏剧", "名著", "科幻",
                "悬疑", "武侠", "寓言", "神话", "红楼", "三国", "西游", "水浒",
            ]
        ),
        DomainBucket(
            id: "scitech",
            zhTitle: "科学与技术",
            enTitle: "Science & Tech",
            icon: "cpu",
            keywords: [
                "computer", "computing", "programming", "software", "algorithm", "machine learning",
                "deep learning", "artificial intelligence", "neural", "data science", "physics",
                "relativity", "einstein", "darwin", "species", "evolution", "natural selection",
                "mathematics", "math", "chemistry", "biology", "medicine", "engineering",
                "hardware", "chip", "circuit", "science", "technology", "astronomy", "quantum",
                "计算机", "编程", "算法", "人工智能", "深度学习", "物理", "数学", "化学",
                "生物", "医学", "工程", "科学", "技术", "芯片", "神经", "天文", "量子",
            ]
        ),
        DomainBucket(
            id: "history",
            zhTitle: "历史与人文",
            enTitle: "History & Humanities",
            icon: "building.columns",
            keywords: [
                "history", "historical", "biography", "memoir", "autobiography", "franklin",
                "machiavelli", "prince", "civilization", "empire", "dynasty", "economics",
                "economy", "finance", "sociology", "psychology", "politics", "political",
                "law", "art", "architecture", "music", "design", "culture", "anthropology", "geography",
                "历史", "传记", "回忆录", "文明", "经济", "金融", "社会", "心理", "政治",
                "法律", "艺术", "建筑", "音乐", "设计", "文化", "人类学", "地理",
            ]
        ),
        DomainBucket(
            id: "practical",
            zhTitle: "社科与实用",
            enTitle: "Guides & Applied",
            icon: "compass.drawing",
            keywords: [
                "business", "management", "leadership", "productivity", "handbook", "guide",
                "manual", "cookbook", "health", "fitness", "education", "learning", "reference",
                "self-help", "self help", "conduct", "success", "smiles",
                "商业", "管理", "效率", "指南", "手册", "教育", "成长", "科普", "健康", "实用",
            ]
        ),
    ]

    @MainActor
    static func smartCategory(for doc: Document, meta: BookShelfBookMeta?, english: Bool) -> (id: String, title: String, icon: String) {
        let subjectsJoined = (meta?.subjects ?? []).joined(separator: " ")
        let authorsJoined = (doc.authors + (meta?.packageAuthors ?? [])).joined(separator: " ")
        let corpus = [
            subjectsJoined,
            doc.title,
            meta?.packageTitle ?? "",
            authorsJoined,
            doc.venue ?? "",
            meta?.publisher ?? "",
            doc.abstractText ?? "",
        ]
        .joined(separator: " ")
        .lowercased()

        // Match curated domain buckets using weighted keyword score
        var bestBucket: DomainBucket?
        var bestScore = 0
        let subjectsLower = subjectsJoined.lowercased()
        let titleLower = (doc.title + " " + (meta?.packageTitle ?? "")).lowercased()

        for bucket in buckets {
            var score = 0
            for kw in bucket.keywords {
                if subjectsLower.contains(kw) {
                    score += 4
                } else if titleLower.contains(kw) {
                    score += 3
                } else if corpus.contains(kw) {
                    score += 1
                }
            }
            if score > bestScore {
                bestScore = score
                bestBucket = bucket
            }
        }

        if let winner = bestBucket, bestScore >= 1 {
            return (winner.id, english ? winner.enTitle : winner.zhTitle, winner.icon)
        }

        // If book carries a crisp explicit subject tag from OPF/EXTH, honor it cleanly
        if let firstSubject = meta?.subjects.first(where: {
            let trimmed = $0.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.count >= 2 && trimmed.count <= 28 && !trimmed.contains("--")
        }) {
            let clean = firstSubject.trimmingCharacters(in: .whitespacesAndNewlines)
            return ("subject:\(clean.lowercased())", clean, "tag")
        }

        // Clean script/language fallback
        let probe = doc.title + " " + (BookShelfAssetCache.cleanBlurbText(doc.abstractText) ?? meta?.blurb ?? "")
        if containsCJK(probe) {
            return ("lang.zh", english ? "Chinese Editions" : "中文藏书", "books.vertical")
        }
        return ("lang.world", english ? "World Editions" : "外文藏书", "globe.americas")
    }

    @MainActor
    static func buildSections(
        books: [Document],
        mode: BookshelfGroupingMode,
        cache: BookShelfAssetCache,
        collectionsMap: [String: [CollectionItem]],
        english: Bool
    ) -> [BookshelfSection] {
        guard !books.isEmpty else { return [] }

        switch mode {
        case .all:
            return [
                BookshelfSection(
                    id: "all",
                    title: english ? "All Books" : "全部藏书",
                    icon: "books.vertical",
                    books: books
                ),
            ]

        case .smart:
            var grouped: [String: (title: String, icon: String, books: [Document])] = [:]
            var order: [String] = []
            for doc in books {
                let cat = smartCategory(for: doc, meta: cache.metadata(for: doc), english: english)
                if grouped[cat.id] == nil {
                    order.append(cat.id)
                    grouped[cat.id] = (cat.title, cat.icon, [])
                }
                grouped[cat.id]?.books.append(doc)
            }
            // Stable domain ordering: curated buckets first, then custom subjects, then language fallbacks
            let fixedOrder = buckets.map(\.id) + ["lang.zh", "lang.world"]
            order.sort { a, b in
                let ia = fixedOrder.firstIndex(of: a) ?? 50
                let ib = fixedOrder.firstIndex(of: b) ?? 50
                if ia != ib { return ia < ib }
                return (grouped[a]?.title ?? "") < (grouped[b]?.title ?? "")
            }
            return order.compactMap { key in
                guard let entry = grouped[key] else { return nil }
                return BookshelfSection(id: key, title: entry.title, icon: entry.icon, books: entry.books)
            }

        case .groups:
            var grouped: [String: (title: String, books: [Document])] = [:]
            var order: [String] = []
            var ungrouped: [Document] = []
            for doc in books {
                let cols = collectionsMap[doc.id] ?? []
                if cols.isEmpty {
                    ungrouped.append(doc)
                } else {
                    for col in cols {
                        if grouped[col.id] == nil {
                            order.append(col.id)
                            grouped[col.id] = (col.name, [])
                        }
                        grouped[col.id]?.books.append(doc)
                    }
                }
            }
            order.sort { (grouped[$0]?.title ?? "") < (grouped[$1]?.title ?? "") }
            var sections = order.compactMap { key -> BookshelfSection? in
                guard let entry = grouped[key] else { return nil }
                return BookshelfSection(id: "col:\(key)", title: entry.title, icon: "folder", books: entry.books)
            }
            if !ungrouped.isEmpty {
                sections.append(
                    BookshelfSection(
                        id: "col:ungrouped",
                        title: english ? "Ungrouped" : "未分组",
                        icon: "tray",
                        books: ungrouped
                    )
                )
            }
            return sections

        case .author:
            var grouped: [String: [Document]] = [:]
            for doc in books {
                let meta = cache.metadata(for: doc)
                let author = (doc.authors.first ?? meta?.packageAuthors.first ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let key = author.isEmpty ? (english ? "Unknown Author" : "佚名作者") : author
                grouped[key, default: []].append(doc)
            }
            let unknownLabel = english ? "Unknown Author" : "佚名作者"
            let sortedKeys = grouped.keys.sorted { a, b in
                if a == unknownLabel { return false }
                if b == unknownLabel { return true }
                return a.localizedCaseInsensitiveCompare(b) == .orderedAscending
            }
            return sortedKeys.map { key in
                BookshelfSection(id: "author:\(key)", title: key, icon: "person.text.rectangle", books: grouped[key] ?? [])
            }
        }
    }

    private static func containsCJK(_ text: String) -> Bool {
        for scalar in text.unicodeScalars {
            if (0x4E00...0x9FFF).contains(scalar.value)
                || (0x3400...0x4DBF).contains(scalar.value)
                || (0xF900...0xFAFF).contains(scalar.value) {
                return true
            }
        }
        return false
    }
}

// MARK: - Main Simulated Physical Bookshelf Gallery View (120fps Zero-Scroll-Preference Architecture)

struct BookshelfGalleryView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var leadingHeaderClearance: CGFloat = 0
    @State private var cache = BookShelfAssetCache()
    @AppStorage("com.folia.gallery.groupingMode") private var groupingModeRaw: String = BookshelfGroupingMode.smart.rawValue
    @State private var shelfSearchText: String = ""
    @State private var hoveredBookID: String?
    @State private var hoveredBookRect: CGRect?
    @State private var hoverClearTask: Task<Void, Never>?
    @State private var cachedSections: [BookshelfSection] = []
    @State private var cachedVisibleCount: Int = 0

    private let bookWidth: CGFloat = 128
    private let bookHeight: CGFloat = 186
    private let bookSpacing: CGFloat = 26

    private var groupingMode: BookshelfGroupingMode {
        BookshelfGroupingMode(rawValue: groupingModeRaw) ?? .smart
    }

    private var books: [Document] {
        appState.filteredDocuments.filter { $0.fileFormat.isEbook && !$0.isTrashed }
    }

    private struct MetadataLoadKey: Equatable {
        let root: URL?
        let books: [String]
    }

    private var metadataLoadKey: MetadataLoadKey {
        MetadataLoadKey(root: appState.libraryManager?.paths.rootURL, books: books.map(BookShelfAssetCache.key))
    }

    private var visibleBooks: [Document] {
        let query = shelfSearchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return books }
        return books.filter { doc in
            let meta = cache.metadata(for: doc)
            let blurb = BookShelfAssetCache.cleanBlurbText(doc.abstractText) ?? meta?.blurb
            return doc.title.localizedCaseInsensitiveContains(query)
                || doc.authors.joined(separator: " ").localizedCaseInsensitiveContains(query)
                || (meta?.packageAuthors.joined(separator: " ").localizedCaseInsensitiveContains(query) ?? false)
                || (meta?.subjects.joined(separator: " ").localizedCaseInsensitiveContains(query) ?? false)
                || (blurb?.localizedCaseInsensitiveContains(query) ?? false)
        }
    }

    var body: some View {
        let palette = appState.theme
        let isDark = appState.resolvedColorScheme == .dark
        let sections = cachedSections

        VStack(spacing: 0) {
            galleryHeaderBar(bookCount: cachedVisibleCount, palette: palette, isDark: isDark)
            FoliaHairlineDivider(isDark: isDark)

            GeometryReader { geo in
                let canvasSize = geo.size
                let innerWidth = max(320, canvasSize.width - 56)
                let booksPerRow = max(2, Int((innerWidth + bookSpacing) / (bookWidth + bookSpacing)))

                ZStack(alignment: .topLeading) {
                    // Warm architectural gallery wall backdrop harmonized to active Folia theme
                    galleryWallBackdrop(palette: palette, isDark: isDark)

                    if cachedVisibleCount == 0 {
                        emptyBookshelfView(palette: palette, isDark: isDark)
                    } else {
                        ScrollView(.vertical, showsIndicators: true) {
                            LazyVStack(alignment: .leading, spacing: 34) {
                                ForEach(sections) { section in
                                    shelfSectionView(
                                        section: section,
                                        booksPerRow: booksPerRow,
                                        palette: palette,
                                        isDark: isDark
                                    )
                                }
                            }
                            .padding(.horizontal, 30)
                            .padding(.top, 24)
                            .padding(.bottom, 56)
                        }
                        if !appState.settings.themeSkinEnabled {
                            FoliaScrollEdgeFade(
                                baseColor: palette.resolvedCanvasColor(isDark: isDark),
                                height: 14
                            )
                        }
                    }

                    // Non-blocking Liquid Glass Hover Synopsis Popover Card
                    // Only queries frame for the SINGLE hovered tile (ZERO scroll-time GeometryReaders!)
                    if let hoveredID = hoveredBookID,
                       let bookRect = hoveredBookRect,
                       let hoveredDoc = sections.lazy.flatMap(\.books).first(where: { $0.id == hoveredID }) {
                        let meta = cache.metadata(for: hoveredDoc)
                        let category = GalleryShelfClassifier.smartCategory(
                            for: hoveredDoc,
                            meta: meta,
                            english: appState.isEnglish
                        )
                        let cardPos = computeSynopsisOrigin(
                            bookRect: bookRect,
                            canvasSize: canvasSize,
                            cardWidth: 308,
                            estimatedHeight: 238
                        )

                        BookSynopsisHoverCard(
                            document: hoveredDoc,
                            meta: meta,
                            categoryTitle: category.title,
                            categoryIcon: category.icon,
                            palette: palette,
                            isDark: isDark,
                            isEnglish: appState.isEnglish
                        )
                        .frame(width: 308)
                        .position(x: cardPos.x, y: cardPos.y)
                        .allowsHitTesting(false)
                        .zIndex(50)
                        .transition(.opacity.combined(with: .scale(scale: 0.96)))
                        .animation(FoliaMotion.snappy(reduceMotion: reduceMotion), value: hoveredBookID)
                    }
                }
                .coordinateSpace(name: "BookshelfCanvas")
            }
        }
        .onChange(of: appState.filteredDocuments, initial: true) { rebuildSections() }
        .onChange(of: shelfSearchText) { rebuildSections() }
        .onChange(of: groupingMode) { rebuildSections() }
        .onChange(of: appState.isEnglish) { rebuildSections() }
        .onChange(of: appState.documentCollectionsMap) {
            if groupingMode == .groups { rebuildSections() }
        }
        .onChange(of: cache.revision) {
            if groupingMode == .smart || groupingMode == .author || !shelfSearchText.isEmpty {
                rebuildSections()
            }
        }
        .task(id: metadataLoadKey, priority: .utility) {
            guard let paths = appState.libraryManager?.paths else { return }
            await cache.loadMetadata(for: books, paths: paths)
        }
    }

    private func rebuildSections() {
        let books = visibleBooks
        cachedVisibleCount = books.count
        cachedSections = GalleryShelfClassifier.buildSections(
            books: books,
            mode: groupingMode,
            cache: cache,
            collectionsMap: appState.documentCollectionsMap,
            english: appState.isEnglish
        )
    }

    // MARK: - Top Header Bar

    @ViewBuilder
    private func galleryHeaderBar(bookCount: Int, palette: FoliaThemePalette, isDark: Bool) -> some View {
        HStack(spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "books.vertical.fill")
                    .font(.system(size: 14.5, weight: .semibold))
                    .foregroundStyle(palette.accentColor)
                Text(appState.tr("书架", "Bookshelf"))
                    .font(FoliaType.sectionHeading)
                    .tracking(-0.15)
                    .foregroundStyle(.primary)
                Text("\(bookCount)")
                    .font(FoliaType.badge.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Color.primary.opacity(isDark ? 0.12 : 0.07), in: Capsule())
            }

            Spacer(minLength: 10)

            // Grouping Mode Segmented Picker
            Picker("", selection: $groupingModeRaw) {
                ForEach(BookshelfGroupingMode.allCases) { mode in
                    Text(mode.title(english: appState.isEnglish)).tag(mode.rawValue)
                }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .frame(maxWidth: 300)

            // Compact Shelf Filter Input
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
                TextField(appState.tr("检索书架…", "Filter books…"), text: $shelfSearchText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5))
                if !shelfSearchText.isEmpty {
                    Button {
                        shelfSearchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(FoliaHoverIconButtonStyle(accentColor: palette.accentColor, size: 18, cornerRadius: 9))
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 5.5)
            .frame(width: 170)
            .background(
                FoliaGlassPillSurface(
                    palette: palette,
                    isDark: isDark,
                    isActive: false,
                    isHovered: true,
                    cornerRadius: 8
                )
            )
        }
        .padding(.leading, 16 + leadingHeaderClearance)
        .padding(.trailing, 16)
        .frame(height: 52)
        .background(FoliaUnifiedHeaderBar(palette: palette, isDark: isDark, skinEnabled: appState.settings.themeSkinEnabled))
    }

    // MARK: - Shelf Section & Rows

    @ViewBuilder
    private func shelfSectionView(
        section: BookshelfSection,
        booksPerRow: Int,
        palette: FoliaThemePalette,
        isDark: Bool
    ) -> some View {
        let rowCount = (section.books.count + booksPerRow - 1) / booksPerRow

        VStack(alignment: .leading, spacing: 18) {
            // Section Shelf Category Label
            HStack(spacing: 8) {
                Image(systemName: section.icon)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(palette.accentColor)
                Text(section.title)
                    .font(.system(size: 14.5, weight: .semibold))
                    .foregroundStyle(.primary)
                Text(appState.tr("\(section.books.count) 本", "\(section.books.count)"))
                    .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 1.5)
                    .background(Color.primary.opacity(isDark ? 0.11 : 0.065), in: Capsule())
                Spacer()
            }
            .padding(.horizontal, 4)

            // Each horizontal row of books stands directly on its own continuous 3D physical shelf board
            LazyVStack(alignment: .leading, spacing: 28) {
                ForEach(0..<rowCount, id: \.self) { row in
                    let start = row * booksPerRow
                    let end = min(start + booksPerRow, section.books.count)
                    VStack(alignment: .leading, spacing: 0) {
                        HStack(alignment: .bottom, spacing: bookSpacing) {
                            ForEach(section.books[start..<end]) { doc in
                                let meta = cache.metadata(for: doc)
                                BookshelfBookTile(
                                    document: doc,
                                    meta: meta,
                                    cache: cache,
                                    paths: appState.libraryManager?.paths,
                                    width: bookWidth,
                                    height: bookHeight,
                                    isHovered: hoveredBookID == doc.id,
                                    palette: palette,
                                    isDark: isDark,
                                    isEnglish: appState.isEnglish,
                                    onOpen: {
                                        hoveredBookID = nil
                                        appState.selectDocument(doc, openInTab: true)
                                    },
                                    onOpenInSplit: {
                                        hoveredBookID = nil
                                        appState.isGalleryBrowseMode = false
                                        appState.openInSplitView(doc)
                                    },
                                    onToggleStar: {
                                        Task { await appState.toggleStar(doc) }
                                    },
                                    onMoveToTrash: {
                                        hoveredBookID = nil
                                        Task { await appState.moveDocumentsToTrash([doc.id]) }
                                    }
                                )
                                .overlay {
                                    // ZERO GeometryReaders during scroll — measure ONLY the single hovered tile!
                                    if hoveredBookID == doc.id {
                                        GeometryReader { itemGeo in
                                            Color.clear
                                                .onAppear {
                                                    hoveredBookRect = itemGeo.frame(in: .named("BookshelfCanvas"))
                                                }
                                                .onChange(of: itemGeo.frame(in: .named("BookshelfCanvas"))) { _, rect in
                                                    if hoveredBookID == doc.id {
                                                        hoveredBookRect = rect
                                                    }
                                                }
                                        }
                                        .allowsHitTesting(false)
                                    }
                                }
                                .onHover { hovering in
                                    handleBookHover(docID: doc.id, hovering: hovering)
                                }
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 18)
                        .zIndex(2)

                        // Realistic 3D Physical Bookshelf Plank directly underneath the book bottoms
                        PhysicalShelfPlank(palette: palette, isDark: isDark)
                            .offset(y: -4)
                            .zIndex(1)
                    }
                }
            }
        }
    }

    // MARK: - Backdrop & Empty State

    @ViewBuilder
    private func galleryWallBackdrop(palette: FoliaThemePalette, isDark: Bool) -> some View {
        ZStack {
            FoliaWindowAlignedSkinBackdrop(
                palette: palette,
                isDark: isDark,
                isEnabled: appState.settings.themeSkinEnabled,
                prominence: .full
            )
            if !appState.settings.themeSkinEnabled {
                RadialGradient(
                    colors: [
                        palette.accentColor.opacity(isDark ? 0.065 : 0.045),
                        Color.clear,
                    ],
                    center: .top,
                    startRadius: 20,
                    endRadius: 620
                )
            }
        }
        .ignoresSafeArea()
    }

    @ViewBuilder
    private func emptyBookshelfView(palette: FoliaThemePalette, isDark: Bool) -> some View {
        VStack(spacing: 16) {
            Image(systemName: "books.vertical")
                .font(.system(size: 46, weight: .ultraLight))
                .foregroundStyle(.tertiary)
            Text(
                shelfSearchText.isEmpty
                    ? appState.tr("书架暂无电子书", "No Books")
                    : appState.tr("无匹配书籍", "No Matches")
            )
            .font(FoliaType.displayTitle)
            .tracking(-0.25)
            .foregroundStyle(.primary)

            if shelfSearchText.isEmpty {
                HStack(spacing: 10) {
                    Button {
                        appState.promptImportFiles()
                    } label: {
                        Label(appState.tr("导入电子书", "Import E-Books"), systemImage: "book.closed")
                            .font(FoliaType.control)
                    }
                    .buttonStyle(FoliaHoverPillButtonStyle(accentColor: palette.accentColor, prominent: true))

                    Button {
                        appState.promptImportFolder()
                    } label: {
                        Label(appState.tr("导入文件夹", "Import Folder"), systemImage: "folder.badge.plus")
                            .font(FoliaType.control)
                    }
                    .buttonStyle(FoliaHoverPillButtonStyle(accentColor: palette.accentColor))
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Helpers

    private func handleBookHover(docID: String, hovering: Bool) {
        hoverClearTask?.cancel()
        if hovering {
            if hoveredBookID != docID {
                hoveredBookRect = nil
                hoveredBookID = docID
            }
        } else {
            hoverClearTask = Task {
                try? await Task.sleep(for: .milliseconds(75))
                guard !Task.isCancelled else { return }
                if hoveredBookID == docID {
                    hoveredBookID = nil
                    hoveredBookRect = nil
                }
            }
        }
    }

    private func computeSynopsisOrigin(
        bookRect: CGRect,
        canvasSize: CGSize,
        cardWidth: CGFloat,
        estimatedHeight: CGFloat
    ) -> CGPoint {
        let gap: CGFloat = 14
        let margin: CGFloat = 16
        let halfW = cardWidth / 2
        let halfH = estimatedHeight / 2

        let centerX: CGFloat
        if bookRect.maxX + gap + cardWidth <= canvasSize.width - margin {
            centerX = bookRect.maxX + gap + halfW
        } else if bookRect.minX - gap - cardWidth >= margin {
            centerX = bookRect.minX - gap - halfW
        } else {
            centerX = min(max(bookRect.midX, margin + halfW), canvasSize.width - margin - halfW)
        }

        let idealY = bookRect.midY
        let clampedY = min(
            max(idealY, margin + halfH),
            max(margin + halfH, canvasSize.height - margin - halfH)
        )
        return CGPoint(x: centerX, y: clampedY)
    }
}

// MARK: - Realistic 3D Architectural Bookshelf Plank (All 8 Themes)

private struct PhysicalShelfPlank: View {
    let palette: FoliaThemePalette
    let isDark: Bool

    private var shelfColors: (topBack: Color, topFront: Color, edgeTop: Color, edgeBottom: Color, specular: Color) {
        if isDark {
            switch palette.mode {
            case .crimson, .coral, .amber, .ochre:
                return (Color(hex: "#2F271E"), Color(hex: "#3E3428"), Color(hex: "#261F18"), Color(hex: "#17130E"), Color(hex: "#E6C79C").opacity(0.18))
            case .olive, .celadon, .teal:
                return (Color(hex: "#1D2A26"), Color(hex: "#283934"), Color(hex: "#182320"), Color(hex: "#101715"), Color.white.opacity(0.15))
            case .ink:
                return (Color(hex: "#252628"), Color(hex: "#323438"), Color(hex: "#1E1F21"), Color(hex: "#141517"), Color.white.opacity(0.14))
            default:
                return (Color(hex: "#212533"), Color(hex: "#2D3346"), Color(hex: "#1B1F2C"), Color(hex: "#12151F"), Color.white.opacity(0.16))
            }
        }
        switch palette.mode {
        case .ink:
            return (Color(hex: "#D5D4CE"), Color(hex: "#E2E1DC"), Color(hex: "#C6C5BF"), Color(hex: "#B2B1AB"), Color.white.opacity(0.65))
        case .crimson, .coral, .ochre:
            return (Color(hex: "#CFB99C"), Color(hex: "#E0CCB1"), Color(hex: "#BC9F7B"), Color(hex: "#9F835E"), Color.white.opacity(0.48))
        case .amber:
            return (Color(hex: "#C7A06D"), Color(hex: "#DAB786"), Color(hex: "#B08552"), Color(hex: "#936B3D"), Color.white.opacity(0.40))
        case .olive, .celadon, .teal:
            return (Color(hex: "#B9CBBF"), Color(hex: "#CDE0D4"), Color(hex: "#A2B8AA"), Color(hex: "#8BA394"), Color.white.opacity(0.52))
        case .sky, .cobalt, .indigo, .violet:
            return (Color(hex: "#C9D0DC"), Color(hex: "#DCE2EC"), Color(hex: "#B6BECC"), Color(hex: "#9DA6B6"), Color.white.opacity(0.58))
        case .multicolor:
            return (Color(hex: "#D7CFC2"), Color(hex: "#E8E1D5"), Color(hex: "#C7BDB0"), Color(hex: "#B0A698"), Color.white.opacity(0.62))
        }
    }

    var body: some View {
        let c = shelfColors

        VStack(spacing: 0) {
            // Angled horizontal top resting plane
            ShelfTopPlaneShape()
                .fill(
                    LinearGradient(
                        colors: [c.topBack, c.topFront],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .frame(height: 9)

            // Front architectural plank thickness fascia with specular lip
            ZStack {
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [c.edgeTop, c.edgeBottom],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                VStack(spacing: 0) {
                    Rectangle()
                        .fill(c.specular)
                        .frame(height: 1)
                    Spacer()
                    Rectangle()
                        .fill(Color.black.opacity(isDark ? 0.45 : 0.16))
                        .frame(height: 1)
                }
                .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
            }
            .frame(height: 12)

            // Soft ambient wall shadow beneath the shelf (GPU-friendly gradient instead of offscreen live blur shadow)
            LinearGradient(
                colors: [
                    Color.black.opacity(isDark ? 0.42 : 0.17),
                    Color.black.opacity(isDark ? 0.14 : 0.05),
                    Color.clear,
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: 14)
            .padding(.horizontal, 5)
        }
        .drawingGroup()
    }
}

private struct ShelfTopPlaneShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let inset: CGFloat = 10
        path.move(to: CGPoint(x: rect.minX + inset, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX - inset, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.closeSubpath()
        return path
    }
}

// MARK: - 3D Hardcover Book Tile (Real Cover OR Built-in Archival Hardcover)

private struct BookshelfBookTile: View {
    let document: Document
    let meta: BookShelfBookMeta?
    let cache: BookShelfAssetCache
    let paths: LibraryPaths?
    let width: CGFloat
    let height: CGFloat
    let isHovered: Bool
    let palette: FoliaThemePalette
    let isDark: Bool
    let isEnglish: Bool
    let onOpen: () -> Void
    let onOpenInSplit: () -> Void
    let onToggleStar: () -> Void
    let onMoveToTrash: () -> Void

    @State private var coverImage: NSImage?

    private var displayAuthor: String {
        let joined = document.authors.joined(separator: ", ").trimmingCharacters(in: .whitespacesAndNewlines)
        if !joined.isEmpty { return joined }
        let pkgJoined = (meta?.packageAuthors ?? []).joined(separator: ", ").trimmingCharacters(in: .whitespacesAndNewlines)
        return pkgJoined.isEmpty ? (isEnglish ? "Unknown Author" : "佚名") : pkgJoined
    }

    private var readingFraction: Double? {
        guard let progress = document.readingProgress else { return nil }
        if let chapterIdx = progress.chapterIndex, let total = meta?.chapterCount, total > 0 {
            let ratio = Double(chapterIdx + 1) / Double(total)
            return min(max(ratio, 0.04), 1.0)
        }
        if let scroll = progress.scrollOffset, scroll > 0.01 {
            return min(max(scroll, 0.04), 1.0)
        }
        return nil
    }

    var body: some View {
        Button(action: onOpen) {
            ZStack(alignment: .bottom) {
                // Zero-blur GPU-friendly RadialGradient contact shadow right where the book sits on the shelf
                Ellipse()
                    .fill(
                        RadialGradient(
                            colors: [
                                Color.black.opacity(isDark ? 0.58 : 0.28),
                                Color.black.opacity(isDark ? 0.24 : 0.10),
                                Color.clear,
                            ],
                            center: .center,
                            startRadius: 2,
                            endRadius: width * 0.48
                        )
                    )
                    .frame(width: width * 0.96, height: 14)
                    .offset(y: 5)

                // Book volume (Cover + subtle right-side stacked paper pages edge)
                ZStack(alignment: .trailing) {
                    // Subtle stacked ivory paper page block on the right fore-edge
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [Color(hex: "#EFECE3"), Color(hex: "#DCD6C8")],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .frame(width: width - 2, height: height - 4)
                        .offset(x: 3, y: 0.5)

                    // Front Book Cover
                    ZStack(alignment: .bottom) {
                        if let coverImage {
                            Image(nsImage: coverImage)
                                .resizable()
                                .aspectRatio(contentMode: .fill)
                                .frame(width: width, height: height)
                                .clipped()
                        } else {
                            DefaultHardcoverJacketView(
                                docID: document.id,
                                title: document.title,
                                author: displayAuthor,
                                formatBadge: document.fileFormat.badgeLabel,
                                isMonochrome: palette.isEInkMonochrome
                            )
                            .frame(width: width, height: height)
                        }

                        // Realistic left spine groove highlight & ambient bevel lighting
                        HStack(spacing: 0) {
                            LinearGradient(
                                colors: [
                                    Color.black.opacity(0.28),
                                    Color.white.opacity(0.24),
                                    Color.black.opacity(0.18),
                                    Color.clear,
                                ],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                            .frame(width: 12)
                            Spacer()
                        }

                        // Top-right subtle star badge if book is starred
                        if document.isStarred {
                            VStack {
                                HStack {
                                    Spacer()
                                    Image(systemName: "star.fill")
                                        .font(.system(size: 10, weight: .bold))
                                        .foregroundStyle(.yellow)
                                        .padding(5)
                                        .background(.ultraThinMaterial, in: Circle())
                                        .shadow(color: .black.opacity(0.25), radius: 3, y: 1)
                                }
                                Spacer()
                            }
                            .padding(6)
                        }

                        // Slim reading progress bar along bottom edge when reading has begun
                        if let frac = readingFraction {
                            GeometryReader { progGeo in
                                VStack {
                                    Spacer()
                                    ZStack(alignment: .leading) {
                                        Rectangle()
                                            .fill(Color.black.opacity(0.32))
                                            .frame(height: 3.5)
                                        Rectangle()
                                            .fill(palette.accentColor)
                                            .frame(width: progGeo.size.width * frac, height: 3.5)
                                    }
                                }
                            }
                        }
                    }
                    .frame(width: width, height: height)
                    .clipShape(
                        UnevenRoundedRectangle(
                            topLeadingRadius: 3,
                            bottomLeadingRadius: 3,
                            bottomTrailingRadius: 6,
                            topTrailingRadius: 6,
                            style: .continuous
                        )
                    )
                    .drawingGroup()
                    .overlay(
                        UnevenRoundedRectangle(
                            topLeadingRadius: 3,
                            bottomLeadingRadius: 3,
                            bottomTrailingRadius: 6,
                            topTrailingRadius: 6,
                            style: .continuous
                        )
                        .strokeBorder(
                            isHovered
                                ? palette.accentColor.opacity(0.85)
                                : Color.white.opacity(isDark ? 0.16 : 0.35),
                            lineWidth: isHovered ? 1.8 : 0.7
                        )
                    )
                    .shadow(
                        color: Color.black.opacity(isHovered ? (isDark ? 0.52 : 0.30) : (isDark ? 0.34 : 0.16)),
                        radius: isHovered ? 13 : 5,
                        x: 1.5,
                        y: isHovered ? 8 : 3.5
                    )
                }
                .offset(y: isHovered ? -8 : 0)
                .scaleEffect(isHovered ? 1.025 : 1.0, anchor: .bottom)
            }
            .frame(width: width + 4, height: height + 6, alignment: .bottom)
            .contentShape(Rectangle())
        }
        .buttonStyle(FoliaTactileButtonStyle(pressedScale: 0.98))
        .animation(FoliaMotion.momentum(), value: isHovered)
        .contextMenu {
            Button(isEnglish ? "Open Book" : "打开阅读", action: onOpen)
            Button(isEnglish ? "Open in Split View" : "在右侧分屏打开", action: onOpenInSplit)
            Divider()
            Button(
                document.isStarred
                    ? (isEnglish ? "Remove Star" : "取消星标")
                    : (isEnglish ? "Add Star" : "添加星标"),
                action: onToggleStar
            )
            Divider()
            Button(isEnglish ? "Move to Trash" : "移至废纸篓", role: .destructive, action: onMoveToTrash)
        }
        .task(id: meta?.hasCover == true ? paths?.rootURL.appendingPathComponent(document.sha256) : nil) {
            coverImage = nil
            guard meta?.hasCover == true, let paths else { return }
            let image = await cache.cover(for: document, paths: paths)
            if !Task.isCancelled { coverImage = image }
        }
        .onDisappear { coverImage = nil }
    }
}

// MARK: - Built-in Handcrafted Clothbound Hardcover (Shown When Book Has No Embedded Cover)

private struct DefaultHardcoverJacketView: View {
    let docID: String
    let title: String
    let author: String
    let formatBadge: String
    let isMonochrome: Bool

    private struct ClothPalette {
        let baseTop: Color
        let baseBottom: Color
        let ornament: Color
        let ink: Color
    }

    private static let archivalPalettes: [ClothPalette] = [
        ClothPalette(baseTop: Color(hex: "#283D5B"), baseBottom: Color(hex: "#19283D"), ornament: Color(hex: "#DEC18B"), ink: Color(hex: "#F8F3E6")),
        ClothPalette(baseTop: Color(hex: "#26493D"), baseBottom: Color(hex: "#173128"), ornament: Color(hex: "#D9C398"), ink: Color(hex: "#F6F2E8")),
        ClothPalette(baseTop: Color(hex: "#612934"), baseBottom: Color(hex: "#411922"), ornament: Color(hex: "#E6C792"), ink: Color(hex: "#FBF3E8")),
        ClothPalette(baseTop: Color(hex: "#7E472A"), baseBottom: Color(hex: "#582F1B"), ornament: Color(hex: "#ECD1A2"), ink: Color(hex: "#FDF5E9")),
        ClothPalette(baseTop: Color(hex: "#204A52"), baseBottom: Color(hex: "#143238"), ornament: Color(hex: "#D9C89E"), ink: Color(hex: "#F4F6F4")),
        ClothPalette(baseTop: Color(hex: "#3A3747"), baseBottom: Color(hex: "#24222E"), ornament: Color(hex: "#D6C5A3"), ink: Color(hex: "#F4F1EA")),
    ]

    private var cloth: ClothPalette {
        if isMonochrome {
            return ClothPalette(
                baseTop: Color(hex: "#323230"),
                baseBottom: Color(hex: "#1D1D1C"),
                ornament: Color(hex: "#C9C9C3"),
                ink: Color(hex: "#F5F5F0")
            )
        }
        var hash: UInt64 = 5381
        for byte in docID.utf8 {
            hash = ((hash << 5) &+ hash) &+ UInt64(byte)
        }
        return Self.archivalPalettes[Int(hash % UInt64(Self.archivalPalettes.count))]
    }

    var body: some View {
        let c = cloth

        ZStack {
            LinearGradient(
                colors: [c.baseTop, c.baseBottom],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            // Subtle fine archival bookbinding double-frame inlay
            RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                .strokeBorder(c.ornament.opacity(0.42), lineWidth: 0.85)
                .padding(.top, 9)
                .padding(.bottom, 9)
                .padding(.leading, 15)
                .padding(.trailing, 9)

            // Typography: Title + Author + Minimalist Format Stamp
            VStack(spacing: 8) {
                Image(systemName: "book.closed")
                    .font(.system(size: 11, weight: .light))
                    .foregroundStyle(c.ornament.opacity(0.75))
                    .padding(.top, 2)

                Spacer(minLength: 4)

                Text(title)
                    .font(.system(size: 13.5, weight: .semibold, design: .serif))
                    .foregroundStyle(c.ink)
                    .multilineTextAlignment(.center)
                    .lineLimit(4)
                    .minimumScaleFactor(0.78)
                    .lineSpacing(2)

                Rectangle()
                    .fill(c.ornament.opacity(0.55))
                    .frame(width: 24, height: 1)

                Text(author)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(c.ornament.opacity(0.92))
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .minimumScaleFactor(0.82)

                Spacer(minLength: 4)

                Text(formatBadge)
                    .font(.system(size: 8.5, weight: .semibold).monospaced())
                    .tracking(1.1)
                    .foregroundStyle(c.ornament.opacity(0.72))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .overlay(
                        Capsule().strokeBorder(c.ornament.opacity(0.35), lineWidth: 0.7)
                    )
            }
            .padding(.top, 14)
            .padding(.bottom, 13)
            .padding(.leading, 19)
            .padding(.trailing, 13)
        }
    }
}

// MARK: - Non-Blocking Liquid Glass Hover Synopsis Card

private struct BookSynopsisHoverCard: View {
    let document: Document
    let meta: BookShelfBookMeta?
    let categoryTitle: String
    let categoryIcon: String
    let palette: FoliaThemePalette
    let isDark: Bool
    let isEnglish: Bool

    private var authorLine: String {
        let joined = document.authors.joined(separator: ", ").trimmingCharacters(in: .whitespacesAndNewlines)
        if !joined.isEmpty { return joined }
        let pkg = (meta?.packageAuthors ?? []).joined(separator: ", ").trimmingCharacters(in: .whitespacesAndNewlines)
        return pkg.isEmpty ? (isEnglish ? "Unknown Author" : "佚名") : pkg
    }

    private var synopsisText: String {
        if let blurb = BookShelfAssetCache.cleanBlurbText(document.abstractText) ?? meta?.blurb, !blurb.isEmpty {
            return blurb
        }
        if let abs = document.abstractText?.trimmingCharacters(in: .whitespacesAndNewlines), !abs.isEmpty {
            return abs
        }
        return ""
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Title & Format Badge
            HStack(alignment: .top, spacing: 8) {
                Text(document.title)
                    .font(FoliaType.cardTitle)
                    .tracking(-0.15)
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                Spacer(minLength: 4)
                FormatBadge(format: document.fileFormat)
            }

            // Author + Year
            HStack(spacing: 6) {
                Text(authorLine)
                    .font(FoliaType.meta)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if let year = document.year {
                    Text("·")
                        .foregroundStyle(.tertiary)
                    Text(String(year))
                        .font(FoliaType.meta.monospacedDigit())
                        .foregroundStyle(.tertiary)
                }
            }

            // Category & Chapter Count Pills
            HStack(spacing: 6) {
                Label(categoryTitle, systemImage: categoryIcon)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(palette.secondaryAccentColor)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(palette.secondaryAccentColor.opacity(isDark ? 0.16 : 0.11), in: Capsule())

                if let count = meta?.chapterCount, count > 0 {
                    Text(isEnglish ? "\(count) ch." : "\(count) 章")
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.primary.opacity(isDark ? 0.10 : 0.06), in: Capsule())
                }
            }

            if !synopsisText.isEmpty {
                FoliaHairlineDivider(isDark: isDark)

                Text(synopsisText)
                    .font(.system(size: 12.5))
                    .foregroundStyle(.primary.opacity(0.88))
                    .lineSpacing(3.5)
                    .lineLimit(6)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .background {
            let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
            ZStack {
                shape.fill(.ultraThinMaterial)
                shape.fill(palette.resolvedCardColor(isDark: isDark).opacity(isDark ? 0.78 : 0.86))
                shape.fill(
                    LinearGradient(
                        colors: [Color.white.opacity(isDark ? 0.10 : 0.55), Color.clear],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
            }
        }
        .overlay(
            FoliaGlassSpecularBorder(
                cornerRadius: 14,
                isDark: isDark,
                isActive: false,
                accentColor: palette.accentColor,
                lineWidth: 1.0
            )
        )
        .shadow(color: .black.opacity(isDark ? 0.50 : 0.20), radius: 22, x: 0, y: 10)
    }
}
