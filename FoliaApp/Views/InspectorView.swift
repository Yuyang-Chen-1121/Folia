import FoliaCore
import FoliaReader
import SwiftUI

struct InspectorView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Binding var panelWidth: CGFloat
    @State private var activeTab: InspectorTab = .metadata
    @State private var dragStartWidth: CGFloat?
    @State private var isResizeHovered = false

    enum InspectorTab: String, CaseIterable, Identifiable {
        case metadata
        case annotations
        case links
        var id: String { rawValue }

        func title(english: Bool, format: DocumentFormat?) -> String {
            switch self {
            case .metadata:
                if format == .markdown || format == .txt {
                    return english ? "Info" : "文档信息"
                }
                return english ? "Metadata" : "元数据"
            case .annotations:
                return english ? "Annotations" : "批注"
            case .links:
                return english ? "Links" : "关联"
            }
        }
    }

    private func availableTabs(for doc: Document?) -> [InspectorTab] {
        guard let doc else { return InspectorTab.allCases }
        if doc.fileFormat == .markdown || doc.fileFormat == .txt {
            return [.metadata, .links]
        }
        return [.metadata, .annotations, .links]
    }

    var body: some View {
        let tabs = availableTabs(for: appState.selectedDocument)
        let palette = appState.theme
        let isDark = appState.resolvedColorScheme == .dark
        let panelShape = RoundedRectangle(cornerRadius: 16, style: .continuous)

        ZStack(alignment: .leading) {
            // Seamless full-window continuous backdrop in the outer 8pt margin (ZERO divider seam, ZERO opaque block!)
            FoliaWindowAlignedSkinBackdrop(
                palette: palette,
                isDark: isDark,
                isEnabled: appState.settings.themeSkinEnabled,
                prominence: .full,
                fallbackColor: palette.resolvedCanvasColor(isDark: isDark)
            )
            .ignoresSafeArea()

            // Floating Rounded Translucent Liquid Glass Panel — 100% symmetrical to left Sidebar
            // (exact same top y = 8pt, bottom H - 8pt, 16pt corner radius, and identical glass translucency!)
            VStack(spacing: 0) {
                HStack {
                    Picker("", selection: $activeTab) {
                        ForEach(tabs) { tab in
                            Text(tab.title(english: appState.isEnglish, format: appState.selectedDocument?.fileFormat))
                                .tag(tab)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                }
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity)
                .frame(height: 44)

                FoliaHairlineDivider(isDark: isDark)

                if let doc = appState.selectedDocument {
                    switch activeTab {
                    case .metadata:
                        FormatAwareMetadataTab(document: doc)
                    case .annotations:
                        AnnotationsInspectorTab(document: doc)
                    case .links:
                        LinksInspectorTab(document: doc)
                    }
                } else {
                    Text(appState.tr("未选中文档", "No Selection"))
                        .font(FoliaType.control)
                        .foregroundStyle(.tertiary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .background {
                // Identical frosted Liquid Glass stack to SidebarView so left & right panels match 1:1!
                if appState.settings.themeSkinEnabled {
                    ZStack {
                        FoliaWindowAlignedSkinBackdrop(
                            palette: palette,
                            isDark: isDark,
                            isEnabled: true,
                            prominence: .full
                        )
                        if !reduceTransparency {
                            Rectangle()
                                .fill(.ultraThinMaterial)
                                .opacity(isDark ? 0.54 : 0.46)
                        }
                        palette.resolvedCardColor(isDark: isDark)
                            .opacity(isDark ? 0.14 : 0.22)
                        LinearGradient(
                            colors: [
                                Color.white.opacity(isDark ? 0.07 : 0.34),
                                Color.clear,
                            ],
                            startPoint: .top,
                            endPoint: .center
                        )
                    }
                } else if !reduceTransparency && !palette.usesCustomCanvas {
                    ZStack {
                        FoliaVibrancyBackdrop(material: .sidebar, blendingMode: .behindWindow)
                        palette.resolvedSidebarColor(isDark: isDark).opacity(0.45)
                    }
                } else {
                    palette.resolvedSidebarColor(isDark: isDark)
                }
            }
            .clipShape(panelShape)
            .overlay(
                FoliaGlassSpecularBorder(
                    cornerRadius: 16,
                    isDark: isDark,
                    isActive: false,
                    accentColor: palette.accentColor,
                    lineWidth: 0.9
                )
            )
            .shadow(color: .black.opacity(isDark ? 0.22 : 0.04), radius: 2, x: 0, y: 1)
            .shadow(color: .black.opacity(isDark ? 0.34 : 0.09), radius: 12, x: 0, y: 4)
            .padding(.top, 8)
            .padding(.leading, 4)
            .padding(.trailing, 8)
            .padding(.bottom, 8)

            // Invisible-at-rest leading-edge resize handle (shows subtle accent indicator ONLY on hover)
            ZStack {
                Rectangle()
                    .fill(isResizeHovered ? palette.accentColor.opacity(0.55) : Color.clear)
                    .frame(width: 2)
                    .padding(.vertical, 24)
            }
            .frame(width: 6)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .onHover { hovering in
                isResizeHovered = hovering
                if hovering {
                    NSCursor.resizeLeftRight.push()
                } else {
                    NSCursor.pop()
                }
            }
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { value in
                        if dragStartWidth == nil {
                            dragStartWidth = panelWidth
                        }
                        let proposed = (dragStartWidth ?? panelWidth) - value.translation.width
                        panelWidth = min(max(proposed, 276), 540)
                    }
                    .onEnded { _ in
                        dragStartWidth = nil
                    }
            )
        }
        .frame(width: panelWidth)
        .ignoresSafeArea(.container, edges: .top)
        .onChange(of: appState.selectedDocumentID) { _, _ in
            if let doc = appState.selectedDocument,
               (doc.fileFormat == .markdown || doc.fileFormat == .txt),
               activeTab == .annotations {
                activeTab = .metadata
            }
        }
    }
}

// MARK: - Format-Specific Metadata Inspector (PDF Paper / E-Book / Markdown Note / Plain Text)

private struct FormatAwareMetadataTab: View {
    @Environment(AppState.self) private var appState
    let document: Document

    @State private var title: String = ""
    @State private var authorsText: String = ""
    @State private var venue: String = ""
    @State private var yearText: String = ""
    @State private var doi: String = ""
    @State private var arxivID: String = ""
    @State private var isbn: String = ""
    @State private var citeKey: String = ""
    @State private var abstractText: String = ""

    // Text/Markdown quick stats
    @State private var wordCount: Int = 0
    @State private var charCount: Int = 0
    @State private var lineCount: Int = 0
    @State private var headingCount: Int = 0

    private var isAcademicPDF: Bool { document.fileFormat == .pdf }
    private var isEbook: Bool { document.fileFormat.isEbook }
    private var isEditableText: Bool { document.fileFormat.isEditableText }

    var body: some View {
        let palette = appState.theme
        let isDark = appState.resolvedColorScheme == .dark

        ZStack(alignment: .top) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    // Clean aligned document type header
                    HStack(alignment: .center, spacing: 9) {
                        FormatBadge(format: document.fileFormat)
                        Text(formatCategoryLabel)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.primary)
                        Spacer()
                        if isEditableText {
                            Button {
                                saveMetadata(applyRename: false)
                            } label: {
                                Label(appState.tr("保存", "Save"), systemImage: "checkmark")
                                    .font(.system(size: 13, weight: .semibold))
                            }
                            .buttonStyle(FoliaHoverPillButtonStyle(accentColor: palette.accentColor, prominent: true))
                        }
                    }
                    .padding(.horizontal, 2)

                    if isAcademicPDF || isEbook {
                        // Dedicated Area 1: Metadata Actions
                        VStack(alignment: .leading, spacing: 9) {
                            Text(appState.tr("操作", "Actions"))
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.secondary)

                            HStack(spacing: 8) {
                                Button {
                                    saveMetadata(applyRename: false)
                                } label: {
                                    Label(appState.tr("保存", "Save"), systemImage: "checkmark")
                                        .font(.system(size: 13, weight: .semibold))
                                        .frame(maxWidth: .infinity)
                                }
                                .buttonStyle(FoliaHoverPillButtonStyle(accentColor: palette.accentColor, prominent: true))

                                Button {
                                    Task { await appState.enrichMetadataNow(for: document) }
                                } label: {
                                    Label(appState.tr("自动抓取", "Fetch"), systemImage: "wand.and.stars")
                                        .font(.system(size: 13, weight: .medium))
                                        .frame(maxWidth: .infinity)
                                }
                                .buttonStyle(FoliaHoverPillButtonStyle(accentColor: palette.accentColor))
                            }

                            Button {
                                saveMetadata(applyRename: true)
                            } label: {
                                Label(appState.tr("保存并重命名", "Save & Rename"), systemImage: "pencil.line")
                                    .font(.system(size: 13, weight: .medium))
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(FoliaHoverPillButtonStyle(accentColor: palette.accentColor))
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            FoliaGlassCardSurface(palette: palette, isDark: isDark, cornerRadius: 12, translucentOverSkin: appState.settings.themeSkinEnabled)
                        )

                        // Dedicated Area 2: Quick Citation Export
                        VStack(alignment: .leading, spacing: 9) {
                            Text(appState.tr("引用", "Citations"))
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.secondary)

                            LazyVGrid(
                                columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)],
                                spacing: 8
                            ) {
                                ForEach(CitationStyle.allCases) { style in
                                    Button {
                                        appState.copyCitation(for: document, style: style)
                                    } label: {
                                        Text(style.rawValue)
                                            .font(.system(size: 12.5, weight: .medium))
                                            .frame(maxWidth: .infinity)
                                    }
                                    .buttonStyle(FoliaHoverPillButtonStyle(accentColor: palette.accentColor))
                                }
                            }
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            FoliaGlassCardSurface(palette: palette, isDark: isDark, cornerRadius: 12, translucentOverSkin: appState.settings.themeSkinEnabled)
                        )
                    }

                    // Dedicated Area 3: Format-Tailored Metadata Fields
                    VStack(alignment: .leading, spacing: 12) {
                        if isAcademicPDF {
                            pdfMetadataFields
                        } else if isEbook {
                            ebookMetadataFields
                        } else {
                            noteOrTextMetadataFields
                        }
                    }
                    .padding(13)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        FoliaGlassCardSurface(palette: palette, isDark: isDark, cornerRadius: 12, translucentOverSkin: appState.settings.themeSkinEnabled)
                    )

                    // Compact File Info Footer
                    fileMetadataSection
                }
                .padding(14)
            }
        }
        .onAppear { syncFromDocument() }
        .onChange(of: document.id) { _, _ in syncFromDocument() }
        .onChange(of: document.updatedAt) { _, _ in syncFromDocument() }
    }

    private var formatCategoryLabel: String {
        switch document.fileFormat {
        case .pdf: return appState.tr("学术文献", "Academic Paper")
        case .markdown: return appState.tr("Markdown 笔记", "Markdown Note")
        case .txt: return appState.tr("纯文本文档", "Plain Text")
        case .epub, .mobi, .azw: return appState.tr("电子书籍", "E-Book")
        }
    }

    @ViewBuilder
    private var pdfMetadataFields: some View {
        Group {
            labeledField(appState.tr("标题", "Title")) {
                TextField("", text: $title, axis: .vertical)
                    .font(.system(size: 13.5))
                    .textFieldStyle(.roundedBorder)
            }
            labeledField(appState.tr("作者", "Authors")) {
                TextField("", text: $authorsText)
                    .font(.system(size: 13.5))
                    .textFieldStyle(.roundedBorder)
            }
            HStack(spacing: 8) {
                labeledField(appState.tr("期刊 / 会议", "Venue")) {
                    TextField("", text: $venue)
                        .font(.system(size: 13.5))
                        .textFieldStyle(.roundedBorder)
                }
                labeledField(appState.tr("年份", "Year")) {
                    TextField("", text: $yearText)
                        .font(.system(size: 13.5).monospacedDigit())
                        .textFieldStyle(.roundedBorder)
                }
                .frame(width: 78)
            }
            HStack(spacing: 8) {
                labeledField("DOI") {
                    TextField("", text: $doi)
                        .font(.system(size: 13.5))
                        .textFieldStyle(.roundedBorder)
                }
                labeledField("arXiv") {
                    TextField("", text: $arxivID)
                        .font(.system(size: 13.5))
                        .textFieldStyle(.roundedBorder)
                }
            }
            labeledField(appState.tr("引用键", "Cite Key")) {
                TextField("", text: $citeKey)
                    .font(.system(size: 13.5).monospaced())
                    .textFieldStyle(.roundedBorder)
            }
            labeledField(appState.tr("摘要", "Abstract")) {
                TextEditor(text: $abstractText)
                    .font(.system(size: 13))
                    .frame(height: 98)
                    .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(.quaternary))
            }
            if let count = document.citationCount {
                HStack {
                    Text(appState.tr("引用量", "Citations"))
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("\(count)")
                        .font(.system(size: 14, weight: .semibold).monospacedDigit())
                }
            }
        }
    }

    @ViewBuilder
    private var ebookMetadataFields: some View {
        Group {
            labeledField(appState.tr("书名", "Title")) {
                TextField("", text: $title, axis: .vertical)
                    .font(.system(size: 13.5))
                    .textFieldStyle(.roundedBorder)
            }
            labeledField(appState.tr("作者", "Authors")) {
                TextField("", text: $authorsText)
                    .font(.system(size: 13.5))
                    .textFieldStyle(.roundedBorder)
            }
            HStack(spacing: 8) {
                labeledField(appState.tr("出版社", "Publisher")) {
                    TextField("", text: $venue)
                        .font(.system(size: 13.5))
                        .textFieldStyle(.roundedBorder)
                }
                labeledField(appState.tr("年份", "Year")) {
                    TextField("", text: $yearText)
                        .font(.system(size: 13.5).monospacedDigit())
                        .textFieldStyle(.roundedBorder)
                }
                .frame(width: 78)
            }
            labeledField("ISBN") {
                TextField("", text: $isbn)
                    .font(.system(size: 13.5).monospacedDigit())
                    .textFieldStyle(.roundedBorder)
            }
            labeledField(appState.tr("简介", "Synopsis")) {
                TextEditor(text: $abstractText)
                    .font(.system(size: 13))
                    .frame(height: 100)
                    .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(.quaternary))
            }
        }
    }

    @ViewBuilder
    private var noteOrTextMetadataFields: some View {
        Group {
            labeledField(appState.tr("名称", "Title")) {
                TextField("", text: $title)
                    .font(.system(size: 13.5))
                    .textFieldStyle(.roundedBorder)
            }

            // Live writing statistics card
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                statTile(label: appState.tr("字符数", "Characters"), value: "\(charCount)")
                statTile(label: appState.tr("行数", "Lines"), value: "\(lineCount)")
                if document.fileFormat == .markdown {
                    statTile(label: appState.tr("标题节数", "Headings"), value: "\(headingCount)")
                    statTile(label: appState.tr("引用文献", "Citations"), value: "\(appState.selectedOutgoingLinks.count)")
                } else {
                    statTile(label: appState.tr("词数", "Words"), value: "\(wordCount)")
                    statTile(label: appState.tr("文件大小", "Size"), value: ByteCountFormatter.string(fromByteCount: document.fileSize, countStyle: .file))
                }
            }

            VStack(spacing: 6) {
                HStack {
                    Text(appState.tr("创建时间", "Created"))
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(document.addedAt.formatted(date: .abbreviated, time: .shortened))
                        .font(.system(size: 12.5).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                HStack {
                    Text(appState.tr("最后修改", "Modified"))
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(document.updatedAt.formatted(date: .abbreviated, time: .shortened))
                        .font(.system(size: 12.5).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            .padding(9)
            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))

            labeledField(appState.tr("备注", "Notes")) {
                TextEditor(text: $abstractText)
                    .font(.system(size: 13))
                    .frame(height: 90)
                    .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(.quaternary))
            }
        }
    }

    private func statTile(label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 15, weight: .semibold).monospacedDigit())
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8))
    }

    @ViewBuilder
    private var fileMetadataSection: some View {
        HStack(spacing: 8) {
            Image(systemName: "folder")
                .font(.system(size: 12))
                .foregroundStyle(.tertiary)
            Text(document.fileRelPath)
                .font(.system(size: 12).monospaced())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
            Spacer(minLength: 4)
            Text(ByteCountFormatter.string(fromByteCount: document.fileSize, countStyle: .file))
                .font(.system(size: 12).monospacedDigit())
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 4)
    }

    private func syncFromDocument() {
        title = document.title
        authorsText = document.authors.joined(separator: ", ")
        venue = document.venue ?? ""
        yearText = document.year.map(String.init) ?? ""
        doi = document.doi ?? ""
        arxivID = document.arxivID ?? ""
        isbn = document.isbn ?? ""
        citeKey = document.citeKey
        abstractText = document.abstractText ?? ""

        if isEditableText, let url = appState.libraryManager?.paths.resolveRelativePath(document.fileRelPath) {
            Task.detached(priority: .utility) {
                let raw = (try? PlainTextEngine.read(url: url).text) ?? ""
                let chars = raw.count
                let lines = raw.isEmpty ? 0 : raw.components(separatedBy: "\n").count
                let words = raw.split { $0.isWhitespace || $0.isNewline }.count
                let heads = MarkdownEngine.extractHeadings(from: raw).count
                await MainActor.run {
                    self.charCount = chars
                    self.lineCount = lines
                    self.wordCount = words
                    self.headingCount = heads
                }
            }
        }
    }

    private func saveMetadata(applyRename: Bool) {
        var copy = document
        copy.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if isAcademicPDF || isEbook {
            copy.authors = authorsText
                .split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            copy.venue = venue.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
            copy.year = Int(yearText.trimmingCharacters(in: .whitespaces))
            copy.doi = doi.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
            copy.arxivID = arxivID.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
            copy.isbn = isbn.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
            let cleanKey = citeKey.trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleanKey.isEmpty { copy.citeKey = cleanKey }
        }
        copy.abstractText = abstractText.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        copy.metadataStatus = .manual

        Task { await appState.updateDocumentMetadata(copy, applyAutoRename: applyRename) }
    }

    @ViewBuilder
    private func labeledField<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label)
                .font(.system(size: 12.5, weight: .semibold))
                .tracking(0.15)
                .foregroundStyle(.secondary)
            content()
        }
    }
}

private struct AnnotationsInspectorTab: View {
    @Environment(AppState.self) private var appState
    let document: Document

    var body: some View {
        if appState.selectedAnnotations.isEmpty {
            VStack(spacing: 8) {
                Image(systemName: "highlighter")
                    .font(.system(size: 28, weight: .ultraLight))
                    .foregroundStyle(.tertiary)
                Text(appState.tr("暂无批注", "No Annotations"))
                    .font(FoliaType.control)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            List {
                ForEach(appState.selectedAnnotations) { ann in
                    let isAnnSelected = appState.selectedAnnotationID == ann.id
                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            RoundedRectangle(cornerRadius: 2)
                                .fill(Color(hex: ann.colorHex))
                                .frame(width: 4, height: 14)
                            Text(appState.tr(
                                "第 \(ann.pageIndex + 1) 页 · \(localizedKind(ann.kind, english: false))",
                                "Page \(ann.pageIndex + 1) · \(localizedKind(ann.kind, english: true))"
                            ))
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button {
                                Task { await appState.deleteAnnotation(ann) }
                            } label: {
                                Image(systemName: "trash")
                                    .font(.system(size: 12))
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(FoliaHoverIconButtonStyle(accentColor: .red, size: 22, cornerRadius: 6))
                        }

                        if !ann.selectedText.isEmpty {
                            Text("“\(ann.selectedText)”")
                                .font(.system(size: 13))
                                .lineLimit(4)
                        }

                        if let note = ann.noteText, !note.isEmpty {
                            Text(note)
                                .font(.system(size: 12.5))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .background(
                        isAnnSelected ? appState.theme.accentColor.opacity(0.12) : Color.clear,
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(isAnnSelected ? appState.theme.accentColor.opacity(0.55) : Color.clear, lineWidth: 1)
                    )
                    .foliaInteractiveRow(cornerRadius: 8, tint: appState.theme.accentColor)
                    .listRowBackground(Color.clear)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        appState.selectedAnnotationID = ann.id
                        appState.activeDeleteScope = .annotations
                        NSApp.keyWindow?.makeFirstResponder(nil)
                        appState.pendingJumpTarget = JumpTarget(documentID: document.id, pageIndex: ann.pageIndex)
                    }
                }
            }
            .listStyle(.inset)
            .scrollContentBackground(.hidden)
        }
    }

    private func localizedKind(_ kind: AnnotationKind, english: Bool) -> String {
        switch kind {
        case .highlight: return english ? "Highlight" : "高亮"
        case .underline: return english ? "Underline" : "下划线"
        case .note: return english ? "Note" : "批注"
        case .excerpt: return english ? "Excerpt" : "区域摘录"
        }
    }
}

private struct LinksInspectorTab: View {
    @Environment(AppState.self) private var appState
    let document: Document

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(appState.tr("双向关联与笔记", "Bidirectional Links"))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    Task { await appState.createNewMarkdownNote(linkedTo: document) }
                } label: {
                    Label(appState.tr("新建笔记", "New Note"), systemImage: "plus")
                        .font(.system(size: 12.5, weight: .medium))
                }
                .buttonStyle(FoliaHoverPillButtonStyle(accentColor: appState.theme.accentColor))
            }
            .padding(10)

            Divider()

            if appState.selectedIncomingLinks.isEmpty && appState.selectedOutgoingLinks.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "link")
                        .font(.system(size: 28, weight: .ultraLight))
                        .foregroundStyle(.tertiary)
                    Text(appState.tr("暂无关联", "No Links"))
                        .font(FoliaType.control)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    if !appState.selectedIncomingLinks.isEmpty {
                        Section(appState.tr("反向引用", "Backlinks")) {
                            ForEach(appState.selectedIncomingLinks, id: \.link.id) { pair in
                                Button {
                                    appState.openInSplitView(pair.source)
                                } label: {
                                    HStack {
                                        Image(systemName: pair.source.fileFormat.symbolName)
                                            .foregroundStyle(.blue)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(pair.source.title)
                                                .font(.system(size: 13, weight: .medium))
                                                .lineLimit(1)
                                            Text(pair.link.rawSyntax)
                                                .font(.system(size: 11.5).monospaced())
                                                .foregroundStyle(.tertiary)
                                                .lineLimit(1)
                                        }
                                        Spacer()
                                        Image(systemName: "rectangle.split.2x1")
                                            .font(.system(size: 12))
                                            .foregroundStyle(.secondary)
                                    }
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 5)
                                }
                                .buttonStyle(FoliaHoverRowButtonStyle(cornerRadius: 7, accentColor: appState.theme.accentColor))
                                .listRowBackground(Color.clear)
                            }
                        }
                    }

                    if !appState.selectedOutgoingLinks.isEmpty {
                        Section(appState.tr("本文引用的文献", "Outgoing References")) {
                            ForEach(appState.selectedOutgoingLinks, id: \.link.id) { pair in
                                Button {
                                    let page = pair.link.anchorPage.map { max(0, $0 - 1) }
                                    appState.openInSplitView(pair.target, jumpPage: page)
                                } label: {
                                    HStack {
                                        Image(systemName: pair.target.fileFormat.symbolName)
                                            .foregroundStyle(.red)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(pair.target.title)
                                                .font(.system(size: 13, weight: .medium))
                                                .lineLimit(1)
                                            if let p = pair.link.anchorPage {
                                                Text(appState.tr("第 \(p) 页", "Page \(p)"))
                                                    .font(.system(size: 12))
                                                    .foregroundStyle(.secondary)
                                            }
                                        }
                                        Spacer()
                                        Image(systemName: "rectangle.split.2x1")
                                            .font(.system(size: 12))
                                            .foregroundStyle(.secondary)
                                    }
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 5)
                                }
                                .buttonStyle(FoliaHoverRowButtonStyle(cornerRadius: 7, accentColor: appState.theme.accentColor))
                                .listRowBackground(Color.clear)
                            }
                        }
                    }
                }
                .listStyle(.inset)
                .scrollContentBackground((appState.theme.usesCustomCanvas || appState.settings.themeSkinEnabled) ? .hidden : .automatic)
            }
        }
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
