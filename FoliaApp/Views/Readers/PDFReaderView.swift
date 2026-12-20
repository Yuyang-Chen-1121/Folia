import AppKit
import FoliaCore
import FoliaReader
import PDFKit
import SwiftUI

// MARK: - Lightweight LRU Cache for Instant PDF Switching

@MainActor
final class PDFDocumentCache {
    static let shared = PDFDocumentCache()
    /// Bounded to 10 lightweight lazy PDFDocument handles for instant 0ms tab & list switching with low RAM.
    private let maxEntries = 10
    private var entries: [String: (doc: PDFDocument, outline: [PDFOutlineNode]?)] = [:]
    private var accessOrder: [String] = []
    private var inFlightPrewarms: [String: Task<Void, Never>] = [:]

    func get(key: String) -> (doc: PDFDocument, outline: [PDFOutlineNode]?)? {
        guard let hit = entries[key] else { return nil }
        accessOrder.removeAll { $0 == key }
        accessOrder.append(key)
        return hit
    }

    func set(key: String, doc: PDFDocument, outline: [PDFOutlineNode]? = nil) {
        let existingOutline = entries[key]?.outline
        entries[key] = (doc, outline ?? existingOutline)
        accessOrder.removeAll { $0 == key }
        accessOrder.append(key)
        while accessOrder.count > maxEntries {
            let evicted = accessOrder.removeFirst()
            entries.removeValue(forKey: evicted)
        }
    }

    func setOutline(_ outline: [PDFOutlineNode], forKey key: String) {
        guard let existing = entries[key] else { return }
        entries[key] = (existing.doc, outline)
    }

    /// Quietly parses and pre-warms Page 1 off-main-thread so switching to adjacent/open PDFs is instant.
    func prewarm(key: String, url: URL) {
        guard entries[key] == nil, inFlightPrewarms[key] == nil else { return }
        inFlightPrewarms[key] = Task {
            let payload: UncheckedPDFPayload? = await Task.detached(priority: .utility) {
                guard let pdf = PDFDocument(url: url) else { return nil }
                // Warm Page 1 dictionary/mediaBox off the main thread
                _ = pdf.page(at: 0)?.bounds(for: .mediaBox)
                return UncheckedPDFPayload(document: pdf, outline: nil)
            }.value
            inFlightPrewarms.removeValue(forKey: key)
            guard !Task.isCancelled, let payload else { return }
            if entries[key] == nil {
                set(key: key, doc: payload.document, outline: nil)
            }
        }
    }

    func removeAll(forDocumentID docID: String) {
        let prefix = "\(docID)::"
        let matching = entries.keys.filter { $0.hasPrefix(prefix) }
        for k in matching {
            entries.removeValue(forKey: k)
            accessOrder.removeAll { $0 == k }
        }
        let prewarmMatches = inFlightPrewarms.keys.filter { $0.hasPrefix(prefix) }
        for k in prewarmMatches {
            inFlightPrewarms[k]?.cancel()
            inFlightPrewarms.removeValue(forKey: k)
        }
    }
}

private final class UncheckedPDFPayload: @unchecked Sendable {
    let document: PDFDocument
    let outline: [PDFOutlineNode]?
    init(document: PDFDocument, outline: [PDFOutlineNode]?) {
        self.document = document
        self.outline = outline
    }
}

enum PDFToolMode: Equatable {
    case none
    case highlight
    case underline
    case regionExcerpt
}

struct SelectedPDFAnnotation: Equatable {
    let annotationID: String
    let pageIndex: Int
    let kind: AnnotationKind
}

struct PDFReaderContainerView: View {
    @Environment(AppState.self) private var appState
    let document: Document

    @State private var pdfDocument: PDFDocument?
    @State private var outlineNodes: [PDFOutlineNode] = []
    @State private var isLoading = true
    @State private var loadFailed = false
    @State private var showOutline = false
    @State private var outlineWidth: CGFloat = 260
    @State private var displayMode: PDFDisplayMode = .singlePageContinuous
    @State private var currentPageIndex: Int = 0
    @State private var pageCount: Int = 0
    @State private var zoomCommand: PDFZoomCommand?
    @State private var navigateToPage: Int?
    @State private var selectedHighlightColor = "#FFD60A"
    @State private var activeTool: PDFToolMode = .none
    @State private var selectedAnnotation: SelectedPDFAnnotation?
    @State private var showInDocSearch = false
    @State private var inDocSearchText = ""
    @State private var activeHighlightQuery: String?
    @State private var pendingNotePrompt: PendingPDFNote?

    private var fileURL: URL? {
        appState.libraryManager?.paths.resolveRelativePath(document.fileRelPath)
    }

    var body: some View {
        VStack(spacing: 0) {
            // Compact native reader toolbar
            HStack(spacing: 8) {
                Button {
                    withAnimation(FoliaMotion.snappy()) { showOutline.toggle() }
                } label: {
                    Image(systemName: "list.bullet.indent")
                        .foregroundStyle(showOutline ? appState.theme.accentColor : Color.primary)
                }
                .buttonStyle(FoliaHoverIconButtonStyle(isActive: showOutline, accentColor: appState.theme.accentColor, size: 26))
                .help(appState.tr("目录大纲", "Outline"))

                Divider().frame(height: 14)

                Button { zoomCommand = .zoomOut(UUID()) } label: { Image(systemName: "minus.magnifyingglass") }
                    .buttonStyle(FoliaHoverIconButtonStyle(accentColor: appState.theme.accentColor, size: 26))
                    .help(appState.tr("缩小", "Zoom Out"))
                Button { zoomCommand = .autoFit(UUID()) } label: { Image(systemName: "arrow.up.left.and.arrow.down.right") }
                    .buttonStyle(FoliaHoverIconButtonStyle(accentColor: appState.theme.accentColor, size: 26))
                    .help(appState.tr("适应宽度", "Fit Width"))
                Button { zoomCommand = .zoomIn(UUID()) } label: { Image(systemName: "plus.magnifyingglass") }
                    .buttonStyle(FoliaHoverIconButtonStyle(accentColor: appState.theme.accentColor, size: 26))
                    .help(appState.tr("放大", "Zoom In"))

                Divider().frame(height: 14)

                Picker("", selection: $displayMode) {
                    Image(systemName: "doc").tag(PDFDisplayMode.singlePageContinuous)
                    Image(systemName: "book.pages").tag(PDFDisplayMode.twoUpContinuous)
                }
                .pickerStyle(.segmented)
                .frame(width: 64)
                .help(appState.tr("单页 / 双页", "Single / Two-Page"))

                Divider().frame(height: 14)

                // Direct visual color swatches (zero text labels!)
                HStack(spacing: 5) {
                    ForEach(HighlightPalette.colors, id: \.self) { hex in
                        let isChosen = (selectedHighlightColor == hex)
                        Button {
                            selectedHighlightColor = hex
                        } label: {
                            Circle()
                                .fill(Color(hex: hex))
                                .frame(width: 12, height: 12)
                                .overlay(
                                    Circle()
                                        .strokeBorder(
                                            isChosen ? Color.primary : Color.secondary.opacity(0.35),
                                            lineWidth: isChosen ? 1.8 : 0.75
                                        )
                                )
                                .padding(2)
                                .background(
                                    isChosen ? Color(hex: hex).opacity(0.24) : Color.clear,
                                    in: Circle()
                                )
                        }
                        .buttonStyle(FoliaTactileButtonStyle(pressedScale: 0.86))
                    }
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(
                    FoliaGlassPillSurface(
                        palette: appState.theme,
                        isDark: appState.resolvedColorScheme == .dark,
                        isActive: false,
                        isHovered: true,
                        cornerRadius: 12
                    )
                )

                // Highlight button
                toolButton(
                    icon: "highlighter",
                    isActive: activeTool == .highlight,
                    helpText: appState.tr("高亮（已选文字立即生效，否则开启划词高亮模式）", "Highlight (applies to selection or toggles Highlight Mode)")
                ) {
                    triggerAnnotationOrToggleMode(.highlight, toolMode: .highlight)
                }

                // Underline button
                toolButton(
                    icon: "underline",
                    isActive: activeTool == .underline,
                    helpText: appState.tr("下划线（已选文字立即生效，否则开启划词下划线模式）", "Underline (applies to selection or toggles Underline Mode)")
                ) {
                    triggerAnnotationOrToggleMode(.underline, toolMode: .underline)
                }

                // Text Note button
                toolButton(
                    icon: "note.text.badge.plus",
                    isActive: false,
                    helpText: appState.tr("添加文本批注", "Add Text Note")
                ) {
                    NotificationCenter.default.post(
                        name: .foliaPDFAnnotateSelection,
                        object: document.id,
                        userInfo: [
                            "kind": AnnotationKind.note.rawValue,
                            "color": selectedHighlightColor,
                            "allowEmptySelection": true,
                        ]
                    )
                }

                // Region Excerpt marquee button
                toolButton(
                    icon: "crop",
                    isActive: activeTool == .regionExcerpt,
                    helpText: appState.tr("区域框选摘录", "Region Excerpt")
                ) {
                    selectedAnnotation = nil
                    activeTool = (activeTool == .regionExcerpt) ? .none : .regionExcerpt
                }

                Spacer()

                if pageCount > 0 {
                    Text("\(currentPageIndex + 1) / \(pageCount)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                Button {
                    showInDocSearch.toggle()
                } label: {
                    Image(systemName: "doc.text.magnifyingglass")
                        .foregroundStyle(showInDocSearch ? appState.theme.accentColor : Color.primary)
                }
                .buttonStyle(FoliaHoverIconButtonStyle(isActive: showInDocSearch, accentColor: appState.theme.accentColor, size: 26))
                .keyboardShortcut("f", modifiers: .command)
                .help(appState.tr("文档内搜索", "Find in PDF"))
            }
            .padding(.horizontal, 12)
            .frame(height: 48)
            .background(appState.theme.resolvedReaderSubbarColor(isDark: appState.resolvedColorScheme == .dark))

            // Active annotation tool status banner
            if activeTool != .none {
                HStack(spacing: 8) {
                    Image(systemName: activeToolIcon)
                        .foregroundStyle(Color.accentColor)
                    Text(activeToolBannerText)
                        .font(.caption)
                    Spacer()
                    Button(appState.tr("完成", "Done")) {
                        activeTool = .none
                    }
                    .controlSize(.mini)
                    .buttonStyle(.bordered)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .background(Color.accentColor.opacity(0.10))
            } else if let sel = selectedAnnotation {
                // Selected PDF annotation contextual action bar (click-to-select & delete!)
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.square.dashed")
                        .foregroundStyle(Color.accentColor)
                    Text(appState.tr(
                        "第 \(sel.pageIndex + 1) 页批注",
                        "Page \(sel.pageIndex + 1) Annotation"
                    ))
                    .font(FoliaType.control)
                    Spacer()
                    Button(role: .destructive) {
                        deleteSelectedAnnotation(sel)
                    } label: {
                        Label(appState.tr("删除批注", "Delete"), systemImage: "trash")
                            .font(.caption)
                    }
                    .controlSize(.mini)
                    .buttonStyle(.bordered)
                    Button {
                        selectedAnnotation = nil
                        NotificationCenter.default.post(name: .foliaPDFClearSelection, object: document.id)
                    } label: {
                        Text(appState.tr("取消", "Dismiss"))
                            .font(.caption)
                    }
                    .buttonStyle(FoliaHoverPillButtonStyle(accentColor: appState.theme.accentColor))
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .background(appState.theme.accentColor.opacity(0.10))
            }

            if showInDocSearch {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField(appState.tr("在当前 PDF 中搜索…", "Find in PDF…"), text: $inDocSearchText)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { activeHighlightQuery = inDocSearchText }
                    Button {
                        activeHighlightQuery = inDocSearchText
                    } label: {
                        Text(appState.tr("查找", "Find"))
                            .font(.caption.weight(.medium))
                    }
                    .buttonStyle(FoliaHoverPillButtonStyle(accentColor: appState.theme.accentColor))
                    Button {
                        showInDocSearch = false
                        activeHighlightQuery = nil
                        inDocSearchText = ""
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .buttonStyle(FoliaHoverIconButtonStyle(accentColor: appState.theme.accentColor, size: 22))
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(.ultraThinMaterial)
            }

            Divider()

            HStack(spacing: 0) {
                if showOutline {
                    PDFOutlineSidebar(
                        nodes: outlineNodes,
                        isEnglish: appState.isEnglish,
                        palette: appState.theme,
                        isDark: appState.resolvedColorScheme == .dark
                    ) { pageIdx in
                        navigateToPage = pageIdx
                    }
                    .frame(width: outlineWidth)
                    FoliaOutlineResizeHandle(width: $outlineWidth, minWidth: 200, maxWidth: 560)
                }

                if let pdfDocument {
                    PDFKitRepresentable(
                        documentID: document.id,
                        fileURL: fileURL,
                        pdfDocument: pdfDocument,
                        displayMode: displayMode,
                        activeTool: activeTool,
                        highlightColorHex: selectedHighlightColor,
                        isEnglish: appState.isEnglish,
                        backdropColor: appState.theme.resolvedPDFBackdropNSColor(isDark: appState.resolvedColorScheme == .dark),
                        zoomCommand: zoomCommand,
                        navigateToPage: $navigateToPage,
                        searchQuery: activeHighlightQuery,
                        onPageChanged: { pageIdx in
                            if currentPageIndex != pageIdx {
                                currentPageIndex = pageIdx
                                appState.updateReadingProgress(
                                    for: document.id,
                                    progress: ReadingProgress(pageIndex: pageIdx)
                                )
                            }
                        },
                        onAnnotationCreated: { item in
                            if item.kind == .note {
                                pendingNotePrompt = PendingPDFNote(annotation: item)
                            } else {
                                persistAnnotation(item)
                                appState.showToast(
                                    item.kind == .excerpt
                                        ? appState.tr("已添加区域摘录（第 \(item.pageIndex + 1) 页）", "Excerpt added (p.\(item.pageIndex + 1))")
                                        : appState.tr("已保存批注", "Annotation saved")
                                )
                            }
                            if activeTool == .regionExcerpt {
                                activeTool = .none
                            }
                        },
                        onAnnotationSelected: { sel in
                            selectedAnnotation = sel
                        },
                        onDeleteSelectedAnnotation: { sel in
                            deleteSelectedAnnotation(sel)
                        },
                        onNoSelectionForTool: { requestedMode in
                            selectedAnnotation = nil
                            activeTool = (activeTool == requestedMode) ? .none : requestedMode
                        }
                    )
                    .overlay {
                        if appState.resolvedColorScheme == .light
                            && (appState.settings.themeMode == .ochre
                                || appState.settings.themeMode == .olive
                                || appState.settings.themeMode == .celadon
                                || appState.settings.themeMode == .amber) {
                            appState.theme.resolvedCanvasColor(isDark: false)
                                .opacity(0.24)
                                .blendMode(.multiply)
                                .allowsHitTesting(false)
                        }
                    }
                    .overlay(alignment: .topTrailing) {
                        if isLoading {
                            ProgressView()
                                .controlSize(.small)
                                .padding(8)
                                .background(.regularMaterial, in: Circle())
                                .padding(12)
                        }
                    }
                } else if loadFailed {
                    VStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle")
                            .font(.title2)
                            .foregroundStyle(.orange)
                        Text(appState.tr("无法打开该 PDF 文件", "Unable to open PDF file"))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ProgressView(appState.tr("正在载入 PDF…", "Loading PDF…"))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .task(id: document.id) {
            selectedAnnotation = nil
            await loadPDFAsync()
        }
        .onChange(of: showOutline) { _, isVisible in
            if isVisible {
                ensureOutlineLoaded()
            }
        }
        .onChange(of: appState.pendingJumpTarget) { _, target in
            guard let target, target.documentID == document.id else { return }
            if let p = target.pageIndex {
                navigateToPage = p
            }
            if let q = target.searchQuery, !q.isEmpty {
                activeHighlightQuery = q
                inDocSearchText = q
                showInDocSearch = true
            }
        }
        .sheet(item: $pendingNotePrompt) { pending in
            PDFNoteEditorSheet(annotation: pending.annotation, isEnglish: appState.isEnglish) { updated in
                persistAnnotation(updated)
                appState.showToast(appState.tr("已保存文本批注", "Text note saved"))
            }
        }
    }

    private func deleteSelectedAnnotation(_ sel: SelectedPDFAnnotation) {
        selectedAnnotation = nil
        if let existing = appState.selectedAnnotations.first(where: { $0.id == sel.annotationID }) {
            Task { await appState.deleteAnnotation(existing) }
        } else {
            let synthetic = AnnotationItem(
                id: sel.annotationID,
                documentID: document.id,
                kind: sel.kind,
                pageIndex: sel.pageIndex,
                bounds: [],
                selectedText: "",
                noteText: nil,
                colorHex: "#FFD60A"
            )
            Task { await appState.deleteAnnotation(synthetic) }
        }
        appState.showToast(appState.tr("已删除批注", "Annotation deleted"))
    }

    @ViewBuilder
    private func toolButton(icon: String, isActive: Bool, helpText: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .foregroundStyle(isActive ? appState.theme.accentColor : Color.primary)
        }
        .buttonStyle(FoliaHoverIconButtonStyle(isActive: isActive, accentColor: appState.theme.accentColor, size: 26))
        .help(helpText)
    }

    private var activeToolIcon: String {
        switch activeTool {
        case .highlight: return "highlighter"
        case .underline: return "underline"
        case .regionExcerpt: return "crop"
        case .none: return "cursorarrow"
        }
    }

    private var activeToolBannerText: String {
        switch activeTool {
        case .highlight:
            return appState.tr("高亮模式", "Highlight Mode")
        case .underline:
            return appState.tr("下划线模式", "Underline Mode")
        case .regionExcerpt:
            return appState.tr("区域摘录", "Region Excerpt")
        case .none:
            return ""
        }
    }

    private func triggerAnnotationOrToggleMode(_ kind: AnnotationKind, toolMode: PDFToolMode) {
        NotificationCenter.default.post(
            name: .foliaPDFAnnotateSelection,
            object: document.id,
            userInfo: [
                "kind": kind.rawValue,
                "color": selectedHighlightColor,
                "toggleModeIfEmpty": true,
            ]
        )
    }

    private func loadPDFAsync() async {
        loadFailed = false
        let requestedDocID = document.id
        guard let url = fileURL else {
            loadFailed = true
            return
        }

        let cacheKey = "\(document.id)::\(document.sha256)"
        if let cached = PDFDocumentCache.shared.get(key: cacheKey) {
            applyLoadedPDF(cached.doc, outline: cached.outline, cacheKey: cacheKey)
            prewarmNeighborPDFs()
            return
        }

        // Keep existing PDFView mounted (do NOT set pdfDocument = nil!) to eliminate view teardown flash/jank
        isLoading = true

        let loaded: UncheckedPDFPayload? = await Task.detached(priority: .userInitiated) {
            guard let pdf = PDFDocument(url: url) else { return nil }
            // Warm Page 1 dictionary/mediaBox off-main-thread; defer outline extraction until needed
            _ = pdf.page(at: 0)?.bounds(for: .mediaBox)
            return UncheckedPDFPayload(document: pdf, outline: nil)
        }.value

        guard !Task.isCancelled, self.document.id == requestedDocID else { return }
        if let loaded {
            PDFDocumentCache.shared.set(key: cacheKey, doc: loaded.document, outline: nil)
            applyLoadedPDF(loaded.document, outline: nil, cacheKey: cacheKey)
            prewarmNeighborPDFs()
        } else {
            pdfDocument = nil
            loadFailed = true
            isLoading = false
        }
    }

    private func applyLoadedPDF(_ pdf: PDFDocument, outline: [PDFOutlineNode]?, cacheKey: String) {
        self.pdfDocument = pdf
        self.pageCount = pdf.pageCount
        self.outlineNodes = outline ?? []
        self.isLoading = false
        if showOutline && outline == nil {
            ensureOutlineLoaded(for: pdf, cacheKey: cacheKey)
        }
        if let savedPage = appState.latestProgress(for: document)?.pageIndex, savedPage > 0, savedPage < pdf.pageCount {
            self.currentPageIndex = savedPage
            self.navigateToPage = savedPage
        } else {
            self.currentPageIndex = 0
        }
        if let jump = appState.pendingJumpTarget, jump.documentID == document.id {
            if let p = jump.pageIndex { self.navigateToPage = p }
            if let q = jump.searchQuery { self.activeHighlightQuery = q }
        }
    }

    private func ensureOutlineLoaded(for explicitPDF: PDFDocument? = nil, cacheKey explicitKey: String? = nil) {
        guard let pdf = explicitPDF ?? pdfDocument else { return }
        let key = explicitKey ?? "\(document.id)::\(document.sha256)"
        if let cachedOutline = PDFDocumentCache.shared.get(key: key)?.outline {
            self.outlineNodes = cachedOutline
            return
        }
        let targetDocID = document.id
        let extracted = PDFEngine.extractOutline(from: pdf)
        PDFDocumentCache.shared.setOutline(extracted, forKey: key)
        if self.document.id == targetDocID {
            self.outlineNodes = extracted
        }
    }

    /// Quietly pre-warms adjacent list PDFs + recently opened PDF tabs so rapid switching hits RAM in 0ms.
    private func prewarmNeighborPDFs() {
        guard let paths = appState.libraryManager?.paths else { return }
        var candidates: [Document] = []
        let list = appState.filteredDocuments
        if let idx = list.firstIndex(where: { $0.id == document.id }) {
            if idx + 1 < list.count { candidates.append(list[idx + 1]) }
            if idx > 0 { candidates.append(list[idx - 1]) }
        }
        for tabDoc in appState.openTabDocuments.suffix(3) where tabDoc.id != document.id {
            if !candidates.contains(where: { $0.id == tabDoc.id }) {
                candidates.append(tabDoc)
            }
        }
        for doc in candidates.prefix(3) where doc.fileFormat == .pdf && !doc.isCloudOnly && !doc.isTrashed {
            let key = "\(doc.id)::\(doc.sha256)"
            let url = paths.resolveRelativePath(doc.fileRelPath)
            PDFDocumentCache.shared.prewarm(key: key, url: url)
        }
    }

    private func persistAnnotation(_ item: AnnotationItem) {
        if let pdf = pdfDocument {
            _ = try? PDFEngine.applyAnnotation(item, to: pdf, persistTo: nil)
            NotificationCenter.default.post(name: .foliaPDFRedrawAndSave, object: document.id)
        }
        Task { await appState.saveAnnotation(item) }
    }
}

private enum PDFZoomCommand: Equatable {
    case zoomIn(UUID)
    case zoomOut(UUID)
    case autoFit(UUID)
}

private struct PendingPDFNote: Identifiable {
    let id = UUID()
    let annotation: AnnotationItem
}

private struct PDFNoteEditorSheet: View {
    @Environment(\.dismiss) private var dismiss
    let annotation: AnnotationItem
    let isEnglish: Bool
    let onSave: (AnnotationItem) -> Void
    @State private var noteText = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(isEnglish ? "Add Text Note (Page \(annotation.pageIndex + 1))" : "添加文本批注（第 \(annotation.pageIndex + 1) 页）")
                .font(.headline)
            if !annotation.selectedText.isEmpty {
                Text("“\(annotation.selectedText)”")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
            }
            TextEditor(text: $noteText)
                .font(.body)
                .frame(height: 110)
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.quaternary))
            HStack {
                Spacer()
                Button(isEnglish ? "Cancel" : "取消") { dismiss() }
                Button(isEnglish ? "Save" : "保存批注") {
                    var updated = annotation
                    updated.noteText = noteText
                    onSave(updated)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(18)
        .frame(width: 380)
    }
}

private struct PDFOutlineSidebar: View {
    let nodes: [PDFOutlineNode]
    let isEnglish: Bool
    let palette: FoliaThemePalette
    let isDark: Bool
    let onSelectPage: (Int) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(isEnglish ? "Outline" : "目录大纲")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                if !nodes.isEmpty {
                    Text("\(nodes.count)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.tertiary)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            Divider()
            if nodes.isEmpty {
                Text(isEnglish ? "No outline in document" : "该文档无内置目录")
                    .font(.callout)
                    .foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    OutlineGroup(nodes, children: \.optionalChildren) { node in
                        Button {
                            if let page = node.pageIndex {
                                onSelectPage(page)
                            }
                        } label: {
                            HStack(alignment: .top, spacing: 8) {
                                Text(node.label)
                                    .font(.system(size: 13, weight: .regular))
                                    .foregroundStyle(.primary)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.leading)
                                    .fixedSize(horizontal: false, vertical: true)
                                Spacer(minLength: 6)
                                if let page = node.pageIndex {
                                    Text("\(page + 1)")
                                        .font(.system(size: 12).monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .padding(.horizontal, 6)
                            .padding(.vertical, 4)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(FoliaHoverRowButtonStyle(cornerRadius: 6, accentColor: palette.accentColor))
                        .help(node.label)
                    }
                }
                .listStyle(.sidebar)
                .scrollContentBackground(.hidden)
            }
        }
        .background(palette.resolvedSidebarColor(isDark: isDark))
    }
}

private extension PDFOutlineNode {
    var optionalChildren: [PDFOutlineNode]? {
        children.isEmpty ? nil : children
    }
}

private enum HighlightPalette {
    static let colors: [String] = [
        "#FFD60A",
        "#64D2FF",
        "#30D158",
        "#FF6961",
        "#BF5AF2",
    ]
}

private extension Notification.Name {
    static let foliaPDFAnnotateSelection = Notification.Name("com.folia.pdf.annotateSelection")
    static let foliaPDFClearSelection = Notification.Name("com.folia.pdf.clearAnnotationSelection")
    static let foliaPDFRedrawAndSave = Notification.Name("com.folia.pdf.redrawAndSave")
}

// MARK: - Interactive PDFView with Click-to-Select, Delete Key, & Right-Click Annotation Deletion

@MainActor
protocol FoliaPDFAnnotationOwner: AnyObject {
    var hasSelectedPDFAnnotation: Bool { get }
}

private final class FoliaInteractivePDFView: PDFView, FoliaPDFAnnotationOwner {
    var hasSelectedPDFAnnotation: Bool { selectedAnnotationInfo != nil }
    var foliaDocumentID: String = ""
    var isEnglish: Bool = false
    var onAnnotationSelected: ((SelectedPDFAnnotation?) -> Void)?
    var onRequestDeleteSelected: ((SelectedPDFAnnotation) -> Void)?
    var onContextAnnotate: ((AnnotationKind) -> Void)?
    var onSelectionVisualChanged: (() -> Void)?

    private(set) var selectedPDFAnnotations: [PDFAnnotation] = []
    private(set) var selectedAnnotationInfo: SelectedPDFAnnotation?
    private var mouseDownPoint: CGPoint?

    override var acceptsFirstResponder: Bool { true }

    func clearAnnotationSelection(notify: Bool = true) {
        let hadSelection = !selectedPDFAnnotations.isEmpty || selectedAnnotationInfo != nil
        selectedPDFAnnotations = []
        selectedAnnotationInfo = nil
        if hadSelection {
            onSelectionVisualChanged?()
            if notify {
                onAnnotationSelected?(nil)
            }
        }
    }

    func redrawPDFCanvas() {
        needsDisplay = true
        documentView?.needsDisplay = true
        if let docView = documentView {
            for sub in docView.subviews {
                sub.needsDisplay = true
            }
        }
        onSelectionVisualChanged?()
    }

    // NOTE: Never override drawPage(_:to:) or drawPagePost(_:to:) on a @MainActor PDFView subclass!
    // PDFKit invokes those methods on background tile rendering queues, which triggers Swift 6's
    // MainActor executor assertion (_dispatch_assert_queue_fail). Selection outlines are rendered
    // strictly on the Main Thread via AnnotationSelectionOverlayView.

    override func mouseDown(with event: NSEvent) {
        mouseDownPoint = convert(event.locationInWindow, from: nil)
        super.mouseDown(with: event)
    }

    override func mouseUp(with event: NSEvent) {
        super.mouseUp(with: event)
        let upPoint = convert(event.locationInWindow, from: nil)
        let downPoint = mouseDownPoint ?? upPoint
        mouseDownPoint = nil

        let movedDistance = hypot(upPoint.x - downPoint.x, upPoint.y - downPoint.y)
        let hasTextSelection = !(currentSelection?.string?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        guard movedDistance <= 4.5, !hasTextSelection else {
            clearAnnotationSelection()
            return
        }

        if let hit = hitTestAnnotation(atViewPoint: upPoint) {
            selectHitAnnotation(hit.annotation, on: hit.page)
            window?.makeFirstResponder(self)
        } else {
            clearAnnotationSelection()
        }
    }

    override func keyDown(with event: NSEvent) {
        if let info = selectedAnnotationInfo {
            if event.keyCode == 51 || event.keyCode == 117 {
                // Backspace / Forward Delete removes selected highlight/underline/excerpt/note
                onRequestDeleteSelected?(info)
                clearAnnotationSelection(notify: false)
                return
            }
            if event.keyCode == 53 {
                clearAnnotationSelection()
                return
            }
        }
        super.keyDown(with: event)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let baseMenu = super.menu(for: event) ?? NSMenu()
        let viewPt = convert(event.locationInWindow, from: nil)

        if let hit = hitTestAnnotation(atViewPoint: viewPt) {
            selectHitAnnotation(hit.annotation, on: hit.page)
            let deleteItem = NSMenuItem(
                title: isEnglish ? "Delete Annotation" : "删除批注",
                action: #selector(handleContextDeleteAnnotation),
                keyEquivalent: ""
            )
            deleteItem.target = self
            deleteItem.image = NSImage(systemSymbolName: "trash", accessibilityDescription: nil)
            baseMenu.insertItem(deleteItem, at: 0)
            baseMenu.insertItem(.separator(), at: 1)
            return baseMenu
        }

        let hasTextSelection = !(currentSelection?.string?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        if hasTextSelection {
            let hlItem = NSMenuItem(
                title: isEnglish ? "Highlight Selection" : "高亮所选文本",
                action: #selector(handleContextHighlight),
                keyEquivalent: ""
            )
            hlItem.target = self
            hlItem.image = NSImage(systemSymbolName: "highlighter", accessibilityDescription: nil)

            let ulItem = NSMenuItem(
                title: isEnglish ? "Underline Selection" : "添加下划线",
                action: #selector(handleContextUnderline),
                keyEquivalent: ""
            )
            ulItem.target = self
            ulItem.image = NSImage(systemSymbolName: "underline", accessibilityDescription: nil)

            let noteItem = NSMenuItem(
                title: isEnglish ? "Add Text Note…" : "添加文本批注…",
                action: #selector(handleContextNote),
                keyEquivalent: ""
            )
            noteItem.target = self
            noteItem.image = NSImage(systemSymbolName: "note.text.badge.plus", accessibilityDescription: nil)

            baseMenu.insertItem(hlItem, at: 0)
            baseMenu.insertItem(ulItem, at: 1)
            baseMenu.insertItem(noteItem, at: 2)
            baseMenu.insertItem(.separator(), at: 3)
        }

        return baseMenu
    }

    @objc private func handleContextDeleteAnnotation() {
        guard let info = selectedAnnotationInfo else { return }
        onRequestDeleteSelected?(info)
        clearAnnotationSelection(notify: false)
    }

    @objc private func handleContextHighlight() {
        onContextAnnotate?(.highlight)
    }

    @objc private func handleContextUnderline() {
        onContextAnnotate?(.underline)
    }

    @objc private func handleContextNote() {
        onContextAnnotate?(.note)
    }

    private func hitTestAnnotation(atViewPoint viewPt: CGPoint) -> (annotation: PDFAnnotation, page: PDFPage)? {
        guard let page = page(for: viewPt, nearest: false) else { return nil }
        let pagePt = convert(viewPt, to: page)

        let editableTypes: Set<String> = ["Highlight", "Underline", "Square", "Text", "FreeText"]
        var bestMatch: PDFAnnotation?
        var bestArea = CGFloat.greatestFiniteMagnitude

        for ann in page.annotations {
            guard let type = ann.type, editableTypes.contains(type) else { continue }
            let dx: CGFloat = (type == "Underline") ? -3 : -4
            let dy: CGFloat = (type == "Underline") ? -7 : -4
            let hitRect = ann.bounds.insetBy(dx: dx, dy: dy)
            if hitRect.contains(pagePt) {
                let area = ann.bounds.width * ann.bounds.height
                if area < bestArea {
                    bestArea = area
                    bestMatch = ann
                }
            }
        }
        guard let bestMatch else { return nil }
        return (bestMatch, page)
    }

    private func selectHitAnnotation(_ hit: PDFAnnotation, on page: PDFPage) {
        guard let doc = document else { return }
        let pageIndex = doc.index(for: page)
        guard pageIndex != NSNotFound else { return }

        let annID = PDFEngine.annotationID(for: hit, on: page, pageIndex: pageIndex, documentID: foliaDocumentID)
        let kind: AnnotationKind
        switch hit.type ?? "" {
        case "Underline": kind = .underline
        case "Square": kind = .excerpt
        case "Text", "FreeText": kind = .note
        default: kind = .highlight
        }

        if let tag = hit.userName, tag.hasPrefix("Folia:") {
            selectedPDFAnnotations = page.annotations.filter { $0.userName == tag }
        } else {
            selectedPDFAnnotations = [hit]
        }

        let info = SelectedPDFAnnotation(annotationID: annID, pageIndex: pageIndex, kind: kind)
        selectedAnnotationInfo = info
        onSelectionVisualChanged?()
        onAnnotationSelected?(info)
    }
}

// MARK: - Main-Thread Annotation Selection Outline Overlay (100% Thread-Safe with PDFKit)

private final class AnnotationSelectionOverlayView: NSView {
    private let shapeLayer = CAShapeLayer()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        shapeLayer.fillColor = nil
        shapeLayer.strokeColor = NSColor.controlAccentColor.cgColor
        shapeLayer.lineWidth = 1.75
        shapeLayer.lineDashPattern = [4, 2.5]
        layer?.addSublayer(shapeLayer)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) not supported")
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func update(rects: [CGRect], strokeColor: NSColor) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        shapeLayer.strokeColor = strokeColor.cgColor
        if rects.isEmpty {
            shapeLayer.path = nil
        } else {
            let path = CGMutablePath()
            for r in rects {
                let inset = r.insetBy(dx: -2.5, dy: -2.5)
                path.addRoundedRect(in: inset, cornerWidth: 3, cornerHeight: 3)
            }
            shapeLayer.path = path
        }
        CATransaction.commit()
    }
}

// MARK: - Container View with Reliable Crosshair Region Selection Overlay

private final class RegionSelectionOverlayView: NSView {
    var onDragFinished: ((CGRect) -> Void)?
    private var dragOrigin: CGPoint?
    private var selectionLayer: CAShapeLayer?

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .crosshair)
    }

    override func mouseDown(with event: NSEvent) {
        wantsLayer = true
        let pt = convert(event.locationInWindow, from: nil)
        dragOrigin = pt
        selectionLayer?.removeFromSuperlayer()
        let layer = CAShapeLayer()
        layer.strokeColor = NSColor.controlAccentColor.cgColor
        layer.fillColor = NSColor.controlAccentColor.withAlphaComponent(0.16).cgColor
        layer.lineWidth = 1.5
        layer.lineDashPattern = [5, 3]
        self.layer?.addSublayer(layer)
        selectionLayer = layer
    }

    override func mouseDragged(with event: NSEvent) {
        guard let origin = dragOrigin else { return }
        let current = convert(event.locationInWindow, from: nil)
        let rect = CGRect(
            x: min(origin.x, current.x),
            y: min(origin.y, current.y),
            width: abs(current.x - origin.x),
            height: abs(current.y - origin.y)
        )
        selectionLayer?.path = CGPath(rect: rect, transform: nil)
    }

    override func mouseUp(with event: NSEvent) {
        guard let origin = dragOrigin else { return }
        let end = convert(event.locationInWindow, from: nil)
        selectionLayer?.removeFromSuperlayer()
        selectionLayer = nil
        dragOrigin = nil

        let rect = CGRect(
            x: min(origin.x, end.x),
            y: min(origin.y, end.y),
            width: abs(end.x - origin.x),
            height: abs(end.y - origin.y)
        )
        if rect.width > 10 && rect.height > 10 {
            onDragFinished?(rect)
        }
    }
}

private final class PDFHostContainerView: NSView {
    let pdfView = FoliaInteractivePDFView()
    let selectionOverlay = AnnotationSelectionOverlayView()
    let regionOverlay = RegionSelectionOverlayView()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        pdfView.translatesAutoresizingMaskIntoConstraints = false
        selectionOverlay.translatesAutoresizingMaskIntoConstraints = false
        regionOverlay.translatesAutoresizingMaskIntoConstraints = false
        regionOverlay.isHidden = true

        addSubview(pdfView)
        addSubview(selectionOverlay)
        addSubview(regionOverlay)
        NSLayoutConstraint.activate([
            pdfView.leadingAnchor.constraint(equalTo: leadingAnchor),
            pdfView.trailingAnchor.constraint(equalTo: trailingAnchor),
            pdfView.topAnchor.constraint(equalTo: topAnchor),
            pdfView.bottomAnchor.constraint(equalTo: bottomAnchor),
            selectionOverlay.leadingAnchor.constraint(equalTo: leadingAnchor),
            selectionOverlay.trailingAnchor.constraint(equalTo: trailingAnchor),
            selectionOverlay.topAnchor.constraint(equalTo: topAnchor),
            selectionOverlay.bottomAnchor.constraint(equalTo: bottomAnchor),
            regionOverlay.leadingAnchor.constraint(equalTo: leadingAnchor),
            regionOverlay.trailingAnchor.constraint(equalTo: trailingAnchor),
            regionOverlay.topAnchor.constraint(equalTo: topAnchor),
            regionOverlay.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) not supported")
    }

    override func layout() {
        super.layout()
        refreshSelectionOverlay()
    }

    func refreshSelectionOverlay() {
        let anns = pdfView.selectedPDFAnnotations
        guard !anns.isEmpty else {
            selectionOverlay.update(rects: [], strokeColor: .controlAccentColor)
            return
        }
        var rects: [CGRect] = []
        for ann in anns {
            guard let page = ann.page else { continue }
            let inPDFView = pdfView.convert(ann.bounds, from: page)
            let inOverlay = selectionOverlay.convert(inPDFView, from: pdfView)
            if inOverlay.intersects(selectionOverlay.bounds) {
                rects.append(inOverlay)
            }
        }
        selectionOverlay.update(rects: rects, strokeColor: .controlAccentColor)
    }
}

private struct PDFKitRepresentable: NSViewRepresentable {
    let documentID: String
    let fileURL: URL?
    let pdfDocument: PDFDocument
    let displayMode: PDFDisplayMode
    let activeTool: PDFToolMode
    let highlightColorHex: String
    let isEnglish: Bool
    let backdropColor: NSColor
    let zoomCommand: PDFZoomCommand?
    @Binding var navigateToPage: Int?
    let searchQuery: String?
    let onPageChanged: (Int) -> Void
    let onAnnotationCreated: (AnnotationItem) -> Void
    let onAnnotationSelected: (SelectedPDFAnnotation?) -> Void
    let onDeleteSelectedAnnotation: (SelectedPDFAnnotation) -> Void
    let onNoSelectionForTool: (PDFToolMode) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeNSView(context: Context) -> PDFHostContainerView {
        let host = PDFHostContainerView()
        let view = host.pdfView
        view.autoScales = true
        view.displayMode = displayMode
        view.displaysPageBreaks = true
        view.backgroundColor = backdropColor
        view.foliaDocumentID = documentID
        view.isEnglish = isEnglish
        view.document = pdfDocument

        view.onAnnotationSelected = { [weak coordinator = context.coordinator] sel in
            coordinator?.parent.onAnnotationSelected(sel)
        }
        view.onRequestDeleteSelected = { [weak coordinator = context.coordinator] sel in
            coordinator?.parent.onDeleteSelectedAnnotation(sel)
        }
        view.onContextAnnotate = { [weak coordinator = context.coordinator] kind in
            coordinator?.annotateCurrentSelection(
                kind: kind,
                colorHex: coordinator?.parent.highlightColorHex ?? "#FFD60A",
                allowEmptySelection: kind == .note,
                toggleModeIfEmpty: false
            )
        }
        view.onSelectionVisualChanged = { [weak host] in
            host?.refreshSelectionOverlay()
        }

        host.regionOverlay.isHidden = (activeTool != .regionExcerpt)
        host.regionOverlay.onDragFinished = { [weak coordinator = context.coordinator] viewRect in
            coordinator?.handleRegionExcerpt(viewRect: viewRect)
        }
        context.coordinator.hostView = host
        context.coordinator.startObserving()
        return host
    }

    func updateNSView(_ host: PDFHostContainerView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.syncDocumentObserversIfNeeded(for: documentID)
        let view = host.pdfView
        view.foliaDocumentID = documentID
        view.isEnglish = isEnglish

        if view.document !== pdfDocument {
            view.clearAnnotationSelection(notify: false)
            view.document = pdfDocument
            // Only toggle autoScales if it was previously disabled; setting it redundantly forces a double layout pass.
            if !view.autoScales {
                view.autoScales = true
            }
        }
        if view.displayMode != displayMode {
            view.displayMode = displayMode
        }
        if !view.backgroundColor.isEqual(backdropColor) {
            view.backgroundColor = backdropColor
        }

        let shouldShowOverlay = (activeTool == .regionExcerpt)
        if host.regionOverlay.isHidden == shouldShowOverlay {
            host.regionOverlay.isHidden = !shouldShowOverlay
            host.window?.invalidateCursorRects(for: host.regionOverlay)
        }

        if let cmd = zoomCommand, cmd != context.coordinator.lastZoomCommand {
            context.coordinator.lastZoomCommand = cmd
            switch cmd {
            case .zoomIn: view.zoomIn(nil)
            case .zoomOut: view.zoomOut(nil)
            case .autoFit: view.autoScales = true
            }
        }

        if let targetPage = navigateToPage,
           let page = pdfDocument.page(at: targetPage) {
            view.go(to: page)
            DispatchQueue.main.async {
                self.navigateToPage = nil
            }
        }

        if searchQuery != context.coordinator.lastSearchQuery {
            context.coordinator.lastSearchQuery = searchQuery
            if let q = searchQuery, !q.isEmpty {
                let matches = pdfDocument.findString(q, withOptions: .caseInsensitive)
                view.highlightedSelections = matches
                if let first = matches.first {
                    view.go(to: first)
                }
            } else {
                view.highlightedSelections = nil
            }
        }
    }

    @MainActor
    final class Coordinator: NSObject {
        var parent: PDFKitRepresentable
        weak var hostView: PDFHostContainerView?
        var lastZoomCommand: PDFZoomCommand?
        var lastSearchQuery: String?
        private var autoApplyTask: Task<Void, Never>?
        private var debouncedSaveTask: Task<Void, Never>?
        private var registeredDocumentID: String?
        private nonisolated(unsafe) var liveRegistryToken: UUID?
        private nonisolated(unsafe) var viewObservers: [NSObjectProtocol] = []
        private nonisolated(unsafe) var docObservers: [NSObjectProtocol] = []

        init(parent: PDFKitRepresentable) {
            self.parent = parent
        }

        deinit {
            for obs in viewObservers { NotificationCenter.default.removeObserver(obs) }
            for obs in docObservers { NotificationCenter.default.removeObserver(obs) }
            if let token = liveRegistryToken {
                Task { @MainActor in
                    LivePDFRegistry.shared.unregister(token)
                }
            }
        }

        func startObserving() {
            guard let pdfView = hostView?.pdfView else { return }

            let pageObs = NotificationCenter.default.addObserver(
                forName: .PDFViewPageChanged,
                object: pdfView,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    guard let self, let host = self.hostView else { return }
                    host.refreshSelectionOverlay()
                    let view = host.pdfView
                    guard let page = view.currentPage, let doc = view.document else { return }
                    let idx = doc.index(for: page)
                    if idx != NSNotFound {
                        self.parent.onPageChanged(idx)
                    }
                }
            }

            let scaleObs = NotificationCenter.default.addObserver(
                forName: .PDFViewScaleChanged,
                object: pdfView,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    self?.hostView?.refreshSelectionOverlay()
                }
            }

            if let scrollView = pdfView.subviews.compactMap({ $0 as? NSScrollView }).first {
                scrollView.contentView.postsBoundsChangedNotifications = true
                let scrollObs = NotificationCenter.default.addObserver(
                    forName: NSView.boundsDidChangeNotification,
                    object: scrollView.contentView,
                    queue: .main
                ) { [weak self] _ in
                    Task { @MainActor in
                        self?.hostView?.refreshSelectionOverlay()
                    }
                }
                viewObservers.append(scrollObs)
            }

            let selObs = NotificationCenter.default.addObserver(
                forName: .PDFViewSelectionChanged,
                object: pdfView,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    guard let self else { return }
                    let tool = self.parent.activeTool
                    guard tool == .highlight || tool == .underline else { return }
                    self.autoApplyTask?.cancel()
                    self.autoApplyTask = Task {
                        try? await Task.sleep(for: .milliseconds(320))
                        guard !Task.isCancelled else { return }
                        guard NSEvent.pressedMouseButtons == 0 else { return }
                        let kind: AnnotationKind = (tool == .highlight) ? .highlight : .underline
                        self.annotateCurrentSelection(
                            kind: kind,
                            colorHex: self.parent.highlightColorHex,
                            allowEmptySelection: false,
                            toggleModeIfEmpty: false
                        )
                    }
                }
            }

            viewObservers.append(contentsOf: [pageObs, scaleObs, selObs])
            syncDocumentObserversIfNeeded(for: parent.documentID)
        }

        /// Re-binds per-document observers & LivePDFRegistry cleanly when the PDFView is reused for another document.
        func syncDocumentObserversIfNeeded(for docID: String) {
            guard registeredDocumentID != docID else { return }
            registeredDocumentID = docID

            for obs in docObservers { NotificationCenter.default.removeObserver(obs) }
            docObservers.removeAll()
            if let oldToken = liveRegistryToken {
                LivePDFRegistry.shared.unregister(oldToken)
                liveRegistryToken = nil
            }

            let annObs = NotificationCenter.default.addObserver(
                forName: .foliaPDFAnnotateSelection,
                object: docID,
                queue: .main
            ) { [weak self] note in
                let kindRaw = note.userInfo?["kind"] as? String ?? "highlight"
                let colorHex = note.userInfo?["color"] as? String ?? "#FFD60A"
                let allowEmpty = (note.userInfo?["allowEmptySelection"] as? Bool) ?? false
                let toggleIfEmpty = (note.userInfo?["toggleModeIfEmpty"] as? Bool) ?? false
                Task { @MainActor in
                    self?.annotateCurrentSelection(
                        kind: AnnotationKind(rawValue: kindRaw) ?? .highlight,
                        colorHex: colorHex,
                        allowEmptySelection: allowEmpty,
                        toggleModeIfEmpty: toggleIfEmpty
                    )
                }
            }

            liveRegistryToken = LivePDFRegistry.shared.register(documentID: docID) { [weak self] item in
                guard let self,
                      let view = self.hostView?.pdfView,
                      let doc = view.document
                else { return }
                PDFEngine.removeAnnotation(item, from: doc, persistTo: nil)
                if view.selectedAnnotationInfo?.annotationID == item.id {
                    view.clearAnnotationSelection(notify: true)
                }
                view.redrawPDFCanvas()
                self.scheduleDiskWrite()
            }

            let clearSelObs = NotificationCenter.default.addObserver(
                forName: .foliaPDFClearSelection,
                object: docID,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    self?.hostView?.pdfView.clearAnnotationSelection(notify: false)
                }
            }

            let redrawSaveObs = NotificationCenter.default.addObserver(
                forName: .foliaPDFRedrawAndSave,
                object: docID,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    self?.hostView?.pdfView.redrawPDFCanvas()
                    self?.scheduleDiskWrite()
                }
            }

            docObservers.append(contentsOf: [annObs, clearSelObs, redrawSaveObs])
        }

        private func scheduleDiskWrite() {
            debouncedSaveTask?.cancel()
            debouncedSaveTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(160))
                guard !Task.isCancelled,
                      let self,
                      let url = self.parent.fileURL,
                      let doc = self.hostView?.pdfView.document
                else { return }
                // Serialize PDF bytes quickly and write to disk off the MainActor to prevent UI jank
                if let data = doc.dataRepresentation() {
                    await Task.detached(priority: .utility) {
                        try? data.write(to: url, options: .atomic)
                    }.value
                } else {
                    _ = doc.write(to: url)
                }
            }
        }

        func annotateCurrentSelection(
            kind: AnnotationKind,
            colorHex: String,
            allowEmptySelection: Bool,
            toggleModeIfEmpty: Bool
        ) {
            guard let view = hostView?.pdfView, let doc = view.document else { return }

            if let selection = view.currentSelection,
               let text = selection.string?.trimmingCharacters(in: .whitespacesAndNewlines),
               !text.isEmpty,
               let firstPage = selection.pages.first {
                let pageIndex = doc.index(for: firstPage)
                let rects: [AnnotationRect] = selection.selectionsByLine().compactMap { line in
                    guard let page = line.pages.first, doc.index(for: page) == pageIndex else { return nil }
                    let b = line.bounds(for: page)
                    return AnnotationRect(x: Double(b.origin.x), y: Double(b.origin.y), width: Double(b.width), height: Double(b.height))
                }
                let item = AnnotationItem(
                    documentID: parent.documentID,
                    kind: kind,
                    pageIndex: pageIndex,
                    bounds: rects,
                    selectedText: text,
                    noteText: kind == .note ? "" : nil,
                    colorHex: colorHex
                )
                parent.onAnnotationCreated(item)
                view.clearSelection()
                return
            }

            if allowEmptySelection && kind == .note {
                let currentPage = view.currentPage.map { doc.index(for: $0) } ?? 0
                let item = AnnotationItem(
                    documentID: parent.documentID,
                    kind: .note,
                    pageIndex: max(0, currentPage),
                    bounds: [AnnotationRect(x: 48, y: 680, width: 24, height: 24)],
                    selectedText: "",
                    noteText: "",
                    colorHex: colorHex
                )
                parent.onAnnotationCreated(item)
                return
            }

            if toggleModeIfEmpty {
                let mode: PDFToolMode = (kind == .underline) ? .underline : .highlight
                parent.onNoSelectionForTool(mode)
            }
        }

        func handleRegionExcerpt(viewRect: CGRect) {
            guard let view = hostView?.pdfView, let doc = view.document else { return }
            let center = CGPoint(x: viewRect.midX, y: viewRect.midY)
            guard let page = view.page(for: center, nearest: true) else { return }
            let pageIndex = doc.index(for: page)
            let pageRect = view.convert(viewRect, to: page)
            let capturedText = page.selection(for: pageRect)?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let item = AnnotationItem(
                documentID: parent.documentID,
                kind: .excerpt,
                pageIndex: pageIndex,
                bounds: [AnnotationRect(
                    x: Double(pageRect.origin.x),
                    y: Double(pageRect.origin.y),
                    width: Double(pageRect.width),
                    height: Double(pageRect.height)
                )],
                selectedText: capturedText.isEmpty ? "[区域摘录]" : capturedText,
                noteText: nil,
                colorHex: parent.highlightColorHex
            )
            parent.onAnnotationCreated(item)
        }
    }
}
