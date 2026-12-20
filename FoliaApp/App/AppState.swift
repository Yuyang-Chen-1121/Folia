import AppKit
import FoliaCore
import FoliaLibrary
import FoliaMetadata
import FoliaReader
import FoliaStorage
import FoliaSync
import Foundation
import Observation
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

public typealias Document = FoliaCore.Document

public enum SidebarSelection: Hashable, Sendable {
    case smartView(String)
    case collection(String)
    case tag(String)
    case trash
}

public enum DocumentSortOption: String, CaseIterable, Identifiable, Sendable {
    case addedDesc
    case yearDesc
    case titleAsc
    case authorAsc

    public var id: String { rawValue }

    public func localizedTitle(english: Bool) -> String {
        switch self {
        case .addedDesc: return english ? "Recently Added" : "最近导入"
        case .yearDesc: return english ? "Publication Year" : "发表年份"
        case .titleAsc: return english ? "Title A–Z" : "标题 A-Z"
        case .authorAsc: return english ? "First Author" : "第一作者"
        }
    }
}

public struct JumpTarget: Equatable, Sendable {
    public let id: UUID
    public let documentID: String
    public let pageIndex: Int?
    public let lineNumber: Int?
    public let searchQuery: String?

    public init(documentID: String, pageIndex: Int? = nil, lineNumber: Int? = nil, searchQuery: String? = nil) {
        self.id = UUID()
        self.documentID = documentID
        self.pageIndex = pageIndex
        self.lineNumber = lineNumber
        self.searchQuery = searchQuery
    }
}

public struct BackgroundActivity: Identifiable, Hashable, Sendable {
    public let id: UUID
    public var title: String
    public var detail: String
    public var progress: Double? // nil = indeterminate

    public init(id: UUID = UUID(), title: String, detail: String = "", progress: Double? = nil) {
        self.id = id
        self.title = title
        self.detail = detail
        self.progress = progress
    }
}

@MainActor
@Observable
public final class AppState {
    public static let shared = AppState()
    public nonisolated static let settingsDefaultsKey = "com.folia.settings.v1"

    // Settings & Theme
    public var settings: FoliaSettings {
        didSet {
            if oldValue.language != settings.language {
                syncDefaultRenameTemplate(for: settings.language)
                MenuBarLocalizer.apply(isEnglish: settings.language.prefersEnglish)
            }
            schedulePersistSettings()
        }
    }

    public var systemIsDark: Bool = AppState.readSystemDarkMode()
    @ObservationIgnored private var themeObserver: NSObjectProtocol?
    @ObservationIgnored private var inspectorReloadTask: Task<Void, Never>?
    @ObservationIgnored private var progressSaveTask: Task<Void, Never>?
    @ObservationIgnored private var persistSettingsTask: Task<Void, Never>?
    @ObservationIgnored private var backgroundEnrichTask: Task<Void, Never>?
    @ObservationIgnored private var latestProgressByDoc: [String: ReadingProgress] = [:]

    // Navigation & Data
    public var sidebarSelection: SidebarSelection = .smartView("builtin.all")
    public var sortOption: DocumentSortOption = .addedDesc {
        didSet {
            if oldValue != sortOption {
                rebuildDocumentOrder()
            }
        }
    }
    public var listFilterText: String = "" {
        didSet {
            if oldValue != listFilterText {
                rebuildFilteredDocuments()
            }
        }
    }

    public var smartViews: [SmartView] = SmartView.builtinViews
    public var collections: [CollectionItem] = []
    public var documentCollectionsMap: [String: [CollectionItem]] = [:]
    public var tags: [TagItem] = []
    public var documents: [Document] = [] {
        didSet {
            rebuildDocumentOrder()
        }
    }
    @ObservationIgnored private var sortedDocuments: [Document] = []
    public private(set) var filteredDocuments: [Document] = []
    public var trashedCount: Int = 0

    // Workspace, Multi-Document Low-Memory Tabs, Multi-Selection & Split View
    public var selectedDocumentID: String?
    public var selectedDocumentIDs: Set<String> = []
    public var openTabIDs: [String] = []
    public var secondaryDocumentID: String?
    public var isSplitViewEnabled: Bool = false
    public var isGalleryBrowseMode: Bool = false
    public var isInspectorPresented: Bool = true
    public var columnVisibility: NavigationSplitViewVisibility = .all
    public var pendingJumpTarget: JumpTarget?
    /// Preserves each Markdown document's selected mode ("edit" / "split" / "preview") across split-view toggles.
    public var markdownViewModes: [String: String] = [:]

    public func markdownViewMode(for docID: String) -> String {
        markdownViewModes[docID] ?? "edit"
    }

    public func setMarkdownViewMode(_ mode: String, for docID: String) {
        if markdownViewModes[docID] != mode {
            markdownViewModes[docID] = mode
        }
    }

    // Selected document inspector caches
    public var selectedAnnotations: [AnnotationItem] = []
    public var selectedTags: [TagItem] = []
    public var selectedCollections: [CollectionItem] = []
    public var selectedOutgoingLinks: [(link: DocumentLink, target: Document)] = []
    public var selectedIncomingLinks: [(link: DocumentLink, source: Document)] = []

    // Modals & Overlays
    public var isCommandPalettePresented: Bool = false
    public var isGlobalSearchPresented: Bool = false
    public var isNewSmartViewPresented: Bool = false
    public var isNewCollectionPresented: Bool = false

    // Background Status & Feedback
    public var activities: [BackgroundActivity] = []
    public var toastMessage: String?
    public var toastIsError: Bool = false
    @ObservationIgnored private var toastTask: Task<Void, Never>?

    // Cloud Sync State (Zero-Config Auto-Detected Cloud Drives + Optional API Transport)
    public var detectedCloudDrives: [DetectedCloudDrive] = []
    public var googleAccountEmail: String?
    public var lastBackupDateString: String?
    public var remoteSnapshots: [RemoteDBSnapshot] = []
    public var isSyncing: Bool = false
    public var isSigningInGoogle: Bool = false
    @ObservationIgnored private var activeLoopbackServer: OAuthLoopbackServer?

    public var isCloudConnected: Bool {
        !settings.cloudBackupFolderPath.isEmpty || googleAccountEmail != nil
    }

    public var activeCloudDisplayName: String? {
        if !settings.cloudBackupFolderPath.isEmpty {
            if !settings.cloudBackupLabel.isEmpty { return settings.cloudBackupLabel }
            return URL(fileURLWithPath: settings.cloudBackupFolderPath).deletingLastPathComponent().lastPathComponent
        }
        return googleAccountEmail
    }

    public var resolvedGoogleCredentials: (clientID: String, clientSecret: String) {
        let bundledID = (Bundle.main.object(forInfoDictionaryKey: "FoliaGoogleClientID") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let bundledSecret = (Bundle.main.object(forInfoDictionaryKey: "FoliaGoogleClientSecret") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !bundledID.isEmpty {
            return (bundledID, bundledSecret)
        }
        return (
            settings.googleClientID.trimmingCharacters(in: .whitespacesAndNewlines),
            settings.googleClientSecret.trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }

    // Core Engine
    public private(set) var libraryManager: LibraryManager?
    @ObservationIgnored private let citationFormatter = CitationFormatter()
    @ObservationIgnored private var autoBackupTask: Task<Void, Never>?

    public var selectedDocument: Document? {
        guard let id = selectedDocumentID else { return nil }
        return documents.first(where: { $0.id == id }) ?? cachedExtraDocuments[id]
    }

    public var secondaryDocument: Document? {
        guard let id = secondaryDocumentID else { return nil }
        return documents.first(where: { $0.id == id }) ?? cachedExtraDocuments[id]
    }

    public var openTabDocuments: [Document] {
        openTabIDs.compactMap { id in
            documents.first(where: { $0.id == id }) ?? cachedExtraDocuments[id]
        }
    }

    public var isViewingTrash: Bool {
        sidebarSelection == .trash
    }

    public var isViewingGallery: Bool {
        sidebarSelection == .smartView("builtin.gallery")
    }

    @ObservationIgnored private var cachedExtraDocuments: [String: Document] = [:]

    private func rebuildDocumentOrder() {
        sortedDocuments = sortDocuments(documents)
        rebuildFilteredDocuments()
    }

    private func rebuildFilteredDocuments() {
        let needle = listFilterText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else {
            filteredDocuments = sortedDocuments
            return
        }
        filteredDocuments = sortedDocuments.filter { doc in
            doc.title.localizedCaseInsensitiveContains(needle)
                || doc.authors.joined(separator: " ").localizedCaseInsensitiveContains(needle)
                || (doc.venue?.localizedCaseInsensitiveContains(needle) ?? false)
                || doc.citeKey.localizedCaseInsensitiveContains(needle)
        }
    }

    public var isEnglish: Bool {
        settings.language.prefersEnglish
    }

    public func tr(_ zh: String, _ en: String) -> String {
        isEnglish ? en : zh
    }

    public var theme: FoliaThemePalette {
        FoliaThemePalette.palette(for: settings.themeMode)
    }

    public var resolvedColorScheme: ColorScheme {
        theme.resolvedColorScheme(systemIsDark: systemIsDark)
    }

    public var colorScheme: ColorScheme? {
        resolvedColorScheme
    }

    public init() {
        self.settings = Self.loadSettings()
        if let tokens = try? MacOSKeychainStore().loadTokens() {
            self.googleAccountEmail = tokens.accountEmail ?? "Google Drive"
        }
        observeSystemAppearance()
    }

    private func observeSystemAppearance() {
        themeObserver = DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name("AppleInterfaceThemeChangedNotification"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.systemIsDark = Self.readSystemDarkMode()
                self?.refreshAppIcon()
            }
        }
    }

    private static func readSystemDarkMode() -> Bool {
        UserDefaults.standard.string(forKey: "AppleInterfaceStyle")?.lowercased() == "dark"
    }

    private func syncDefaultRenameTemplate(for lang: AppLanguage) {
        let current = settings.renameTemplate.trimmingCharacters(in: .whitespacesAndNewlines)
        if lang == .en && current == RenameTemplateEngine.defaultTemplate {
            settings.renameTemplate = RenameTemplateEngine.defaultEnglishTemplate
        } else if lang == .zhHans && current == RenameTemplateEngine.defaultEnglishTemplate {
            settings.renameTemplate = RenameTemplateEngine.defaultTemplate
        }
    }

    public func refreshAppIcon() {
        // Leave applicationIconImage as nil so macOS natively renders the compiled
        // Light/Dark Liquid Glass AppIcon.iconstack from Assets.car without flashing on launch/quit.
        if NSApplication.shared.applicationIconImage != nil {
            NSApplication.shared.applicationIconImage = nil
        }
    }

    public func showAboutPanel() {
        let icon = NSImage(named: "FoliaBrandIcon") ?? NSApplication.shared.applicationIconImage
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "3"
        var options: [NSApplication.AboutPanelOptionKey: Any] = [
            .applicationName: "Folia",
            .applicationVersion: version,
            .version: build,
            .credits: NSAttributedString(
                string: tr("极致轻量的 macOS 原生文献与文档管理软件", "Lightweight native macOS literature & document manager"),
                attributes: [
                    .font: NSFont.systemFont(ofSize: 11),
                    .foregroundColor: NSColor.secondaryLabelColor,
                ]
            ),
        ]
        if let icon {
            options[.applicationIcon] = icon
        }
        NSApplication.shared.orderFrontStandardAboutPanel(options: options)
    }

    // MARK: - Lifecycle

    public func bootstrap() async {
        refreshAppIcon()
        MenuBarLocalizer.apply(isEnglish: isEnglish)
        refreshDetectedCloudDrives()
        await openLibrary(at: settings.libraryURL)
        await consumeSharedInbox()
        configureAutoBackupTimer()
    }

    public func openLibrary(at url: URL) async {
        if let existing = libraryManager {
            await existing.close()
        }
        do {
            let manager = try await LibraryManager(rootURL: url)
            self.libraryManager = manager
            if settings.libraryPath != url.path {
                settings.libraryPath = url.path
            }
            self.lastBackupDateString = try? await manager.repository.getSyncValue(for: "last_backup_at")
            await reloadAll()
        } catch {
            showToast("打开文献库失败：\(error.localizedDescription)", isError: true)
        }
    }

    public func reloadAll() async {
        guard let manager = libraryManager else { return }
        do {
            smartViews = try await manager.repository.fetchSmartViews().filter { $0.id != "builtin.unread" }
            if sidebarSelection == .smartView("builtin.unread") {
                sidebarSelection = .smartView("builtin.all")
            }
            collections = try await manager.repository.fetchCollections()
            documentCollectionsMap = (try? await manager.repository.fetchCollectionMapForAllDocuments()) ?? [:]
            tags = try await manager.repository.fetchTags()
            trashedCount = (try? await manager.repository.trashedDocumentCount()) ?? 0
            await reloadDocumentList()
            await reloadInspectorData()
        } catch {
            showToast("加载数据失败：\(error.localizedDescription)", isError: true)
        }
    }

    public func reloadDocumentList() async {
        guard let manager = libraryManager else { return }
        do {
            switch sidebarSelection {
            case let .smartView(viewID):
                if let view = smartViews.first(where: { $0.id == viewID }) {
                    documents = try await manager.repository.evaluateSmartView(view)
                } else {
                    documents = try await manager.repository.fetchAllDocuments()
                }
            case let .collection(colID):
                documents = try await manager.repository.fetchDocuments(inCollection: colID, includeDescendants: true)
            case let .tag(tagPath):
                documents = try await manager.repository.fetchDocuments(withTagPrefix: tagPath)
            case .trash:
                documents = try await manager.repository.fetchTrashedDocuments()
            }
            trashedCount = (try? await manager.repository.trashedDocumentCount()) ?? trashedCount

            // Keep cached metadata fresh for all currently open tabs
            for doc in documents where openTabIDs.contains(doc.id) {
                cachedExtraDocuments[doc.id] = doc
            }
            if let selectedID = selectedDocumentID,
               !documents.contains(where: { $0.id == selectedID }),
               let extra = try await manager.repository.fetchDocument(id: selectedID) {
                cachedExtraDocuments[selectedID] = extra
            }
        } catch {
            showToast("刷新文档列表失败：\(error.localizedDescription)", isError: true)
        }
    }

    public func selectDocument(_ doc: Document?, openInTab: Bool = true) {
        if let doc {
            isGalleryBrowseMode = false
            cachedExtraDocuments[doc.id] = doc
            if openInTab && !doc.isTrashed && !openTabIDs.contains(doc.id) {
                openTabIDs.append(doc.id)
            }
            if selectedDocumentIDs != [doc.id] {
                selectedDocumentIDs = [doc.id]
            }
            if doc.isCloudOnly {
                Task { await downloadOnDemandAndOpen(doc) }
            }
        } else if !selectedDocumentIDs.isEmpty {
            selectedDocumentIDs = []
        }

        guard selectedDocumentID != doc?.id else { return }
        selectedDocumentID = doc?.id
        scheduleInspectorReload(after: .milliseconds(65))
    }

    private func scheduleInspectorReload(after delay: Duration = .zero) {
        inspectorReloadTask?.cancel()
        inspectorReloadTask = Task {
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard !Task.isCancelled else { return }
            await reloadInspectorData()
        }
    }

    /// Handles single-click, Cmd+Click toggle multi-select, and Shift+Click range selection.
    public func handleDocumentClick(_ doc: Document, isCommandPressed: Bool, isShiftPressed: Bool) {
        if isCommandPressed {
            if selectedDocumentIDs.contains(doc.id) {
                selectedDocumentIDs.remove(doc.id)
                if selectedDocumentID == doc.id {
                    if let fallbackID = selectedDocumentIDs.first,
                       let fallbackDoc = filteredDocuments.first(where: { $0.id == fallbackID }) {
                        selectedDocumentID = fallbackDoc.id
                        scheduleInspectorReload()
                    }
                }
            } else {
                selectedDocumentIDs.insert(doc.id)
                cachedExtraDocuments[doc.id] = doc
                if selectedDocumentID == nil && !doc.isTrashed {
                    if !openTabIDs.contains(doc.id) { openTabIDs.append(doc.id) }
                    selectedDocumentID = doc.id
                    scheduleInspectorReload()
                }
            }
            return
        }

        if isShiftPressed,
           let anchorID = selectedDocumentID,
           let startIdx = filteredDocuments.firstIndex(where: { $0.id == anchorID }),
           let endIdx = filteredDocuments.firstIndex(where: { $0.id == doc.id }) {
            let low = min(startIdx, endIdx)
            let high = max(startIdx, endIdx)
            selectedDocumentIDs = Set(filteredDocuments[low...high].map(\.id))
            return
        }

        selectedDocumentIDs = [doc.id]
        selectDocument(doc, openInTab: !doc.isTrashed)
    }

    public func closeTab(_ docID: String) {
        guard let idx = openTabIDs.firstIndex(of: docID) else { return }
        openTabIDs.remove(at: idx)
        PDFDocumentCache.shared.removeAll(forDocumentID: docID)
        if secondaryDocumentID == docID {
            secondaryDocumentID = nil
        }
        if selectedDocumentID == docID {
            if !openTabIDs.isEmpty {
                let nextIdx = min(idx, openTabIDs.count - 1)
                let nextID = openTabIDs[nextIdx]
                let nextDoc = documents.first(where: { $0.id == nextID }) ?? cachedExtraDocuments[nextID]
                selectedDocumentID = nextID
                selectedDocumentIDs = [nextID]
                if let nextDoc { cachedExtraDocuments[nextID] = nextDoc }
            } else {
                selectedDocumentID = nil
                selectedDocumentIDs = []
                if isViewingGallery {
                    isGalleryBrowseMode = true
                }
            }
            scheduleInspectorReload()
        }
    }

    public func closeOtherTabs(keeping docID: String) {
        let removed = openTabIDs.filter { $0 != docID }
        for id in removed {
            PDFDocumentCache.shared.removeAll(forDocumentID: id)
        }
        openTabIDs = openTabIDs.contains(docID) ? [docID] : []
        if selectedDocumentID != docID, let doc = documents.first(where: { $0.id == docID }) ?? cachedExtraDocuments[docID] {
            selectDocument(doc)
        }
    }

    public func closeAllTabs() {
        for id in openTabIDs {
            PDFDocumentCache.shared.removeAll(forDocumentID: id)
        }
        openTabIDs = []
        selectedDocumentID = nil
        secondaryDocumentID = nil
        isSplitViewEnabled = false
        selectedDocumentIDs = []
        if isViewingGallery {
            isGalleryBrowseMode = true
        }
        scheduleInspectorReload()
    }

    public func fetchAllLibraryDocuments() async -> [Document] {
        guard let manager = libraryManager else { return documents }
        return (try? await manager.repository.fetchAllDocuments()) ?? documents
    }

    public func openInSplitView(_ doc: Document, jumpPage: Int? = nil, lineNumber: Int? = nil) {
        isGalleryBrowseMode = false
        cachedExtraDocuments[doc.id] = doc
        if !doc.isTrashed && !openTabIDs.contains(doc.id) {
            openTabIDs.append(doc.id)
        }
        if selectedDocumentID == nil {
            selectedDocumentID = doc.id
            selectedDocumentIDs = [doc.id]
        } else {
            // Always honor explicit "Open in Split View" even when invoked on the currently active tab
            secondaryDocumentID = doc.id
            isSplitViewEnabled = true
        }
        if jumpPage != nil || lineNumber != nil {
            pendingJumpTarget = JumpTarget(documentID: doc.id, pageIndex: jumpPage, lineNumber: lineNumber)
        }
        if doc.isCloudOnly {
            Task { await downloadOnDemandAndOpen(doc) }
        }
    }

    public func openReference(targetKey: String, anchorPage: Int?) async {
        guard let manager = libraryManager else { return }
        var target: Document? = try? await manager.repository.fetchDocument(id: targetKey)
        if target == nil {
            target = try? await manager.repository.fetchDocument(citeKey: targetKey)
        }
        guard let resolved = target else {
            showToast("未找到引用文献：\(targetKey)", isError: true)
            return
        }
        let zeroBasedPage = anchorPage.map { max(0, $0 - 1) }
        openInSplitView(resolved, jumpPage: zeroBasedPage)
    }

    public func openSearchResult(_ result: SearchResult, query: String) async {
        guard let manager = libraryManager,
              let doc = try? await manager.repository.fetchDocument(id: result.documentID)
        else { return }

        isGalleryBrowseMode = false
        cachedExtraDocuments[doc.id] = doc
        if !doc.isTrashed && !openTabIDs.contains(doc.id) {
            openTabIDs.append(doc.id)
        }
        selectedDocumentID = doc.id
        selectedDocumentIDs = [doc.id]
        let pageIdx = (doc.fileFormat == .pdf || doc.fileFormat.isEbook) ? result.location.map { max(0, $0 - 1) } : nil
        let lineNum = doc.fileFormat.isEditableText ? result.location : nil
        pendingJumpTarget = JumpTarget(documentID: doc.id, pageIndex: pageIdx, lineNumber: lineNum, searchQuery: query)
        await reloadInspectorData()
    }

    public func reloadInspectorData() async {
        guard let manager = libraryManager, let docID = selectedDocumentID else {
            selectedAnnotations = []
            selectedTags = []
            selectedCollections = []
            selectedOutgoingLinks = []
            selectedIncomingLinks = []
            return
        }
        do {
            async let annsTask = manager.repository.fetchAnnotations(forDocument: docID)
            async let colsTask = manager.repository.fetchCollections(forDocument: docID)
            async let linksTask = manager.repository.fetchLinks(forDocument: docID)

            let (anns, cols, links) = try await (annsTask, colsTask, linksTask)
            guard selectedDocumentID == docID else { return }

            selectedAnnotations = anns
            selectedCollections = cols

            var outResolved: [(DocumentLink, Document)] = []
            for l in links.outgoing {
                if let target = try await manager.repository.fetchDocument(id: l.targetDocID) {
                    outResolved.append((l, target))
                }
            }
            var inResolved: [(DocumentLink, Document)] = []
            for l in links.incoming {
                if let source = try await manager.repository.fetchDocument(id: l.sourceDocID) {
                    inResolved.append((l, source))
                }
            }
            guard selectedDocumentID == docID else { return }
            selectedOutgoingLinks = outResolved
            selectedIncomingLinks = inResolved
        } catch {
            // Non-fatal inspector refresh error
        }
    }

    // MARK: - Import, Notes & File Operations

    public func promptImportFiles() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = tr("导入", "Import")
        if panel.runModal() == .OK {
            Task { await importFiles(panel.urls) }
        }
    }

    public func promptImportFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = tr("导入文件夹", "Import Folder")
        if panel.runModal() == .OK {
            Task { await importFiles(panel.urls) }
        }
    }

    public func handleFileDrop(_ providers: [NSItemProvider]) -> Bool {
        let validProviders = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        guard !validProviders.isEmpty else { return false }

        Task { @MainActor in
            var droppedURLs: [URL] = []
            for provider in validProviders {
                if let url = await Self.resolveDroppedFileURL(from: provider) {
                    droppedURLs.append(url)
                }
            }
            if !droppedURLs.isEmpty {
                await importFiles(droppedURLs)
            }
        }
        return true
    }

    private static func resolveDroppedFileURL(from provider: NSItemProvider) async -> URL? {
        // 1. Prefer NSURL loadObject which properly resolves macOS Finder file-reference URLs (file:///.file/id=...)
        let objectURL: URL? = await withCheckedContinuation { continuation in
            _ = provider.loadObject(ofClass: NSURL.self) { item, _ in
                if let nsURL = item as? NSURL {
                    let resolved = (nsURL.filePathURL ?? (nsURL as URL)).standardizedFileURL
                    continuation.resume(returning: resolved)
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
        if let objectURL, objectURL.isFileURL {
            return objectURL
        }

        // 2. Fallback to raw file-url item loading with explicit filePathURL resolution
        return await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                var rawURL: URL?
                if let url = item as? URL {
                    rawURL = url
                } else if let data = item as? Data {
                    rawURL = URL(dataRepresentation: data, relativeTo: nil)
                        ?? String(data: data, encoding: .utf8).flatMap(URL.init(string:))
                } else if let str = item as? String {
                    rawURL = URL(string: str)
                }
                if let rawURL {
                    let resolved = ((rawURL as NSURL).filePathURL ?? rawURL).standardizedFileURL
                    continuation.resume(returning: resolved)
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    public func importFiles(_ urls: [URL]) async {
        guard let manager = libraryManager, !urls.isEmpty else { return }
        let activityID = beginActivity(
            title: tr("正在导入文档", "Importing Documents"),
            detail: tr("扫描文件与建立索引…", "Scanning files & indexing…")
        )
        defer { endActivity(activityID) }

        let targetCollectionID: String?
        if case let .collection(cid) = sidebarSelection {
            targetCollectionID = cid
        } else {
            targetCollectionID = nil
        }

        // Fast local import first (never blocks on remote metadata API timeouts)
        let outcomes = await manager.importURLs(
            urls,
            autoEnrichMetadata: false,
            renameTemplate: nil,
            collectionID: targetCollectionID
        )

        var importedDocs: [Document] = []
        var duplicates: [String] = []
        var failedCount = 0

        for outcome in outcomes {
            switch outcome {
            case let .imported(doc):
                importedDocs.append(doc)
            case let .duplicate(_, existing):
                duplicates.append(existing.title)
            case .unsupported:
                break
            case .failed:
                failedCount += 1
            }
        }

        await reloadAll()
        if let first = importedDocs.first {
            selectDocument(first)
        }

        // Enrich metadata quietly in background for imported PDFs/ebooks
        let docsToEnrich = importedDocs.filter { $0.fileFormat == .pdf || $0.fileFormat.isEbook }
        if !docsToEnrich.isEmpty {
            let renameTemplate = settings.autoRenameOnMetadataUpdate ? settings.renameTemplate : nil
            scheduleBackgroundEnrichment(docsToEnrich, renameTemplate: renameTemplate)
        }

        if outcomes.isEmpty {
            showToast(
                tr("未找到可导入的文档（支持 PDF、Markdown、TXT、EPUB、MOBI）",
                   "No supported documents found (PDF, Markdown, TXT, EPUB, MOBI)"),
                isError: true
            )
        } else if !duplicates.isEmpty && importedDocs.isEmpty {
            showToast(
                tr("检测到重复文件已拦截：\(duplicates.prefix(2).joined(separator: "、"))",
                   "Duplicate blocked: \(duplicates.prefix(2).joined(separator: ", "))"),
                isError: true
            )
        } else if !duplicates.isEmpty {
            showToast(tr("成功导入 \(importedDocs.count) 篇，拦截重复 \(duplicates.count) 篇",
                         "Imported \(importedDocs.count), skipped \(duplicates.count) duplicates"))
        } else if failedCount > 0 {
            showToast(tr("导入 \(importedDocs.count) 篇，失败 \(failedCount) 篇",
                         "Imported \(importedDocs.count), failed \(failedCount)"), isError: true)
        } else if !importedDocs.isEmpty {
            showToast(tr("已导入 \(importedDocs.count) 篇文档", "Imported \(importedDocs.count) document(s)"))
        }
    }

    public func createNewMarkdownNote(linkedTo target: Document? = nil) async {
        guard let manager = libraryManager else { return }
        let title = target.map { tr("笔记 - \($0.shortTitle)", "Note - \($0.shortTitle)") }
            ?? tr("新建笔记 \(Self.shortTimestamp())", "New Note \(Self.shortTimestamp())")
        do {
            let note = try await manager.createMarkdownNote(title: title, linkedTo: target)
            await reloadAll()
            if let target {
                selectedDocumentID = target.id
                secondaryDocumentID = note.id
                isSplitViewEnabled = true
                cachedExtraDocuments[note.id] = note
            } else {
                selectDocument(note)
            }
            await reloadInspectorData()
        } catch {
            showToast("创建笔记失败：\(error.localizedDescription)", isError: true)
        }
    }

    public func saveTextContent(_ content: String, for doc: Document, encoding: DetectedTextEncoding = .utf8) async {
        guard let manager = libraryManager else { return }
        do {
            let updated = try await manager.saveTextDocument(doc, content: content, encoding: encoding)
            cachedExtraDocuments[updated.id] = updated
            if let idx = documents.firstIndex(where: { $0.id == updated.id }) {
                documents[idx] = updated
            }
            await reloadInspectorData()
        } catch {
            showToast("保存失败：\(error.localizedDescription)", isError: true)
        }
    }

    public func updateDocumentMetadata(_ doc: Document, applyAutoRename: Bool = false) async {
        guard let manager = libraryManager else { return }
        do {
            var updated = doc
            updated.updatedAt = Date()
            try await manager.repository.upsertDocument(updated)
            if applyAutoRename || (settings.autoRenameOnMetadataUpdate && updated.fileFormat != .markdown) {
                updated = try await manager.renamePhysicalFile(for: updated, template: settings.renameTemplate)
            }
            cachedExtraDocuments[updated.id] = updated
            await reloadAll()
        } catch {
            showToast("更新元数据失败：\(error.localizedDescription)", isError: true)
        }
    }

    public func enrichMetadataNow(for doc: Document) async {
        guard let manager = libraryManager else { return }
        let actID = beginActivity(title: "抓取元数据", detail: doc.title)
        defer { endActivity(actID) }

        let template = settings.autoRenameOnMetadataUpdate ? settings.renameTemplate : nil
        if let enriched = await manager.enrichDocumentMetadata(doc, renameTemplate: template) {
            cachedExtraDocuments[enriched.id] = enriched
            await reloadAll()
            showToast("已完成元数据补全")
        } else {
            showToast("未能在线匹配到更多元数据", isError: true)
        }
    }

    public func toggleStar(_ doc: Document) async {
        guard let manager = libraryManager else { return }
        var updated = doc
        updated.isStarred.toggle()
        updated.updatedAt = Date()

        // Instant optimistic UI update (zero stutter on star click!)
        if let idx = documents.firstIndex(where: { $0.id == doc.id }) {
            documents[idx] = updated
        }
        cachedExtraDocuments[updated.id] = updated

        do {
            try await manager.repository.upsertDocument(updated)
            if case let .smartView(viewID) = sidebarSelection, viewID != "builtin.all" && viewID != "builtin.recent" {
                await reloadDocumentList()
            }
        } catch {
            showToast(tr("更新星标失败：\(error.localizedDescription)", "Failed to update star: \(error.localizedDescription)"), isError: true)
        }
    }

    public func renameDocument(_ doc: Document, newTitle: String) async {
        guard let manager = libraryManager else { return }
        let trimmed = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        do {
            let renamed = try await manager.renameDocument(doc, newTitle: trimmed)
            PDFDocumentCache.shared.removeAll(forDocumentID: doc.id)
            cachedExtraDocuments[renamed.id] = renamed
            if let idx = documents.firstIndex(where: { $0.id == renamed.id }) {
                documents[idx] = renamed
            }
            await reloadInspectorData()
            showToast(tr("已重命名为「\(renamed.title)」", "Renamed to \"\(renamed.title)\""))
        } catch {
            showToast(tr("重命名失败：\(error.localizedDescription)", "Rename failed: \(error.localizedDescription)"), isError: true)
        }
    }

    public func deleteDocument(_ doc: Document) async {
        await moveDocumentsToTrash([doc.id])
    }

    public func moveDocumentsToTrash(_ docIDs: [String]) async {
        guard let manager = libraryManager, !docIDs.isEmpty else { return }
        var trashedCountNow = 0
        for id in docIDs {
            do {
                try await manager.moveDocumentToTrash(id: id)
                trashedCountNow += 1
                PDFDocumentCache.shared.removeAll(forDocumentID: id)
                openTabIDs.removeAll { $0 == id }
                selectedDocumentIDs.remove(id)
                if selectedDocumentID == id {
                    selectedDocumentID = openTabIDs.last
                }
                if secondaryDocumentID == id {
                    secondaryDocumentID = nil
                }
            } catch {
                showToast(tr("移至废纸篓失败：\(error.localizedDescription)", "Move to Trash failed: \(error.localizedDescription)"), isError: true)
            }
        }
        await reloadAll()
        if trashedCountNow > 0 {
            showToast(
                trashedCountNow == 1
                    ? tr("已移至废纸篓，可在左侧废纸篓放回原位置", "Moved to Trash — restore anytime from Trash")
                    : tr("已将 \(trashedCountNow) 篇文档移至废纸篓", "Moved \(trashedCountNow) documents to Trash")
            )
        }
    }

    public func restoreDocumentsFromTrash(_ docIDs: [String]) async {
        guard let manager = libraryManager, !docIDs.isEmpty else { return }
        var restored = 0
        for id in docIDs {
            if let doc = try? await manager.restoreDocumentFromTrash(id: id) {
                cachedExtraDocuments[doc.id] = doc
                restored += 1
            }
        }
        selectedDocumentIDs.subtract(docIDs)
        await reloadAll()
        if restored > 0 {
            showToast(
                restored == 1
                    ? tr("已放回原位置与原分组", "Restored to original location & groups")
                    : tr("已放回 \(restored) 篇文档至原位置", "Restored \(restored) documents")
            )
        }
    }

    public func permanentlyDeleteDocuments(_ docIDs: [String]) async {
        guard let manager = libraryManager, !docIDs.isEmpty else { return }
        for id in docIDs {
            try? await manager.permanentlyDeleteDocument(id: id)
            PDFDocumentCache.shared.removeAll(forDocumentID: id)
            cachedExtraDocuments.removeValue(forKey: id)
            openTabIDs.removeAll { $0 == id }
            selectedDocumentIDs.remove(id)
            if selectedDocumentID == id { selectedDocumentID = openTabIDs.last }
        }
        await reloadAll()
        showToast(tr("已永久删除", "Deleted permanently"))
    }

    public func emptyTrash() async {
        guard let manager = libraryManager else { return }
        do {
            try await manager.emptyTrash()
            selectedDocumentIDs.removeAll()
            if isViewingTrash { selectedDocumentID = nil }
            await reloadAll()
            showToast(tr("废纸篓已清空", "Trash emptied"))
        } catch {
            showToast(tr("清空废纸篓失败：\(error.localizedDescription)", "Failed to empty Trash: \(error.localizedDescription)"), isError: true)
        }
    }

    public func revealInFinder(_ doc: Document) {
        guard let manager = libraryManager else { return }
        let url = manager.paths.resolveRelativePath(doc.fileRelPath)
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    // MARK: - Citations

    public func copyCitation(for doc: Document, style: CitationStyle) {
        let formatted = citationFormatter.format(doc, style: style)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(formatted, forType: .string)
        showToast(tr("已复制 \(style.rawValue) 引用格式", "Copied \(style.rawValue) citation"))
    }

    // MARK: - Unified Groups & Color Tags, Smart Views & Annotations

    public func createCollection(name: String, parentID: String? = nil, colorHex: String = "#007AFF") async {
        guard let manager = libraryManager else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let item = CollectionItem(parentID: parentID, name: trimmed, colorHex: colorHex)
        do {
            try await manager.repository.upsertCollection(item)
            await reloadAll()
        } catch {
            showToast(tr("创建分组失败：\(error.localizedDescription)", "Create group failed: \(error.localizedDescription)"), isError: true)
        }
    }

    public func createNestedGroupPath(_ rawPath: String, colorHex: String = "#007AFF", assignToDocID: String? = nil) async {
        guard let manager = libraryManager else { return }
        do {
            if let leaf = try await manager.findOrCreateNestedGroup(path: rawPath, colorHex: colorHex) {
                if let docID = assignToDocID {
                    if let updated = try await manager.assignDocument(docID, toGroup: leaf.id) {
                        PDFDocumentCache.shared.removeAll(forDocumentID: docID)
                        cachedExtraDocuments[updated.id] = updated
                    }
                }
                await reloadAll()
            }
        } catch {
            showToast(tr("创建分组失败：\(error.localizedDescription)", "Failed to create group: \(error.localizedDescription)"), isError: true)
        }
    }

    public func renameCollection(_ collection: CollectionItem, newName: String) async {
        guard let manager = libraryManager else { return }
        var copy = collection
        copy.name = newName
        try? await manager.repository.upsertCollection(copy)
        await reloadAll()
    }

    public func updateCollectionColor(_ collection: CollectionItem, colorHex: String) async {
        guard let manager = libraryManager else { return }
        var copy = collection
        copy.colorHex = colorHex
        try? await manager.repository.upsertCollection(copy)
        await reloadAll()
    }

    public func deleteCollection(id: String) async {
        guard let manager = libraryManager else { return }
        try? await manager.repository.deleteCollection(id: id)
        if case let .collection(active) = sidebarSelection, active == id {
            sidebarSelection = .smartView("builtin.all")
        }
        await reloadAll()
    }

    public func addDocument(_ docID: String, toCollection collectionID: String) async {
        guard let manager = libraryManager else { return }
        if let updated = try? await manager.assignDocument(docID, toGroup: collectionID) {
            PDFDocumentCache.shared.removeAll(forDocumentID: docID)
            cachedExtraDocuments[updated.id] = updated
        }
        await reloadAll()
    }

    public func removeDocument(_ docID: String, fromCollection collectionID: String) async {
        guard let manager = libraryManager else { return }
        if let updated = try? await manager.removeDocument(docID, fromGroup: collectionID) {
            PDFDocumentCache.shared.removeAll(forDocumentID: docID)
            cachedExtraDocuments[updated.id] = updated
        }
        await reloadAll()
    }

    public func assignTag(_ rawPath: String, colorHex: String, toDocument docID: String) async {
        guard let manager = libraryManager else { return }
        let normalized = TagItem.normalize(rawPath)
        guard !normalized.isEmpty else { return }
        _ = try? await manager.repository.assignTag(normalized, colorHex: colorHex, toDocument: docID)
        await reloadAll()
    }

    public func removeTag(_ tagID: String, fromDocument docID: String) async {
        guard let manager = libraryManager else { return }
        try? await manager.repository.removeTag(tagID: tagID, fromDocument: docID)
        await reloadAll()
    }

    public func updateTagColor(_ tag: TagItem, colorHex: String) async {
        guard let manager = libraryManager else { return }
        var copy = tag
        copy.colorHex = colorHex
        _ = try? await manager.repository.upsertTag(copy)
        await reloadAll()
    }

    public func saveSmartView(_ view: SmartView) async {
        guard let manager = libraryManager else { return }
        try? await manager.repository.upsertSmartView(view)
        await reloadAll()
    }

    public func deleteSmartView(id: String) async {
        guard let manager = libraryManager else { return }
        try? await manager.repository.deleteSmartView(id: id)
        if case let .smartView(active) = sidebarSelection, active == id {
            sidebarSelection = .smartView("builtin.all")
        }
        await reloadAll()
    }

    public func saveAnnotation(_ item: AnnotationItem) async {
        guard let manager = libraryManager else { return }
        try? await manager.repository.upsertAnnotation(item)
        await reloadInspectorData()
    }

    public func deleteAnnotation(_ item: AnnotationItem) async {
        guard let manager = libraryManager else { return }

        // 1. Optimistically remove from Inspector list immediately
        selectedAnnotations.removeAll { $0.id == item.id }

        // 2. Notify any live PDFView synchronously so visual highlight/underline/excerpt disappears immediately
        let handledByLiveViewer = LivePDFRegistry.shared.removeAnnotation(item)

        // 3. Delete from SQLite database
        try? await manager.repository.deleteAnnotation(id: item.id, documentID: item.documentID)

        // 4. Fallback: if PDF is not currently open in any live PDFView, strip & save directly on disk
        if !handledByLiveViewer,
           let doc = (try? await manager.repository.fetchDocument(id: item.documentID)) ?? cachedExtraDocuments[item.documentID],
           doc.fileFormat == .pdf {
            let fileURL = manager.paths.resolveRelativePath(doc.fileRelPath)
            PDFDocumentCache.shared.removeAll(forDocumentID: doc.id)
            await Task.detached(priority: .utility) {
                if let pdf = PDFDocument(url: fileURL) {
                    PDFEngine.removeAnnotation(item, from: pdf, persistTo: fileURL)
                }
            }.value
        }

        await reloadInspectorData()
    }

    private func scheduleBackgroundEnrichment(_ docs: [Document], renameTemplate: String?) {
        guard let manager = libraryManager else { return }
        let actID = beginActivity(
            title: tr("后台补全元数据", "Enriching Metadata"),
            detail: "0 / \(docs.count)",
            progress: 0.0
        )
        backgroundEnrichTask = Task {
            defer { endActivity(actID) }
            for (idx, doc) in docs.enumerated() {
                guard !Task.isCancelled else { break }
                updateActivity(actID, detail: "\(idx + 1) / \(docs.count) · \(doc.title)", progress: Double(idx) / Double(max(docs.count, 1)))
                if let enriched = await manager.enrichDocumentMetadata(doc, renameTemplate: renameTemplate) {
                    cachedExtraDocuments[enriched.id] = enriched
                }
            }
            await reloadDocumentList()
            await reloadInspectorData()
        }
    }

    public func latestProgress(for doc: Document) -> ReadingProgress? {
        latestProgressByDoc[doc.id] ?? doc.readingProgress
    }

    public func updateReadingProgress(for docID: String, progress: ReadingProgress) {
        // Store in non-observed dict so scrolling PDFs NEVER triggers full list/window SwiftUI re-renders
        latestProgressByDoc[docID] = progress
        guard let manager = libraryManager else { return }
        progressSaveTask?.cancel()
        progressSaveTask = Task {
            try? await Task.sleep(for: .milliseconds(750))
            guard !Task.isCancelled else { return }
            try? await manager.repository.updateReadingProgress(documentID: docID, progress: progress)
        }
    }

    // MARK: - Global Full-Text Search

    public func performGlobalSearch(query: String) async -> [SearchResult] {
        guard let manager = libraryManager else { return [] }
        return (try? await manager.repository.search(query: query, limit: 60)) ?? []
    }

    // MARK: - Inbox (Share Extension & Shortcuts)

    public func consumeSharedInbox() async {
        guard let manager = libraryManager else { return }
        let template = settings.autoRenameOnMetadataUpdate ? settings.renameTemplate : nil
        let outcomes = await manager.consumeInbox(renameTemplate: template)
        let importedCount = outcomes.filter {
            if case .imported = $0 { return true }
            return false
        }.count
        if importedCount > 0 {
            await reloadAll()
            showToast("已从分享收件箱自动导入 \(importedCount) 篇文档")
        }
    }

    // MARK: - Zero-Config Cloud Drive Sync (Auto-Detected Google Drive / iCloud / OneDrive / Dropbox + Optional API)

    public func refreshDetectedCloudDrives() {
        detectedCloudDrives = CloudDriveDetector.detectInstalledDrives()
    }

    public func connectCloudDrive(_ drive: DetectedCloudDrive) async {
        let backupURL = drive.rootURL.appendingPathComponent("FoliaBackup", isDirectory: true)
        settings.cloudBackupFolderPath = backupURL.path
        settings.cloudBackupLabel = drive.displayName
        configureAutoBackupTimer()
        await refreshRemoteSnapshots()
        showToast(tr("已连接 \(drive.displayName)", "Connected to \(drive.displayName)"))
    }

    public func pickCustomCloudBackupFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = tr("选择云盘目录", "Choose Cloud Folder")
        if panel.runModal() == .OK, let url = panel.url {
            let folderName = url.lastPathComponent
            let backupURL = (folderName == "FoliaBackup")
                ? url
                : url.appendingPathComponent("FoliaBackup", isDirectory: true)
            settings.cloudBackupFolderPath = backupURL.path
            settings.cloudBackupLabel = folderName
            configureAutoBackupTimer()
            Task {
                await refreshRemoteSnapshots()
                showToast(tr("已关联云备份目录：\(folderName)", "Connected backup folder: \(folderName)"))
            }
        }
    }

    public func revealCloudBackupInFinder() {
        guard !settings.cloudBackupFolderPath.isEmpty else { return }
        let url = URL(fileURLWithPath: settings.cloudBackupFolderPath, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        NSWorkspace.shared.open(url)
    }

    public func disconnectCloudDrive() {
        if googleAccountEmail != nil {
            let creds = resolvedGoogleCredentials
            let oauth = GoogleOAuthClient(clientID: creds.clientID, clientSecret: creds.clientSecret)
            try? oauth.signOut()
            googleAccountEmail = nil
        }
        settings.cloudBackupFolderPath = ""
        settings.cloudBackupLabel = ""
        remoteSnapshots = []
        autoBackupTask?.cancel()
        showToast(tr("已断开云备份连接", "Disconnected from Cloud Backup"))
    }

    private func makeActiveCloudTransport() -> (any CloudDriveTransport)? {
        if !settings.cloudBackupFolderPath.isEmpty {
            let url = URL(fileURLWithPath: settings.cloudBackupFolderPath, isDirectory: true)
            return CloudFolderDriveTransport(backupRootURL: url)
        }
        let creds = resolvedGoogleCredentials
        if googleAccountEmail != nil && !creds.clientID.isEmpty {
            let oauth = GoogleOAuthClient(clientID: creds.clientID, clientSecret: creds.clientSecret)
            return GoogleDriveAPIClient(oauth: oauth)
        }
        return nil
    }

    public func triggerIncrementalBackup() async {
        guard let manager = libraryManager else { return }
        guard let transport = makeActiveCloudTransport() else {
            showToast(tr("请先在设置中连接云盘目录", "Connect a Cloud Drive in Settings first"), isError: true)
            return
        }
        guard !isSyncing else { return }
        isSyncing = true
        let targetName = activeCloudDisplayName ?? tr("云盘", "Cloud Drive")
        let actID = beginActivity(title: tr("\(targetName) 增量备份", "\(targetName) Backup"), detail: tr("准备中…", "Preparing…"), progress: 0.05)
        defer {
            isSyncing = false
            endActivity(actID)
        }

        let coordinator = GoogleDriveBackupCoordinator(paths: manager.paths, repository: manager.repository, transport: transport)

        do {
            let summary = try await coordinator.performIncrementalBackup { fraction, message in
                Task { @MainActor in
                    self.updateActivity(actID, detail: message, progress: fraction)
                }
            }
            lastBackupDateString = ISO8601DateFormatter().string(from: summary.completedAt)
            remoteSnapshots = (try? await coordinator.listSnapshots()) ?? remoteSnapshots
            showToast(tr("备份完成：同步 \(summary.uploadedFiles) 个变更文件，跳过 \(summary.skippedFiles) 个",
                         "Backup complete: \(summary.uploadedFiles) synced, \(summary.skippedFiles) unchanged"))
        } catch {
            showToast(tr("云备份失败：\(error.localizedDescription)", "Backup failed: \(error.localizedDescription)"), isError: true)
        }
    }

    public func refreshRemoteSnapshots() async {
        guard let manager = libraryManager, let transport = makeActiveCloudTransport() else { return }
        let coordinator = GoogleDriveBackupCoordinator(paths: manager.paths, repository: manager.repository, transport: transport)
        remoteSnapshots = (try? await coordinator.listSnapshots()) ?? []
    }

    public func rollbackToSnapshot(_ snapshot: RemoteDBSnapshot) async {
        guard let manager = libraryManager, let transport = makeActiveCloudTransport() else { return }
        let actID = beginActivity(title: tr("数据库版本回滚", "Database Rollback"), detail: snapshot.name)
        defer { endActivity(actID) }

        let coordinator = GoogleDriveBackupCoordinator(paths: manager.paths, repository: manager.repository, transport: transport)

        do {
            try await coordinator.rollbackDatabase(to: snapshot)
            await openLibrary(at: settings.libraryURL)
            showToast(tr("已回滚至快照：\(snapshot.name)", "Rolled back to \(snapshot.name)"))
        } catch {
            showToast(tr("回滚失败：\(error.localizedDescription)", "Rollback failed: \(error.localizedDescription)"), isError: true)
        }
    }

    public func restoreNewDeviceFromCloud() async {
        guard let manager = libraryManager, let transport = makeActiveCloudTransport() else { return }
        let actID = beginActivity(title: tr("云端一键恢复", "Cloud Restore"), detail: tr("拉取目录与笔记…", "Restoring library…"), progress: 0.1)
        defer { endActivity(actID) }

        let coordinator = GoogleDriveBackupCoordinator(paths: manager.paths, repository: manager.repository, transport: transport)

        do {
            let summary = try await coordinator.restoreToNewDevice { fraction, message in
                Task { @MainActor in
                    self.updateActivity(actID, detail: message, progress: fraction)
                }
            }
            await openLibrary(at: settings.libraryURL)
            showToast(tr("恢复完成：同步 \(summary.eagerlyDownloadedNotes) 篇笔记，\(summary.cloudPlaceholderDocuments) 篇文档待按需拉取",
                         "Restored \(summary.eagerlyDownloadedNotes) notes, \(summary.cloudPlaceholderDocuments) docs on demand"))
        } catch {
            showToast(tr("一键恢复失败：\(error.localizedDescription)", "Restore failed: \(error.localizedDescription)"), isError: true)
        }
    }

    public func downloadOnDemandAndOpen(_ doc: Document) async {
        guard let manager = libraryManager, let transport = makeActiveCloudTransport() else { return }
        let actID = beginActivity(title: tr("按需拉取云端文档", "Downloading from Cloud"), detail: doc.title)
        defer { endActivity(actID) }

        let coordinator = GoogleDriveBackupCoordinator(paths: manager.paths, repository: manager.repository, transport: transport)

        do {
            _ = try await coordinator.downloadOnDemand(document: doc)
            await reloadAll()
            showToast(tr("已从云端拉取：\(doc.title)", "Downloaded from Cloud: \(doc.title)"))
        } catch {
            showToast(tr("按需下载失败：\(error.localizedDescription)", "Download failed: \(error.localizedDescription)"), isError: true)
        }
    }

    public func configureAutoBackupTimer() {
        autoBackupTask?.cancel()
        guard settings.autoBackupEnabled, isCloudConnected else { return }
        let intervalSeconds = max(settings.autoBackupIntervalMinutes, 10) * 60
        autoBackupTask = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(intervalSeconds))
                guard !Task.isCancelled else { break }
                await triggerIncrementalBackup()
            }
        }
    }

    // MARK: - Activity & Toast Helpers

    @discardableResult
    public func beginActivity(title: String, detail: String = "", progress: Double? = nil) -> UUID {
        let act = BackgroundActivity(title: title, detail: detail, progress: progress)
        activities.append(act)
        return act.id
    }

    public func updateActivity(_ id: UUID, detail: String, progress: Double?) {
        if let idx = activities.firstIndex(where: { $0.id == id }) {
            activities[idx].detail = detail
            activities[idx].progress = progress
        }
    }

    public func endActivity(_ id: UUID) {
        activities.removeAll { $0.id == id }
    }

    public func showToast(_ message: String, isError: Bool = false) {
        toastTask?.cancel()
        toastMessage = message
        toastIsError = isError
        toastTask = Task {
            try? await Task.sleep(for: .seconds(3.5))
            guard !Task.isCancelled else { return }
            self.toastMessage = nil
        }
    }

    // MARK: - Persistence & Sorting

    private func sortDocuments(_ list: [Document]) -> [Document] {
        switch sortOption {
        case .addedDesc:
            return list.sorted { $0.addedAt > $1.addedAt }
        case .yearDesc:
            return list.sorted { ($0.year ?? 0) > ($1.year ?? 0) }
        case .titleAsc:
            return list.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        case .authorAsc:
            return list.sorted { $0.firstAuthorLastName.localizedCaseInsensitiveCompare($1.firstAuthorLastName) == .orderedAscending }
        }
    }

    private func schedulePersistSettings() {
        let snapshot = settings
        persistSettingsTask?.cancel()
        persistSettingsTask = Task {
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            await Task.detached(priority: .utility) {
                if let data = try? JSONEncoder().encode(snapshot) {
                    UserDefaults.standard.set(data, forKey: AppState.settingsDefaultsKey)
                    let sharedConfigURL = FileManager.default.homeDirectoryForCurrentUser
                        .appendingPathComponent("Library/Application Support/Folia/config.json")
                    try? FileManager.default.createDirectory(
                        at: sharedConfigURL.deletingLastPathComponent(),
                        withIntermediateDirectories: true
                    )
                    try? data.write(to: sharedConfigURL, options: .atomic)
                }
            }.value
        }
    }

    private static func loadSettings() -> FoliaSettings {
        if let data = UserDefaults.standard.data(forKey: settingsDefaultsKey),
           let decoded = try? JSONDecoder().decode(FoliaSettings.self, from: data) {
            return decoded
        }
        return FoliaSettings()
    }

    private static func shortTimestamp() -> String {
        let df = DateFormatter()
        df.dateFormat = "MMdd-HHmm"
        return df.string(from: Date())
    }
}
