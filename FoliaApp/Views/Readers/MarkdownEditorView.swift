import AppKit
import FoliaCore
import FoliaReader
import SwiftUI
import WebKit

private enum MarkdownViewMode: String, CaseIterable, Identifiable {
    case edit
    case split
    case preview

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .edit: return "square.and.pencil"
        case .split: return "rectangle.split.2x1"
        case .preview: return "eye"
        }
    }

    func title(english: Bool) -> String {
        switch self {
        case .edit: return english ? "Edit" : "编辑"
        case .split: return english ? "Split" : "对照"
        case .preview: return english ? "Preview" : "预览"
        }
    }
}

// MARK: - Zero-Jitter Bidirectional Scroll Sync Bridge (Editor <-> Preview)

@MainActor
private final class MarkdownScrollSyncBridge {
    weak var editorScrollView: NSScrollView?
    weak var previewWebView: WKWebView?

    private var lastEditorDrive: CFAbsoluteTime = 0
    private var lastPreviewDrive: CFAbsoluteTime = 0
    private let lockWindow: CFAbsoluteTime = 0.14

    func editorDidScroll(ratio: Double) {
        let now = CFAbsoluteTimeGetCurrent()
        guard now - lastPreviewDrive > lockWindow else { return }
        lastEditorDrive = now
        let clamped = min(max(ratio, 0), 1)
        previewWebView?.evaluateJavaScript("window.__foliaSyncScroll && window.__foliaSyncScroll(\(clamped));", completionHandler: nil)
    }

    func previewDidScroll(ratio: Double) {
        let now = CFAbsoluteTimeGetCurrent()
        guard now - lastEditorDrive > lockWindow else { return }
        lastPreviewDrive = now
        guard let scrollView = editorScrollView, let docView = scrollView.documentView else { return }
        let clamped = min(max(ratio, 0), 1)
        let maxScroll = max(docView.bounds.height - scrollView.contentView.bounds.height, 0)
        let targetY = CGFloat(clamped) * maxScroll
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: targetY))
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    func scrollToHeading(slug: String) {
        guard !slug.isEmpty,
              let data = try? JSONSerialization.data(withJSONObject: [slug]),
              let jsonArr = String(data: data, encoding: .utf8) else { return }
        previewWebView?.evaluateJavaScript(
            "window.__foliaScrollToId && window.__foliaScrollToId((\(jsonArr))[0]);",
            completionHandler: nil
        )
    }
}

struct MarkdownEditorContainerView: View {
    @Environment(AppState.self) private var appState
    let document: Document

    @State private var text: String = ""
    @State private var headings: [MarkdownHeading] = []
    @State private var showOutline = false
    @State private var outlineWidth: CGFloat = 250
    @State private var scrollToOffset: Int?
    @State private var saveTask: Task<Void, Never>?
    @State private var lastSavedAt: Date?
    @State private var hasUnsavedChanges = false
    @State private var isLoaded = false
    @State private var showCitePopover = false
    @State private var pendingInsertion: PendingMarkdownInsertion?
    @State private var scrollSync = MarkdownScrollSyncBridge()

    private var viewMode: MarkdownViewMode {
        MarkdownViewMode(rawValue: appState.markdownViewMode(for: document.id)) ?? .edit
    }

    private var viewModeBinding: Binding<MarkdownViewMode> {
        Binding(
            get: { viewMode },
            set: { appState.setMarkdownViewMode($0.rawValue, for: document.id) }
        )
    }

    private var fileURL: URL? {
        appState.libraryManager?.paths.resolveRelativePath(document.fileRelPath)
    }

    var body: some View {
        VStack(spacing: 0) {
            // Compact Markdown toolbar
            HStack(spacing: 8) {
                Button {
                    withAnimation(FoliaMotion.snappy()) { showOutline.toggle() }
                } label: {
                    Image(systemName: "list.bullet.indent")
                        .foregroundStyle(showOutline ? appState.theme.accentColor : Color.primary)
                }
                .buttonStyle(FoliaHoverIconButtonStyle(isActive: showOutline, accentColor: appState.theme.accentColor, size: 26))
                .help(appState.tr("大纲目录", "Outline"))

                Divider().frame(height: 14)

                if viewMode != .preview {
                    Button { insertAtCursor("## ") } label: { Text("H2").font(.caption.bold()) }
                        .buttonStyle(FoliaHoverIconButtonStyle(accentColor: appState.theme.accentColor, size: 26))
                        .help(appState.tr("二级标题", "Heading 2"))
                    Button { insertAtCursor("**粗体**") } label: { Image(systemName: "bold") }
                        .buttonStyle(FoliaHoverIconButtonStyle(accentColor: appState.theme.accentColor, size: 26))
                        .help(appState.tr("加粗", "Bold"))
                    Button { insertAtCursor("*斜体*") } label: { Image(systemName: "italic") }
                        .buttonStyle(FoliaHoverIconButtonStyle(accentColor: appState.theme.accentColor, size: 26))
                        .help(appState.tr("斜体", "Italic"))
                    Button { insertAtCursor("$E = mc^2$") } label: { Image(systemName: "function") }
                        .buttonStyle(FoliaHoverIconButtonStyle(accentColor: appState.theme.accentColor, size: 26))
                        .help(appState.tr("LaTeX 公式", "LaTeX Math"))
                    Button { insertAtCursor("\n```swift\n\n```\n") } label: { Image(systemName: "chevron.left.forwardslash.chevron.right") }
                        .buttonStyle(FoliaHoverIconButtonStyle(accentColor: appState.theme.accentColor, size: 26))
                        .help(appState.tr("代码块", "Code Block"))

                    Divider().frame(height: 14)

                    Button {
                        showCitePopover.toggle()
                    } label: {
                        Label(appState.tr("引用文献", "Cite"), systemImage: "link")
                            .font(.caption.weight(.medium))
                    }
                    .buttonStyle(FoliaHoverPillButtonStyle(accentColor: appState.theme.accentColor))
                    .help(appState.tr("插入可编辑双向文献链接", "Insert Editable Bidirectional Citation"))
                    .popover(isPresented: $showCitePopover, arrowEdge: .bottom) {
                        CitationPickerPopover(
                            currentDocumentID: document.id,
                            currentGroupDocuments: appState.filteredDocuments.filter { $0.id != document.id && !$0.isTrashed },
                            isEnglish: appState.isEnglish,
                            fetchAllDocuments: {
                                await appState.fetchAllLibraryDocuments().filter { $0.id != document.id && !$0.isTrashed }
                            },
                            onInsert: { targetDoc, customLabel, pageNumber in
                                let cleanLabel = customLabel
                                    .trimmingCharacters(in: .whitespacesAndNewlines)
                                    .replacingOccurrences(of: "[", with: "(")
                                    .replacingOccurrences(of: "]", with: ")")
                                let finalLabel = cleanLabel.isEmpty ? targetDoc.title : cleanLabel
                                let pageSuffix = pageNumber.map { "#p\($0)" } ?? ""
                                insertAtCursor("[\(finalLabel)](folia://doc/\(targetDoc.id)\(pageSuffix))")
                                showCitePopover = false
                            }
                        )
                    }
                }

                Spacer()

                if hasUnsavedChanges {
                    Button {
                        saveNow()
                    } label: {
                        HStack(spacing: 5) {
                            Circle()
                                .fill(Color.orange)
                                .frame(width: 6, height: 6)
                            Text(appState.tr("保存", "Save"))
                                .font(.caption.weight(.medium))
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(appState.theme.accentColor.opacity(0.14), in: Capsule())
                    }
                    .buttonStyle(FoliaTactileButtonStyle(pressedScale: 0.94))
                    .help(appState.tr("立即保存 (⌘S)", "Save Now (⌘S)"))
                } else if let saved = lastSavedAt {
                    Text(appState.tr("已保存 \(saved.formatted(date: .omitted, time: .shortened))",
                                     "Saved \(saved.formatted(date: .omitted, time: .shortened))"))
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                } else if !appState.settings.autoSaveEdits {
                    Button(appState.tr("保存", "Save")) {
                        saveNow()
                    }
                    .controlSize(.mini)
                    .buttonStyle(.bordered)
                    .help(appState.tr("保存文档 (⌘S)", "Save Document (⌘S)"))
                }

                Picker("", selection: viewModeBinding) {
                    ForEach(MarkdownViewMode.allCases) { mode in
                        Label(mode.title(english: appState.isEnglish), systemImage: mode.icon)
                            .tag(mode)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 210)
            }
            .padding(.horizontal, 12)
            .frame(height: 48)
            .background(appState.theme.resolvedReaderSubbarColor(isDark: appState.resolvedColorScheme == .dark))

            Divider()

            HStack(spacing: 0) {
                if showOutline {
                    let isDark = appState.resolvedColorScheme == .dark
                    VStack(alignment: .leading, spacing: 0) {
                        HStack {
                            Text(appState.tr("笔记大纲", "Outline"))
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(.secondary)
                            Spacer()
                            if !headings.isEmpty {
                                Text("\(headings.count)")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.tertiary)
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        Divider()
                        if headings.isEmpty {
                            Text(appState.tr("无标题节点", "No headings"))
                                .font(.callout)
                                .foregroundStyle(.tertiary)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        } else {
                            ScrollView {
                                LazyVStack(alignment: .leading, spacing: 2) {
                                    ForEach(headings) { h in
                                        Button {
                                            scrollToOffset = h.characterOffset
                                            scrollSync.scrollToHeading(slug: MarkdownEngine.headingSlug(from: h.title))
                                        } label: {
                                            Text(h.title)
                                                .font(.system(size: h.level <= 2 ? 13 : 12.5, weight: h.level == 1 ? .semibold : .regular))
                                                .foregroundStyle(.primary)
                                                .padding(.leading, CGFloat(max(0, h.level - 1) * 12))
                                                .padding(.vertical, 5)
                                                .padding(.horizontal, 10)
                                                .frame(maxWidth: .infinity, alignment: .leading)
                                                .lineLimit(2)
                                                .multilineTextAlignment(.leading)
                                                .contentShape(Rectangle())
                                        }
                                        .buttonStyle(FoliaHoverRowButtonStyle(cornerRadius: 6, accentColor: appState.theme.accentColor))
                                        .help(h.title)
                                    }
                                }
                                .padding(8)
                            }
                        }
                    }
                    .frame(width: outlineWidth)
                    .background(appState.theme.resolvedSidebarColor(isDark: isDark))

                    FoliaOutlineResizeHandle(width: $outlineWidth, minWidth: 190, maxWidth: 560)
                }

                switch viewMode {
                case .edit:
                    editorPane
                case .split:
                    HSplitView {
                        editorPane
                            .frame(minWidth: 260, maxWidth: .infinity, maxHeight: .infinity)
                        previewPane
                            .frame(minWidth: 260, maxWidth: .infinity, maxHeight: .infinity)
                    }
                case .preview:
                    previewPane
                }
            }
        }
        .task(id: document.id) {
            await loadContentAsync()
        }
        .onChange(of: text) { _, newValue in
            guard isLoaded else { return }
            headings = MarkdownEngine.extractHeadings(from: newValue)
            hasUnsavedChanges = true
            if appState.settings.autoSaveEdits {
                scheduleAutoSave(newValue)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .foliaSaveActiveDocument)) { note in
            let targetID = note.object as? String
            if targetID == nil || targetID == document.id {
                saveNow()
            }
        }
        .onChange(of: appState.pendingJumpTarget) { _, target in
            guard let target, target.documentID == document.id, let line = target.lineNumber else { return }
            scrollToOffset = characterOffset(forLine: line, in: text)
        }
    }

    private var editorPane: some View {
        TextKit2MarkdownEditor(
            documentID: document.id,
            text: $text,
            scrollToOffset: $scrollToOffset,
            pendingInsertion: $pendingInsertion,
            libraryPaths: appState.libraryManager?.paths,
            theme: appState.theme,
            isDark: appState.resolvedColorScheme == .dark,
            scrollSync: scrollSync,
            onClickReference: { targetKey, anchorPage in
                Task { await appState.openReference(targetKey: targetKey, anchorPage: anchorPage) }
            },
            onImageArchived: { relPath in
                appState.showToast(appState.tr("图片已自动归档至 \(relPath)", "Image archived to \(relPath)"))
            }
        )
    }

    private var previewPane: some View {
        MarkdownLivePreviewWebView(
            markdown: text,
            documentDirectoryURL: fileURL?.deletingLastPathComponent(),
            libraryRootURL: appState.libraryManager?.paths.rootURL,
            theme: appState.theme,
            isDark: appState.resolvedColorScheme == .dark,
            scrollSync: scrollSync,
            onClickReference: { targetKey, anchorPage in
                Task { await appState.openReference(targetKey: targetKey, anchorPage: anchorPage) }
            }
        )
    }

    private func loadContentAsync() async {
        isLoaded = false
        lastSavedAt = nil
        hasUnsavedChanges = false
        guard let url = fileURL else { return }
        let loaded = await Task.detached(priority: .userInitiated) {
            try? PlainTextEngine.read(url: url).text
        }.value
        guard !Task.isCancelled else { return }
        if let loaded {
            text = loaded
            headings = MarkdownEngine.extractHeadings(from: loaded)
        }
        isLoaded = true
    }

    private func insertAtCursor(_ snippet: String) {
        if viewMode == .preview {
            text.append(snippet)
        } else {
            pendingInsertion = PendingMarkdownInsertion(snippet: snippet)
        }
    }

    private func saveNow() {
        guard isLoaded else { return }
        saveTask?.cancel()
        let latest = text
        let targetDoc = document
        Task {
            await appState.saveTextContent(latest, for: targetDoc, encoding: .utf8)
            hasUnsavedChanges = false
            lastSavedAt = Date()
        }
    }

    private func scheduleAutoSave(_ latest: String) {
        let targetDoc = document
        saveTask?.cancel()
        saveTask = Task {
            try? await Task.sleep(for: .milliseconds(550))
            guard !Task.isCancelled else { return }
            await appState.saveTextContent(latest, for: targetDoc, encoding: .utf8)
            hasUnsavedChanges = false
            lastSavedAt = Date()
        }
    }

    private func characterOffset(forLine line: Int, in content: String) -> Int {
        let lines = content.components(separatedBy: "\n")
        let target = max(0, min(line - 1, lines.count - 1))
        var offset = 0
        for i in 0..<target {
            offset += (lines[i] as NSString).length + 1
        }
        return offset
    }
}

private struct PendingMarkdownInsertion: Equatable {
    let id = UUID()
    let snippet: String
}

// MARK: - Full-Group Searchable Citation Picker (Editable Display Label + Unbreakable Link)

private struct CitationPickerPopover: View {
    let currentDocumentID: String
    let currentGroupDocuments: [Document]
    let isEnglish: Bool
    let fetchAllDocuments: () async -> [Document]
    let onInsert: (Document, String, Int?) -> Void

    @State private var scope: Scope = .currentGroup
    @State private var allLibraryDocuments: [Document] = []
    @State private var searchText = ""
    @State private var selectedDoc: Document?
    @State private var customLabel = ""
    @State private var pageText = ""

    enum Scope: String, CaseIterable, Identifiable {
        case currentGroup
        case allLibrary
        var id: String { rawValue }
    }

    private var sourceDocs: [Document] {
        scope == .currentGroup ? currentGroupDocuments : allLibraryDocuments
    }

    private var filteredDocs: [Document] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return sourceDocs }
        return sourceDocs.filter { doc in
            doc.title.localizedCaseInsensitiveContains(q)
                || doc.authors.joined(separator: " ").localizedCaseInsensitiveContains(q)
                || doc.citeKey.localizedCaseInsensitiveContains(q)
                || (doc.venue?.localizedCaseInsensitiveContains(q) ?? false)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(isEnglish ? "Insert Citation Link" : "选择参考文献")
                    .font(.headline)
                Spacer()
                Picker("", selection: $scope) {
                    Text(isEnglish ? "Current List (\(currentGroupDocuments.count))" : "当前列表 (\(currentGroupDocuments.count))")
                        .tag(Scope.currentGroup)
                    Text(isEnglish ? "All Library" : "全部文献")
                        .tag(Scope.allLibrary)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 210)
            }

            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField(isEnglish ? "Search title, author, citeKey…" : "搜索标题、作者或引用键…", text: $searchText)
                    .textFieldStyle(.plain)
                    .font(.callout)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 6))

            if filteredDocs.isEmpty {
                Text(isEnglish ? "No documents available" : "当前列表暂无可引用文献")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 140)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 3) {
                        ForEach(filteredDocs) { doc in
                            let isChosen = selectedDoc?.id == doc.id
                            Button {
                                selectedDoc = doc
                                customLabel = defaultDisplayLabel(for: doc)
                            } label: {
                                HStack(spacing: 8) {
                                    FormatBadge(format: doc.fileFormat)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(doc.title)
                                            .font(.callout.weight(isChosen ? .semibold : .regular))
                                            .lineLimit(1)
                                        HStack(spacing: 6) {
                                            if !doc.firstAuthor.isEmpty {
                                                Text(doc.firstAuthor).lineLimit(1)
                                            }
                                            if let y = doc.year {
                                                Text(String(y)).monospacedDigit()
                                            }
                                        }
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    if isChosen {
                                        Image(systemName: "checkmark")
                                            .font(.caption.bold())
                                            .foregroundStyle(Color.accentColor)
                                    }
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 6)
                                .background(
                                    isChosen ? Color.accentColor.opacity(0.14) : Color.clear,
                                    in: RoundedRectangle(cornerRadius: 6)
                                )
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(FoliaHoverRowButtonStyle(cornerRadius: 6, isSelected: isChosen))
                        }
                    }
                }
                .frame(height: 210)
            }

            Divider()

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text(isEnglish ? "Display Text" : "显示文字")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(width: 66, alignment: .leading)
                    TextField(isEnglish ? "Display text" : "显示文字", text: $customLabel)
                        .textFieldStyle(.roundedBorder)
                        .font(.caption)
                }
                HStack(spacing: 8) {
                    Text(isEnglish ? "Page" : "页码")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(width: 66, alignment: .leading)
                    TextField("1", text: $pageText)
                        .textFieldStyle(.roundedBorder)
                        .font(.caption)
                        .frame(width: 70)
                    Spacer()
                    Button(isEnglish ? "Insert Link" : "插入引用") {
                        if let doc = selectedDoc {
                            let p = Int(pageText.trimmingCharacters(in: .whitespaces))
                            onInsert(doc, customLabel, p)
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(selectedDoc == nil)
                }
            }
        }
        .padding(14)
        .frame(width: 440)
        .task(id: scope) {
            if scope == .allLibrary && allLibraryDocuments.isEmpty {
                allLibraryDocuments = await fetchAllDocuments()
            }
        }
    }

    private func defaultDisplayLabel(for doc: Document) -> String {
        if !doc.firstAuthorLastName.isEmpty && doc.firstAuthorLastName != "Unknown", let y = doc.year {
            return "\(doc.firstAuthorLastName) (\(y)) - \(doc.shortTitle)"
        }
        return doc.title
    }
}

// MARK: - Live HTML Preview WebView (Instant <1ms CSS-Variable Theme Switch + Bidirectional Scroll Sync)

private final class WeakMarkdownScriptHandler: NSObject, WKScriptMessageHandler {
    weak var delegate: WKScriptMessageHandler?
    init(delegate: WKScriptMessageHandler) { self.delegate = delegate }
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        delegate?.userContentController(userContentController, didReceive: message)
    }
}

// MARK: - Local Asset URL Scheme Handler (Zero-Sandbox-Failure Relative Image Loading)

@MainActor
private final class FoliaLocalAssetSchemeHandler: NSObject, WKURLSchemeHandler {
    static let scheme = "folia-asset"
    var searchRoots: [URL] = []

    func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
        guard let url = urlSchemeTask.request.url,
              let host = url.host,
              host.hasPrefix("root"),
              let rootIndex = Int(host.dropFirst(4)),
              searchRoots.indices.contains(rootIndex) else {
            urlSchemeTask.didFailWithError(NSError(domain: NSURLErrorDomain, code: NSURLErrorBadURL))
            return
        }

        let rootStd = searchRoots[rootIndex].standardizedFileURL
        var relPath = url.path
        while relPath.hasPrefix("/") { relPath.removeFirst() }
        let resolved = rootStd.appendingPathComponent(relPath).standardizedFileURL
        guard resolved.path.hasPrefix(rootStd.path + "/") || resolved.path == rootStd.path else {
            urlSchemeTask.didFailWithError(NSError(domain: NSURLErrorDomain, code: NSURLErrorNoPermissionsToReadFile))
            return
        }

        do {
            let data = try Data(contentsOf: resolved)
            let mime = Self.mimeType(forPathExtension: resolved.pathExtension)
            let response = HTTPURLResponse(
                url: url,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: [
                    "Content-Type": mime,
                    "Content-Length": "\(data.count)",
                    "Cache-Control": "no-cache",
                ]
            )!
            urlSchemeTask.didReceive(response)
            urlSchemeTask.didReceive(data)
            urlSchemeTask.didFinish()
        } catch {
            urlSchemeTask.didFailWithError(error)
        }
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {}

    static func rewriteRelativeMediaURLs(in html: String, searchRoots: [URL]) -> String {
        guard !searchRoots.isEmpty else { return html }
        var out = html

        // 1. Rewrite src="..."
        if let srcRegex = try? NSRegularExpression(pattern: #"\bsrc="([^"]+)""#, options: [.caseInsensitive]) {
            let ns = out as NSString
            let matches = srcRegex.matches(in: out, range: NSRange(location: 0, length: ns.length))
            for m in matches.reversed() {
                let rawVal = ns.substring(with: m.range(at: 1))
                if let rewritten = resolveLocalAssetURL(rawVal, searchRoots: searchRoots),
                   let r = Range(m.range(at: 1), in: out) {
                    out.replaceSubrange(r, with: rewritten)
                }
            }
        }

        // 2. Rewrite srcset="..."
        if let srcsetRegex = try? NSRegularExpression(pattern: #"\bsrcset="([^"]+)""#, options: [.caseInsensitive]) {
            let ns = out as NSString
            let matches = srcsetRegex.matches(in: out, range: NSRange(location: 0, length: ns.length))
            for m in matches.reversed() {
                let rawVal = ns.substring(with: m.range(at: 1))
                let entries = rawVal.split(separator: ",").map { entry -> String in
                    let trimmed = entry.trimmingCharacters(in: .whitespacesAndNewlines)
                    let parts = trimmed.split(maxSplits: 1, whereSeparator: { $0.isWhitespace })
                    guard let first = parts.first else { return trimmed }
                    let candidate = String(first)
                    guard let rewritten = resolveLocalAssetURL(candidate, searchRoots: searchRoots) else {
                        return trimmed
                    }
                    if parts.count > 1 {
                        return "\(rewritten) \(parts[1])"
                    }
                    return rewritten
                }
                let joined = entries.joined(separator: ", ")
                if joined != rawVal, let r = Range(m.range(at: 1), in: out) {
                    out.replaceSubrange(r, with: joined)
                }
            }
        }

        return out
    }

    static func resolveLocalFileURL(forRelativePath rawPath: String, searchRoots: [URL]) -> URL? {
        let decoded = rawPath
            .replacingOccurrences(of: "&amp;", with: "&")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !decoded.isEmpty else { return nil }
        let lower = decoded.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") || lower.hasPrefix("data:")
            || lower.hasPrefix("folia-asset:") || lower.hasPrefix("folia-ref:")
            || lower.hasPrefix("#") || lower.hasPrefix("mailto:") || lower.hasPrefix("//") {
            return nil
        }

        let cleanPath = decoded.components(separatedBy: "#").first?.components(separatedBy: "?").first ?? decoded
        let unescaped = cleanPath.removingPercentEncoding ?? cleanPath

        for root in searchRoots {
            let rootStd = root.standardizedFileURL
            let candidate = rootStd.appendingPathComponent(unescaped).standardizedFileURL
            guard candidate.path.hasPrefix(rootStd.path + "/") else { continue }
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: candidate.path, isDirectory: &isDir), !isDir.boolValue {
                return candidate
            }
        }
        return nil
    }

    private static func resolveLocalAssetURL(_ rawPath: String, searchRoots: [URL]) -> String? {
        let decoded = rawPath
            .replacingOccurrences(of: "&amp;", with: "&")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !decoded.isEmpty else { return nil }
        let lower = decoded.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") || lower.hasPrefix("data:")
            || lower.hasPrefix("folia-asset:") || lower.hasPrefix("folia-ref:")
            || lower.hasPrefix("#") || lower.hasPrefix("mailto:") || lower.hasPrefix("//") {
            return nil
        }

        let cleanPath = decoded.components(separatedBy: "#").first?.components(separatedBy: "?").first ?? decoded
        let unescaped = cleanPath.removingPercentEncoding ?? cleanPath

        for (idx, root) in searchRoots.enumerated() {
            let rootStd = root.standardizedFileURL
            let candidate = rootStd.appendingPathComponent(unescaped).standardizedFileURL
            let prefix = rootStd.path.hasSuffix("/") ? rootStd.path : rootStd.path + "/"
            guard candidate.path.hasPrefix(prefix) else { continue }
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: candidate.path, isDirectory: &isDir), !isDir.boolValue {
                let relFromRoot = String(candidate.path.dropFirst(prefix.count))
                let encodedSegments = relFromRoot
                    .split(separator: "/")
                    .map { String($0).addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? String($0) }
                    .joined(separator: "/")
                return "\(scheme)://root\(idx)/\(encodedSegments)"
            }
        }
        return nil
    }

    private static func mimeType(forPathExtension ext: String) -> String {
        switch ext.lowercased() {
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "gif": return "image/gif"
        case "webp": return "image/webp"
        case "svg": return "image/svg+xml"
        case "avif": return "image/avif"
        case "heic": return "image/heic"
        case "bmp": return "image/bmp"
        case "ico": return "image/x-icon"
        case "mp4": return "video/mp4"
        case "webm": return "video/webm"
        case "mp3": return "audio/mpeg"
        case "wav": return "audio/wav"
        case "pdf": return "application/pdf"
        default: return "application/octet-stream"
        }
    }
}

private struct MarkdownLivePreviewWebView: NSViewRepresentable {
    let markdown: String
    let documentDirectoryURL: URL?
    let libraryRootURL: URL?
    let theme: FoliaThemePalette
    let isDark: Bool
    let scrollSync: MarkdownScrollSyncBridge
    let onClickReference: (String, Int?) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.userContentController.add(WeakMarkdownScriptHandler(delegate: context.coordinator), name: "foliaMdScroll")
        config.setURLSchemeHandler(context.coordinator.assetHandler, forURLScheme: FoliaLocalAssetSchemeHandler.scheme)
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.setValue(false, forKey: "drawsBackground")
        webView.appearance = NSAppearance(named: isDark ? .darkAqua : .aqua)
        context.coordinator.webView = webView
        scrollSync.previewWebView = webView
        context.coordinator.loadFullDocument(webView: webView, parent: self)
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        context.coordinator.parent = self
        scrollSync.previewWebView = webView
        context.coordinator.syncIfNeeded(webView: webView, parent: self)
    }

    static func dismantleNSView(_ nsView: WKWebView, coordinator: Coordinator) {
        nsView.configuration.userContentController.removeScriptMessageHandler(forName: "foliaMdScroll")
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        var parent: MarkdownLivePreviewWebView
        weak var webView: WKWebView?
        let assetHandler = FoliaLocalAssetSchemeHandler()
        private var lastMarkdown: String?
        private var lastThemeKey: String?
        private var lastSearchRootsKey: String?
        private var isPageReady = false

        init(parent: MarkdownLivePreviewWebView) {
            self.parent = parent
        }

        private func themeKey(for p: MarkdownLivePreviewWebView) -> String {
            "\(p.theme.mode.rawValue)-\(p.isDark)"
        }

        private func buildSearchRoots(for p: MarkdownLivePreviewWebView) -> [URL] {
            var roots: [URL] = []
            if let docDir = p.documentDirectoryURL {
                roots.append(docDir)
            }
            if let libRoot = p.libraryRootURL,
               !roots.contains(where: { $0.standardizedFileURL.path == libRoot.standardizedFileURL.path }) {
                roots.append(libRoot)
            }
            return roots
        }

        private func searchRootsKey(for roots: [URL]) -> String {
            roots.map { $0.standardizedFileURL.path }.joined(separator: "|")
        }

        private func themePaletteVars(theme: FoliaThemePalette, isDark: Bool) -> [String: String] {
            let bg = theme.usesCustomCanvas ? theme.canvasHex : (isDark ? "#1C1C1E" : "#FFFFFF")
            let surface = theme.usesCustomCanvas ? theme.surfaceHex : (isDark ? "#262629" : "#F5F5F7")
            let text = theme.usesCustomCanvas ? theme.textHex : (isDark ? "#F2F2F7" : "#1D1D1F")
            let secondary = theme.usesCustomCanvas ? theme.secondaryTextHex : (isDark ? "#98989D" : "#6E6E73")
            let accent = theme.accentHex
            let border = isDark ? "rgba(255,255,255,0.12)" : "rgba(0,0,0,0.10)"
            return [
                "scheme": isDark ? "dark" : "light",
                "bg": bg,
                "surface": surface,
                "text": text,
                "secondary": secondary,
                "accent": accent,
                "border": border,
            ]
        }

        private func renderedBodyHTML(for p: MarkdownLivePreviewWebView, roots: [URL]) -> String {
            let rawBody = MarkdownEngine.renderPreviewHTMLBody(from: p.markdown)
            return FoliaLocalAssetSchemeHandler.rewriteRelativeMediaURLs(in: rawBody, searchRoots: roots)
        }

        func loadFullDocument(webView: WKWebView, parent: MarkdownLivePreviewWebView) {
            isPageReady = false
            let roots = buildSearchRoots(for: parent)
            assetHandler.searchRoots = roots
            lastSearchRootsKey = searchRootsKey(for: roots)
            lastMarkdown = parent.markdown
            lastThemeKey = themeKey(for: parent)
            webView.appearance = NSAppearance(named: parent.isDark ? .darkAqua : .aqua)
            let bodyHTML = renderedBodyHTML(for: parent, roots: roots)
            let fullHTML = buildShellHTML(bodyHTML: bodyHTML, vars: themePaletteVars(theme: parent.theme, isDark: parent.isDark))
            webView.loadHTMLString(fullHTML, baseURL: parent.documentDirectoryURL ?? parent.libraryRootURL)
        }

        func syncIfNeeded(webView: WKWebView, parent: MarkdownLivePreviewWebView) {
            let roots = buildSearchRoots(for: parent)
            let newRootsKey = searchRootsKey(for: roots)
            let rootsChanged = newRootsKey != lastSearchRootsKey
            if rootsChanged {
                assetHandler.searchRoots = roots
                lastSearchRootsKey = newRootsKey
            }

            let newThemeKey = themeKey(for: parent)
            if newThemeKey != lastThemeKey {
                lastThemeKey = newThemeKey
                webView.appearance = NSAppearance(named: parent.isDark ? .darkAqua : .aqua)
                if isPageReady {
                    // Instant <1ms CSS-variable theme swap (ZERO WebView reload, ZERO white flash!)
                    let vars = themePaletteVars(theme: parent.theme, isDark: parent.isDark)
                    if let data = try? JSONSerialization.data(withJSONObject: vars),
                       let json = String(data: data, encoding: .utf8) {
                        webView.evaluateJavaScript("window.__foliaApplyTheme && window.__foliaApplyTheme(\(json));", completionHandler: nil)
                    }
                } else {
                    loadFullDocument(webView: webView, parent: parent)
                    return
                }
            }

            guard parent.markdown != lastMarkdown || rootsChanged else { return }
            lastMarkdown = parent.markdown

            if !isPageReady {
                loadFullDocument(webView: webView, parent: parent)
                return
            }

            let bodyHTML = renderedBodyHTML(for: parent, roots: roots)
            if let encoded = try? JSONSerialization.data(withJSONObject: [bodyHTML]),
               let jsonArr = String(data: encoded, encoding: .utf8) {
                let js = "document.getElementById('folia-md-body').innerHTML = (\(jsonArr))[0];"
                webView.evaluateJavaScript(js, completionHandler: nil)
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            isPageReady = true
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            if message.name == "foliaMdScroll", let ratio = message.body as? Double {
                parent.scrollSync.previewDidScroll(ratio: ratio)
            }
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
        ) {
            guard let url = navigationAction.request.url else {
                decisionHandler(.allow)
                return
            }
            if url.scheme == "folia-ref" {
                let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
                let key = comps?.queryItems?.first(where: { $0.name == "key" })?.value ?? ""
                let page = comps?.queryItems?.first(where: { $0.name == "page" })?.value.flatMap(Int.init)
                if !key.isEmpty {
                    parent.onClickReference(key, page)
                }
                decisionHandler(.cancel)
                return
            }
            if navigationAction.navigationType == .linkActivated {
                if url.scheme == "http" || url.scheme == "https" || url.scheme == "mailto" {
                    NSWorkspace.shared.open(url)
                    decisionHandler(.cancel)
                    return
                }
                if url.isFileURL {
                    let std = url.standardizedFileURL
                    if FileManager.default.fileExists(atPath: std.path) {
                        NSWorkspace.shared.open(std)
                    } else if let resolved = FoliaLocalAssetSchemeHandler.resolveLocalFileURL(
                        forRelativePath: url.lastPathComponent,
                        searchRoots: assetHandler.searchRoots
                    ) {
                        NSWorkspace.shared.open(resolved)
                    }
                    decisionHandler(.cancel)
                    return
                }
                // Never navigate the Markdown preview WebView away from the active document
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.allow)
        }

        private func buildShellHTML(bodyHTML: String, vars: [String: String]) -> String {
            let scheme = vars["scheme"] ?? "light"
            let bg = vars["bg"] ?? "#FFFFFF"
            let surface = vars["surface"] ?? "#F5F5F7"
            let text = vars["text"] ?? "#1D1D1F"
            let secondary = vars["secondary"] ?? "#6E6E73"
            let accent = vars["accent"] ?? "#007AFF"
            let border = vars["border"] ?? "rgba(0,0,0,0.10)"

            return """
            <!DOCTYPE html>
            <html>
            <head>
            <meta charset="utf-8" />
            <style>
              :root {
                color-scheme: \(scheme);
                --bg: \(bg);
                --surface: \(surface);
                --text: \(text);
                --secondary: \(secondary);
                --accent: \(accent);
                --border: \(border);
              }
              body {
                margin: 0;
                padding: 28px 36px 56px 36px;
                background: var(--bg);
                color: var(--text);
                font-family: -apple-system, BlinkMacSystemFont, "PingFang SC", "Helvetica Neue", sans-serif;
                font-size: 15px;
                line-height: 1.75;
                word-wrap: break-word;
              }
              #folia-md-body { max-width: 820px; margin: 0 auto; }
              h1, h2, h3, h4, h5, h6 { font-weight: 650; line-height: 1.3; margin: 1.3em 0 0.55em 0; scroll-margin-top: 18px; }
              h1 { font-size: 1.85em; border-bottom: 1px solid var(--border); padding-bottom: 0.3em; }
              h2 { font-size: 1.45em; border-bottom: 1px solid var(--border); padding-bottom: 0.2em; }
              h3 { font-size: 1.18em; }
              [align="center"] { text-align: center; }
              [align="right"] { text-align: right; }
              [align="left"] { text-align: left; }
              [align="center"] > h1, [align="center"] > h2 { border-bottom: none; padding-bottom: 0; margin-top: 0.45em; margin-bottom: 0.35em; }
              [align="center"] > table { margin-left: auto; margin-right: auto; }
              p { margin: 0.65em 0; }
              a { color: var(--accent); text-decoration: none; }
              a:hover { text-decoration: underline; }
              a.folia-ref {
                display: inline-block;
                padding: 1px 7px;
                border-radius: 5px;
                background: color-mix(in srgb, var(--accent) 13%, transparent);
                border: 1px solid color-mix(in srgb, var(--accent) 30%, transparent);
                color: var(--accent);
                font-weight: 500;
                font-size: 0.94em;
                text-decoration: none;
              }
              a.folia-ref:hover { background: color-mix(in srgb, var(--accent) 22%, transparent); }
              blockquote {
                margin: 0.9em 0;
                padding: 0.35em 1em;
                border-left: 3px solid var(--accent);
                color: var(--secondary);
                background: var(--surface);
                border-radius: 0 6px 6px 0;
              }
              .gh-alert {
                margin: 1em 0;
                padding: 10px 14px;
                border-left: 3.5px solid var(--alert-color, var(--accent));
                border-radius: 0 8px 8px 0;
                background: color-mix(in srgb, var(--alert-color, var(--accent)) 9%, var(--surface));
              }
              .gh-alert-title {
                display: flex;
                align-items: center;
                gap: 6px;
                font-weight: 650;
                font-size: 0.92em;
                color: var(--alert-color, var(--accent));
                margin-bottom: 4px;
              }
              .gh-alert-title svg { width: 15px; height: 15px; fill: currentColor; flex-shrink: 0; }
              .gh-alert-body > :first-child { margin-top: 0; }
              .gh-alert-body > :last-child { margin-bottom: 0; }
              .gh-alert-note { --alert-color: #2f81f7; }
              .gh-alert-tip { --alert-color: #2ea043; }
              .gh-alert-important { --alert-color: #8957e5; }
              .gh-alert-warning { --alert-color: #d29922; }
              .gh-alert-caution { --alert-color: #f85149; }
              code {
                font-family: ui-monospace, SFMono-Regular, Menlo, monospace;
                font-size: 0.88em;
                padding: 2px 5px;
                border-radius: 4px;
                background: var(--surface);
              }
              kbd {
                display: inline-block;
                padding: 2px 6px;
                margin: 0 1px;
                font-family: -apple-system, BlinkMacSystemFont, ui-monospace, SFMono-Regular, Menlo, monospace;
                font-size: 0.82em;
                line-height: 1.25;
                color: var(--text);
                vertical-align: middle;
                background: var(--surface);
                border: 1px solid var(--border);
                border-bottom-width: 2px;
                border-radius: 5px;
                box-shadow: inset 0 -1px 0 var(--border);
              }
              sub, sup { font-size: 0.78em; line-height: 0; position: relative; vertical-align: baseline; }
              sup { top: -0.45em; }
              sub { bottom: -0.25em; }
              mark {
                background: color-mix(in srgb, #ffd60a 42%, transparent);
                color: inherit;
                padding: 1px 4px;
                border-radius: 3px;
              }
              del { opacity: 0.65; }
              details {
                margin: 0.9em 0;
                padding: 10px 14px;
                background: var(--surface);
                border: 1px solid var(--border);
                border-radius: 10px;
              }
              details > summary {
                cursor: pointer;
                font-weight: 600;
                list-style: none;
                display: flex;
                align-items: center;
                gap: 6px;
                user-select: none;
              }
              details > summary::-webkit-details-marker { display: none; }
              details > summary::before {
                content: "▸";
                display: inline-block;
                font-size: 0.85em;
                color: var(--secondary);
                transition: transform 0.16s ease;
              }
              details[open] > summary::before { transform: rotate(90deg); }
              details[open] > summary { margin-bottom: 4px; }
              details > summary + br { display: none; }
              .code-block {
                position: relative;
                margin: 1em 0;
                background: var(--surface);
                border: 1px solid var(--border);
                border-radius: 8px;
                overflow: hidden;
              }
              .code-lang {
                font-family: ui-monospace, SFMono-Regular, Menlo, monospace;
                font-size: 11px;
                color: var(--secondary);
                padding: 5px 12px 0 12px;
                text-transform: uppercase;
              }
              pre { margin: 0; padding: 12px 14px; overflow-x: auto; }
              pre code { background: transparent; padding: 0; font-size: 13px; line-height: 1.55; }
              .math-inline {
                font-family: "Times New Roman", "STIX Two Math", Georgia, serif;
                font-style: italic;
                font-size: 1.06em;
                padding: 1px 4px;
                border-radius: 4px;
                background: color-mix(in srgb, var(--accent) 10%, transparent);
              }
              .math-block {
                font-family: "Times New Roman", "STIX Two Math", Georgia, serif;
                font-style: italic;
                font-size: 1.22em;
                text-align: center;
                padding: 14px 16px;
                margin: 1em 0;
                border-radius: 8px;
                background: var(--surface);
                border: 1px solid var(--border);
              }
              .table-wrap { overflow-x: auto; margin: 1em 0; }
              table { border-collapse: collapse; width: 100%; font-size: 0.94em; }
              .table-wrap table { margin: 0; }
              th, td { border: 1px solid var(--border); padding: 7px 10px; text-align: left; }
              th { background: var(--surface); font-weight: 600; }
              details table th { background: color-mix(in srgb, var(--text) 5%, var(--bg)); }
              ul, ol { padding-left: 1.6em; margin: 0.6em 0; }
              li { margin: 0.28em 0; }
              li.task { list-style: none; margin-left: -1.2em; }
              dl { margin: 0.8em 0; }
              dt { font-weight: 600; margin-top: 0.5em; }
              dd { margin-left: 1.4em; color: var(--secondary); }
              hr { border: none; border-top: 1px solid var(--border); margin: 1.4em 0; }
              picture { display: inline-block; }
              img { max-width: 100%; height: auto; vertical-align: middle; }
              p > img:only-child, figure img { border-radius: 8px; margin: 0.4em 0; }
              p img:not(:only-child), a > img { margin: 2px 2px; border-radius: 3px; }
              picture img { border-radius: 0; }
              figure { margin: 1em 0; text-align: center; }
              figcaption { font-size: 0.88em; color: var(--secondary); margin-top: 6px; }
            </style>
            </head>
            <body>
              <div id="folia-md-body">\(bodyHTML)</div>
              <script>
                let __foliaSuppressUntil = 0;
                let __foliaRafPending = false;
                window.__foliaApplyTheme = function(v) {
                  const r = document.documentElement.style;
                  r.colorScheme = v.scheme;
                  r.setProperty('--bg', v.bg);
                  r.setProperty('--surface', v.surface);
                  r.setProperty('--text', v.text);
                  r.setProperty('--secondary', v.secondary);
                  r.setProperty('--accent', v.accent);
                  r.setProperty('--border', v.border);
                };
                window.__foliaScrollToId = function(id) {
                  if (!id) return false;
                  let el = document.getElementById(id);
                  if (!el) {
                    const lower = id.toLowerCase();
                    const nodes = document.querySelectorAll('[id]');
                    for (const node of nodes) {
                      if (node.id && node.id.toLowerCase() === lower) { el = node; break; }
                    }
                  }
                  if (el) {
                    el.scrollIntoView({ behavior: 'smooth', block: 'start' });
                    return true;
                  }
                  return false;
                };
                document.addEventListener('click', function(e) {
                  const a = e.target && e.target.closest ? e.target.closest('a[href]') : null;
                  if (!a) return;
                  const href = a.getAttribute('href') || '';
                  if (href.startsWith('#')) {
                    e.preventDefault();
                    let targetId = href.slice(1);
                    try { targetId = decodeURIComponent(targetId); } catch (_) {}
                    window.__foliaScrollToId(targetId);
                  }
                });
                window.__foliaSyncScroll = function(ratio) {
                  const maxScroll = Math.max(document.documentElement.scrollHeight - window.innerHeight, 0);
                  __foliaSuppressUntil = performance.now() + 140;
                  window.scrollTo(0, ratio * maxScroll);
                };
                window.addEventListener('scroll', function() {
                  if (performance.now() < __foliaSuppressUntil) return;
                  if (__foliaRafPending) return;
                  __foliaRafPending = true;
                  requestAnimationFrame(function() {
                    __foliaRafPending = false;
                    const maxScroll = Math.max(document.documentElement.scrollHeight - window.innerHeight, 1);
                    const ratio = Math.min(Math.max(window.scrollY / maxScroll, 0), 1);
                    if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.foliaMdScroll) {
                      window.webkit.messageHandlers.foliaMdScroll.postMessage(ratio);
                    }
                  });
                }, { passive: true });
              </script>
            </body>
            </html>
            """
        }
    }
}

// MARK: - Genuine TextKit 2 Live WYSIWYG Markdown NSTextView

private final class FoliaMarkdownTextView: NSTextView {
    var libraryPaths: LibraryPaths?
    var onClickReference: ((String, Int?) -> Void)?
    var onImageArchived: ((String) -> Void)?

    override func paste(_ sender: Any?) {
        let pb = NSPasteboard.general
        if let paths = libraryPaths {
            if let urls = pb.readObjects(forClasses: [NSURL.self]) as? [URL],
               let first = urls.first,
               ["png", "jpg", "jpeg", "gif", "webp", "heic"].contains(first.pathExtension.lowercased()),
               let rel = try? MarkdownEngine.archiveImage(from: first, libraryPaths: paths) {
                insertText("![\(first.deletingPathExtension().lastPathComponent)](\(rel))\n", replacementRange: selectedRange())
                onImageArchived?(rel)
                return
            }
            if let imgData = pb.data(forType: .png) ?? pb.data(forType: .tiff).flatMap(Self.convertTIFFToPNG),
               let rel = try? MarkdownEngine.archiveImage(data: imgData, fileExtension: "png", libraryPaths: paths) {
                insertText("![image](\(rel))\n", replacementRange: selectedRange())
                onImageArchived?(rel)
                return
            }
        }
        super.paste(sender)
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        if let paths = libraryPaths,
           let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self]) as? [URL] {
            let imageURLs = urls.filter { ["png", "jpg", "jpeg", "gif", "webp"].contains($0.pathExtension.lowercased()) }
            if !imageURLs.isEmpty {
                for url in imageURLs {
                    if let rel = try? MarkdownEngine.archiveImage(from: url, libraryPaths: paths) {
                        insertText("![\(url.deletingPathExtension().lastPathComponent)](\(rel))\n", replacementRange: selectedRange())
                        onImageArchived?(rel)
                    }
                }
                return true
            }
        }
        return super.performDragOperation(sender)
    }

    override func clicked(onLink link: Any, at charIndex: Int) {
        if let url = link as? URL, url.scheme == "folia-ref" {
            let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
            let key = comps?.queryItems?.first(where: { $0.name == "key" })?.value ?? ""
            let page = comps?.queryItems?.first(where: { $0.name == "page" })?.value.flatMap(Int.init)
            if !key.isEmpty {
                onClickReference?(key, page)
                return
            }
        }
        super.clicked(onLink: link, at: charIndex)
    }

    private static func convertTIFFToPNG(_ tiffData: Data) -> Data? {
        guard let rep = NSBitmapImageRep(data: tiffData) else { return nil }
        return rep.representation(using: .png, properties: [:])
    }
}

private struct TextKit2MarkdownEditor: NSViewRepresentable {
    let documentID: String
    @Binding var text: String
    @Binding var scrollToOffset: Int?
    @Binding var pendingInsertion: PendingMarkdownInsertion?
    let libraryPaths: LibraryPaths?
    let theme: FoliaThemePalette
    let isDark: Bool
    let scrollSync: MarkdownScrollSyncBridge
    let onClickReference: (String, Int?) -> Void
    let onImageArchived: (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = true
        scrollView.backgroundColor = theme.resolvedEditorPaperNSColor(isDark: isDark)
        scrollView.contentView.postsBoundsChangedNotifications = true

        let textView = FoliaMarkdownTextView(usingTextLayoutManager: true)
        textView.delegate = context.coordinator
        textView.isRichText = false
        textView.allowsUndo = true
        textView.usesFindBar = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainerInset = NSSize(width: 28, height: 24)
        textView.font = NSFont.systemFont(ofSize: 15)
        textView.backgroundColor = theme.resolvedEditorPaperNSColor(isDark: isDark)
        textView.textColor = theme.resolvedEditorTextNSColor(isDark: isDark)
        textView.insertionPointColor = theme.resolvedEditorTextNSColor(isDark: isDark)
        textView.libraryPaths = libraryPaths
        textView.onClickReference = onClickReference
        textView.onImageArchived = onImageArchived
        textView.registerForDraggedTypes([.fileURL, .png, .tiff])

        scrollView.documentView = textView
        context.coordinator.scrollView = scrollView
        context.coordinator.textView = textView
        context.coordinator.lastThemeKey = "\(theme.mode.rawValue)-\(isDark)"
        context.coordinator.lastDocumentID = documentID
        scrollSync.editorScrollView = scrollView
        context.coordinator.startScrollObserving(scrollView: scrollView)

        textView.string = text
        context.coordinator.applyLiveMarkdownStyling()
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.parent = self
        scrollSync.editorScrollView = scrollView
        guard let textView = scrollView.documentView as? FoliaMarkdownTextView else { return }
        textView.libraryPaths = libraryPaths
        textView.onClickReference = onClickReference
        textView.onImageArchived = onImageArchived

        let currentThemeKey = "\(theme.mode.rawValue)-\(isDark)"
        if context.coordinator.lastThemeKey != currentThemeKey {
            context.coordinator.lastThemeKey = currentThemeKey
            scrollView.backgroundColor = theme.resolvedEditorPaperNSColor(isDark: isDark)
            textView.backgroundColor = theme.resolvedEditorPaperNSColor(isDark: isDark)
            textView.textColor = theme.resolvedEditorTextNSColor(isDark: isDark)
            textView.insertionPointColor = theme.resolvedEditorTextNSColor(isDark: isDark)
            context.coordinator.applyLiveMarkdownStyling()
        }

        if let insertion = pendingInsertion, insertion.id != context.coordinator.lastInsertionID {
            context.coordinator.lastInsertionID = insertion.id
            textView.insertText(insertion.snippet, replacementRange: textView.selectedRange())
            DispatchQueue.main.async { self.pendingInsertion = nil }
        } else if !context.coordinator.isUpdatingFromDelegate && textView.string != text {
            let switchedDoc = (context.coordinator.lastDocumentID != documentID)
            context.coordinator.lastDocumentID = documentID
            let sel = textView.selectedRange()
            textView.string = text
            let safeLoc = switchedDoc ? 0 : min(sel.location, (text as NSString).length)
            textView.setSelectedRange(NSRange(location: safeLoc, length: 0))
            if switchedDoc {
                scrollView.contentView.scroll(to: .zero)
                scrollView.reflectScrolledClipView(scrollView.contentView)
            }
            context.coordinator.applyLiveMarkdownStyling()
        }

        if let offset = scrollToOffset {
            let clamped = min(max(0, offset), (textView.string as NSString).length)
            textView.scrollRangeToVisible(NSRange(location: clamped, length: 0))
            textView.setSelectedRange(NSRange(location: clamped, length: 0))
            DispatchQueue.main.async { self.scrollToOffset = nil }
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: TextKit2MarkdownEditor
        weak var scrollView: NSScrollView?
        weak var textView: FoliaMarkdownTextView?
        var isUpdatingFromDelegate = false
        var lastThemeKey: String?
        var lastDocumentID: String?
        var lastInsertionID: UUID?
        private nonisolated(unsafe) var scrollObserver: NSObjectProtocol?

        init(parent: TextKit2MarkdownEditor) {
            self.parent = parent
        }

        deinit {
            if let obs = scrollObserver {
                NotificationCenter.default.removeObserver(obs)
            }
        }

        func startScrollObserving(scrollView: NSScrollView) {
            scrollObserver = NotificationCenter.default.addObserver(
                forName: NSView.boundsDidChangeNotification,
                object: scrollView.contentView,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    guard let self, let sv = self.scrollView, let docView = sv.documentView else { return }
                    let maxScroll = max(docView.bounds.height - sv.contentView.bounds.height, 1)
                    let ratio = Double(sv.contentView.bounds.origin.y / maxScroll)
                    self.parent.scrollSync.editorDidScroll(ratio: ratio)
                }
            }
        }

        func textDidChange(_ notification: Notification) {
            guard let tv = textView else { return }
            isUpdatingFromDelegate = true
            parent.text = tv.string
            applyLiveMarkdownStyling()
            isUpdatingFromDelegate = false
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            applyLiveMarkdownStyling()
        }

        func applyLiveMarkdownStyling() {
            guard let tv = textView, let storage = tv.textStorage else { return }
            let raw = tv.string
            let nsText = raw as NSString
            let fullRange = NSRange(location: 0, length: nsText.length)
            guard fullRange.length > 0 else { return }

            let activeLineRange = nsText.lineRange(for: tv.selectedRange())
            let baseFont = NSFont.systemFont(ofSize: 15, weight: .regular)
            let monoFont = NSFont.monospacedSystemFont(ofSize: 13.5, weight: .regular)
            let isDark = parent.isDark
            let textColor = parent.theme.resolvedEditorTextNSColor(isDark: isDark)
            let secondaryColor = parent.theme.resolvedEditorSecondaryNSColor(isDark: isDark)
            let mutedColor = secondaryColor.withAlphaComponent(0.65)
            let inlineCodeBg = parent.theme.resolvedEditorInlineCodeNSColor(isDark: isDark)
            let inlineCodeFg = isDark
                ? NSColor(srgbRed: 0.98, green: 0.56, blue: 0.68, alpha: 1.0)
                : NSColor(srgbRed: 0.78, green: 0.16, blue: 0.36, alpha: 1.0)
            let mathFg = isDark
                ? NSColor(srgbRed: 0.67, green: 0.72, blue: 0.99, alpha: 1.0)
                : NSColor(srgbRed: 0.28, green: 0.31, blue: 0.76, alpha: 1.0)
            let accentNSColor = NSColor(parent.theme.accentColor)

            let para = NSMutableParagraphStyle()
            para.lineSpacing = 5
            para.paragraphSpacing = 4

            storage.beginEditing()
            storage.setAttributes([
                .font: baseFont,
                .foregroundColor: textColor,
                .paragraphStyle: para,
            ], range: fullRange)

            var insideCodeFence = false
            var codeFenceBodyStart: Int?
            var codeLang: String?
            var fencedRanges: [NSRange] = []

            var cursor = 0
            while cursor < nsText.length {
                let lineRange = nsText.lineRange(for: NSRange(location: cursor, length: 0))
                let lineStr = nsText.substring(with: lineRange)
                let trimmed = lineStr.trimmingCharacters(in: .whitespacesAndNewlines)
                let isActiveLine = NSIntersectionRange(lineRange, activeLineRange).length > 0
                    || (activeLineRange.length == 0 && activeLineRange.location >= lineRange.location && activeLineRange.location <= NSMaxRange(lineRange))

                if trimmed.hasPrefix("```") {
                    if insideCodeFence {
                        if let start = codeFenceBodyStart, start < lineRange.location {
                            let codeRange = NSRange(location: start, length: lineRange.location - start)
                            fencedRanges.append(codeRange)
                            styleCodeBlock(
                                storage: storage,
                                range: codeRange,
                                language: codeLang,
                                monoFont: monoFont,
                                isDark: isDark,
                                textColor: textColor
                            )
                        }
                        insideCodeFence = false
                        codeFenceBodyStart = nil
                        codeLang = nil
                    } else {
                        insideCodeFence = true
                        codeLang = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                        codeFenceBodyStart = NSMaxRange(lineRange)
                    }
                    storage.addAttributes([
                        .font: monoFont,
                        .foregroundColor: mutedColor,
                    ], range: lineRange)
                } else if !insideCodeFence {
                    if trimmed.hasPrefix("#") {
                        let hashes = trimmed.prefix { $0 == "#" }
                        let level = hashes.count
                        if (1...6).contains(level), trimmed.dropFirst(level).first == " " {
                            let sizes: [CGFloat] = [26, 22, 18.5, 16.5, 15.5, 15]
                            let headingFont = NSFont.systemFont(ofSize: sizes[level - 1], weight: .bold)
                            storage.addAttribute(.font, value: headingFont, range: lineRange)
                            let markerRange = NSRange(location: lineRange.location, length: min(level + 1, lineRange.length))
                            if !isActiveLine {
                                storage.addAttributes([
                                    .foregroundColor: secondaryColor.withAlphaComponent(0.35),
                                    .font: NSFont.systemFont(ofSize: 10),
                                ], range: markerRange)
                            } else {
                                storage.addAttribute(.foregroundColor, value: secondaryColor, range: markerRange)
                            }
                        }
                    } else if trimmed.hasPrefix(">") {
                        storage.addAttribute(.foregroundColor, value: secondaryColor, range: lineRange)
                    }
                }
                cursor = NSMaxRange(lineRange)
            }

            // Style unclosed trailing code fence gracefully if user is mid-typing
            if insideCodeFence, let start = codeFenceBodyStart, start < nsText.length {
                let codeRange = NSRange(location: start, length: nsText.length - start)
                fencedRanges.append(codeRange)
                styleCodeBlock(
                    storage: storage,
                    range: codeRange,
                    language: codeLang,
                    monoFont: monoFont,
                    isDark: isDark,
                    textColor: textColor
                )
            }

            func isInsideFence(_ range: NSRange) -> Bool {
                fencedRanges.contains { NSIntersectionRange($0, range).length > 0 }
            }

            applyInlinePattern(#"\*\*(.+?)\*\*"#, in: raw, storage: storage, activeLineRange: activeLineRange) { match, isActive in
                guard !isInsideFence(match.range) else { return }
                storage.addAttribute(.font, value: NSFont.systemFont(ofSize: 15, weight: .bold), range: match.range(at: 1))
                Self.dimDelimiters(storage: storage, full: match.range, inner: match.range(at: 1), isActive: isActive, secondaryColor: secondaryColor)
            }

            applyInlinePattern(#"(?<!\*)\*(?!\*)(.+?)(?<!\*)\*(?!\*)"#, in: raw, storage: storage, activeLineRange: activeLineRange) { match, isActive in
                guard !isInsideFence(match.range) else { return }
                let italicFont = NSFontManager.shared.convert(baseFont, toHaveTrait: .italicFontMask)
                storage.addAttribute(.font, value: italicFont, range: match.range(at: 1))
                Self.dimDelimiters(storage: storage, full: match.range, inner: match.range(at: 1), isActive: isActive, secondaryColor: secondaryColor)
            }

            applyInlinePattern(#"`([^`\n]+)`"#, in: raw, storage: storage, activeLineRange: activeLineRange) { match, isActive in
                guard !isInsideFence(match.range) else { return }
                storage.addAttributes([
                    .font: monoFont,
                    .backgroundColor: inlineCodeBg,
                    .foregroundColor: inlineCodeFg,
                ], range: match.range(at: 1))
                Self.dimDelimiters(storage: storage, full: match.range, inner: match.range(at: 1), isActive: isActive, secondaryColor: secondaryColor)
            }

            applyInlinePattern(#"\$\$?([^\$\n]+?)\$\$?"#, in: raw, storage: storage, activeLineRange: activeLineRange) { match, isActive in
                guard !isInsideFence(match.range) else { return }
                let rawMath = nsText.substring(with: match.range(at: 1))
                let preview = MarkdownEngine.renderLaTeXUnicode(rawMath)
                let mathFont = NSFont(name: "Times New Roman", size: 16) ?? NSFont.systemFont(ofSize: 15.5, weight: .medium)
                storage.addAttributes([
                    .font: mathFont,
                    .foregroundColor: mathFg,
                    .backgroundColor: mathFg.withAlphaComponent(isDark ? 0.14 : 0.09),
                    .toolTip: "LaTeX: \(preview)",
                ], range: match.range)
                if !isActive {
                    Self.dimDelimiters(storage: storage, full: match.range, inner: match.range(at: 1), isActive: false, secondaryColor: secondaryColor)
                }
            }

            let refs = MarkdownEngine.extractReferences(from: raw)
            for ref in refs {
                guard !isInsideFence(ref.range) else { continue }
                var comps = URLComponents()
                comps.scheme = "folia-ref"
                comps.host = "open"
                comps.queryItems = [
                    URLQueryItem(name: "key", value: ref.targetKey),
                    ref.anchorPage.map { URLQueryItem(name: "page", value: String($0)) },
                ].compactMap { $0 }
                guard let url = comps.url else { continue }

                let isActive = NSIntersectionRange(ref.range, activeLineRange).length > 0
                if let labelRange = ref.labelRange {
                    storage.addAttributes([
                        .link: url,
                        .foregroundColor: accentNSColor,
                        .backgroundColor: accentNSColor.withAlphaComponent(isDark ? 0.18 : 0.12),
                        .underlineStyle: NSUnderlineStyle.single.rawValue,
                    ], range: labelRange)
                    Self.dimDelimiters(storage: storage, full: ref.range, inner: labelRange, isActive: isActive, secondaryColor: secondaryColor)
                } else {
                    storage.addAttributes([
                        .link: url,
                        .foregroundColor: accentNSColor,
                        .backgroundColor: accentNSColor.withAlphaComponent(isDark ? 0.16 : 0.11),
                        .underlineStyle: NSUnderlineStyle.single.rawValue,
                    ], range: ref.range)
                }
            }

            storage.endEditing()
        }

        private func styleCodeBlock(
            storage: NSTextStorage,
            range: NSRange,
            language: String?,
            monoFont: NSFont,
            isDark: Bool,
            textColor: NSColor
        ) {
            let codeBg = parent.theme.resolvedEditorCodeBlockNSColor(isDark: isDark)
            let codePara = NSMutableParagraphStyle()
            codePara.lineSpacing = 3.5
            codePara.paragraphSpacing = 0

            storage.addAttributes([
                .font: monoFont,
                .backgroundColor: codeBg,
                .foregroundColor: textColor,
                .paragraphStyle: codePara,
            ], range: range)

            // Plain text / ASCII tree blocks (```text, ```txt, ```) should stay clean monospace without false keyword/comment coloring
            let normalizedLang = (language ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let skipSyntaxLangs: Set<String> = ["", "text", "txt", "plain", "plaintext", "ascii", "markdown", "md"]
            guard !skipSyntaxLangs.contains(normalizedLang) else { return }

            let codeText = (storage.string as NSString).substring(with: range)
            let tokens = MarkdownEngine.syntaxHighlight(code: codeText, language: language)
            for (localRange, kind) in tokens {
                let global = NSRange(location: range.location + localRange.location, length: localRange.length)
                guard NSMaxRange(global) <= storage.length else { continue }
                let color: NSColor
                switch kind {
                case .keyword:
                    color = isDark
                        ? NSColor(srgbRed: 0.99, green: 0.48, blue: 0.68, alpha: 1.0)
                        : NSColor(srgbRed: 0.68, green: 0.12, blue: 0.45, alpha: 1.0)
                case .string:
                    color = isDark
                        ? NSColor(srgbRed: 0.99, green: 0.56, blue: 0.46, alpha: 1.0)
                        : NSColor(srgbRed: 0.76, green: 0.18, blue: 0.14, alpha: 1.0)
                case .comment:
                    color = isDark
                        ? NSColor(srgbRed: 0.50, green: 0.74, blue: 0.56, alpha: 1.0)
                        : NSColor(srgbRed: 0.24, green: 0.50, blue: 0.30, alpha: 1.0)
                case .number:
                    color = isDark
                        ? NSColor(srgbRed: 0.52, green: 0.76, blue: 0.99, alpha: 1.0)
                        : NSColor(srgbRed: 0.12, green: 0.36, blue: 0.78, alpha: 1.0)
                case .typeName:
                    color = isDark
                        ? NSColor(srgbRed: 0.48, green: 0.84, blue: 0.86, alpha: 1.0)
                        : NSColor(srgbRed: 0.10, green: 0.48, blue: 0.54, alpha: 1.0)
                }
                storage.addAttribute(.foregroundColor, value: color, range: global)
            }
        }

        private func applyInlinePattern(
            _ pattern: String,
            in text: String,
            storage: NSTextStorage,
            activeLineRange: NSRange,
            apply: (NSTextCheckingResult, Bool) -> Void
        ) {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { return }
            let full = NSRange(location: 0, length: (text as NSString).length)
            for match in regex.matches(in: text, range: full) {
                let isActive = NSIntersectionRange(match.range, activeLineRange).length > 0
                apply(match, isActive)
            }
        }

        private static func dimDelimiters(
            storage: NSTextStorage,
            full: NSRange,
            inner: NSRange,
            isActive: Bool,
            secondaryColor: NSColor
        ) {
            let leadingLen = inner.location - full.location
            let trailingStart = NSMaxRange(inner)
            let trailingLen = NSMaxRange(full) - trailingStart
            let attrs: [NSAttributedString.Key: Any] = isActive
                ? [.foregroundColor: secondaryColor]
                : [.foregroundColor: secondaryColor.withAlphaComponent(0.32), .font: NSFont.systemFont(ofSize: 8)]

            if leadingLen > 0 {
                storage.addAttributes(attrs, range: NSRange(location: full.location, length: leadingLen))
            }
            if trailingLen > 0 {
                storage.addAttributes(attrs, range: NSRange(location: trailingStart, length: trailingLen))
            }
        }
    }
}
