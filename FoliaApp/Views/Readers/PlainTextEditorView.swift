import AppKit
import FoliaCore
import FoliaReader
import SwiftUI

struct PlainTextEditorContainerView: View {
    @Environment(AppState.self) private var appState
    let document: Document

    @State private var text: String = ""
    @State private var encoding: DetectedTextEncoding = .utf8
    @State private var showLineNumbers = true
    @State private var jumpToLine: Int?
    @State private var saveTask: Task<Void, Never>?
    @State private var lastSavedAt: Date?
    @State private var hasUnsavedChanges = false
    @State private var isLoaded = false
    @State private var isProgrammaticEncodingChange = false

    private var fileURL: URL? {
        appState.libraryManager?.paths.resolveRelativePath(document.fileRelPath)
    }

    var body: some View {
        let isDark = appState.resolvedColorScheme == .dark
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Toggle(appState.tr("行号", "Line Numbers"), isOn: $showLineNumbers)
                    .toggleStyle(.checkbox)
                    .controlSize(.small)

                Divider().frame(height: 14)

                Picker(appState.tr("字符编码", "Encoding"), selection: $encoding) {
                    ForEach(DetectedTextEncoding.allCases) { enc in
                        Text(enc.rawValue).tag(enc)
                    }
                }
                .frame(width: 190)
                .controlSize(.small)
                .onChange(of: encoding) { _, newEnc in
                    guard !isProgrammaticEncodingChange else { return }
                    reloadWithEncoding(newEnc)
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

                let lineCount = text.isEmpty ? 0 : text.components(separatedBy: "\n").count
                Text(appState.tr("\(lineCount) 行", "\(lineCount) lines"))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 14)
            .frame(height: 48)
            .background(appState.theme.resolvedReaderSubbarColor(isDark: isDark))

            Divider()

            PlainTextKit2View(
                documentID: document.id,
                text: $text,
                showLineNumbers: showLineNumbers,
                theme: appState.theme,
                isDark: isDark,
                jumpToLine: $jumpToLine
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
        }
        .task(id: document.id) {
            await loadInitialAsync()
        }
        .onChange(of: text) { _, updated in
            guard isLoaded else { return }
            hasUnsavedChanges = true
            guard appState.settings.autoSaveEdits else { return }
            saveTask?.cancel()
            let targetDoc = document
            let targetEnc = encoding
            saveTask = Task {
                try? await Task.sleep(for: .milliseconds(550))
                guard !Task.isCancelled else { return }
                await appState.saveTextContent(updated, for: targetDoc, encoding: targetEnc)
                hasUnsavedChanges = false
                lastSavedAt = Date()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .foliaSaveActiveDocument)) { note in
            let targetID = note.object as? String
            if targetID == nil || targetID == document.id {
                saveNow()
            }
        }
        .onChange(of: appState.pendingJumpTarget) { _, target in
            guard let target, target.documentID == document.id else { return }
            jumpToLine = target.lineNumber
        }
    }

    private func loadInitialAsync() async {
        isLoaded = false
        hasUnsavedChanges = false
        lastSavedAt = nil
        let requestedID = document.id
        guard let url = fileURL else {
            self.text = ""
            return
        }
        let loaded = await Task.detached(priority: .userInitiated) {
            try? PlainTextEngine.read(url: url)
        }.value
        guard !Task.isCancelled, document.id == requestedID else { return }
        if let loaded {
            let normalized = loaded.text
                .replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\r", with: "\n")
            isProgrammaticEncodingChange = true
            self.encoding = loaded.encoding
            self.text = normalized
            DispatchQueue.main.async {
                self.isProgrammaticEncodingChange = false
                self.isLoaded = true
            }
        } else {
            self.text = ""
            self.isLoaded = true
        }
    }

    private func saveNow() {
        guard isLoaded else { return }
        saveTask?.cancel()
        let latest = text
        let targetDoc = document
        let targetEnc = encoding
        Task {
            await appState.saveTextContent(latest, for: targetDoc, encoding: targetEnc)
            hasUnsavedChanges = false
            lastSavedAt = Date()
        }
    }

    private func reloadWithEncoding(_ targetEncoding: DetectedTextEncoding) {
        guard isLoaded, let url = fileURL else { return }
        Task {
            let decoded: String? = await Task.detached(priority: .userInitiated) {
                guard let data = try? Data(contentsOf: url) else { return nil }
                return String(data: data, encoding: targetEncoding.stringEncoding)
            }.value
            if let decoded {
                let normalized = decoded
                    .replacingOccurrences(of: "\r\n", with: "\n")
                    .replacingOccurrences(of: "\r", with: "\n")
                isLoaded = false
                self.text = normalized
                DispatchQueue.main.async { self.isLoaded = true }
            }
        }
    }
}

// MARK: - Viewport-Lazy TextKit 2 Line Number Gutter (Handles 100k+ Lines Without Texture Overflow)

private final class TextKit2LineGutterView: NSView {
    weak var textView: NSTextView?
    weak var scrollView: NSScrollView?
    var gutterBackground: NSColor = .controlBackgroundColor
    var lineNumberColor: NSColor = .secondaryLabelColor
    var separatorColor: NSColor = NSColor.separatorColor.withAlphaComponent(0.35)
    private var cachedLineOffsets: [Int] = [0]
    private var cachedTextLength: Int = -1

    override var isFlipped: Bool { true }

    func invalidateLineIndex(for text: String) {
        let ns = text as NSString
        cachedTextLength = ns.length
        var offsets: [Int] = [0]
        offsets.reserveCapacity(max(64, ns.length / 40))
        var idx = 0
        while idx < ns.length {
            if ns.character(at: idx) == 0x0A {
                offsets.append(idx + 1)
            }
            idx += 1
        }
        cachedLineOffsets = offsets
        needsDisplay = true
    }

    private func lineNumber(forCharOffset offset: Int) -> Int {
        var low = 0
        var high = cachedLineOffsets.count - 1
        while low <= high {
            let mid = (low + high) / 2
            if cachedLineOffsets[mid] <= offset {
                low = mid + 1
            } else {
                high = mid - 1
            }
        }
        return max(1, low)
    }

    override func draw(_ dirtyRect: NSRect) {
        gutterBackground.setFill()
        dirtyRect.fill()

        separatorColor.setFill()
        NSRect(x: bounds.width - 1, y: dirtyRect.minY, width: 1, height: dirtyRect.height).fill()

        guard let tv = textView,
              let sv = scrollView,
              let tlm = tv.textLayoutManager,
              let tcm = tlm.textContentManager
        else { return }

        if cachedTextLength != (tv.string as NSString).length {
            invalidateLineIndex(for: tv.string)
        }

        let visibleRect = sv.contentView.bounds
        let insetTop = tv.textContainerInset.height
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .regular),
            .foregroundColor: lineNumberColor,
        ]

        let docStart = tcm.documentRange.location
        let startLocation = tlm.textViewportLayoutController.viewportRange?.location ?? docStart

        tlm.enumerateTextLayoutFragments(from: startLocation, options: [.ensuresLayout]) { fragment in
            let frame = fragment.layoutFragmentFrame
            let y = frame.minY + insetTop - visibleRect.origin.y
            if y > bounds.height + 24 {
                return false
            }
            if y + frame.height >= -24 {
                let charOffset = tcm.offset(from: docStart, to: fragment.rangeInElement.location)
                let num = self.lineNumber(forCharOffset: max(0, charOffset))
                let label = "\(num)" as NSString
                let size = label.size(withAttributes: attrs)
                let firstLineHeight = fragment.textLineFragments.first?.typographicBounds.height ?? 18
                let baselineY = y + max(0, (firstLineHeight - size.height) * 0.5)
                label.draw(at: NSPoint(x: self.bounds.width - size.width - 10, y: baselineY), withAttributes: attrs)
            }
            return true
        }
    }
}

private final class PlainTextEditorHostView: NSView {
    let gutterView = TextKit2LineGutterView()
    let scrollView = NSScrollView()
    let textView: NSTextView
    private var gutterWidthConstraint: NSLayoutConstraint?

    override init(frame frameRect: NSRect) {
        self.textView = NSTextView(usingTextLayoutManager: true)
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = true

        gutterView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = true
        scrollView.contentView.postsBoundsChangedNotifications = true

        textView.isRichText = false
        textView.isEditable = true
        textView.isSelectable = true
        textView.allowsUndo = true
        textView.usesFindBar = true
        textView.isContinuousSpellCheckingEnabled = false
        textView.isGrammarCheckingEnabled = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.autoresizingMask = [.width]
        textView.frame = NSRect(x: 0, y: 0, width: 640, height: 480)
        textView.textContainer?.widthTracksTextView = true
        textView.drawsBackground = true
        textView.textContainerInset = NSSize(width: 20, height: 18)

        scrollView.documentView = textView
        gutterView.textView = textView
        gutterView.scrollView = scrollView

        addSubview(gutterView)
        addSubview(scrollView)

        let gw = gutterView.widthAnchor.constraint(equalToConstant: 54)
        gutterWidthConstraint = gw
        NSLayoutConstraint.activate([
            gutterView.leadingAnchor.constraint(equalTo: leadingAnchor),
            gutterView.topAnchor.constraint(equalTo: topAnchor),
            gutterView.bottomAnchor.constraint(equalTo: bottomAnchor),
            gw,

            scrollView.leadingAnchor.constraint(equalTo: gutterView.trailingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) not supported")
    }

    func setShowLineNumbers(_ show: Bool) {
        gutterView.isHidden = !show
        gutterWidthConstraint?.constant = show ? 54 : 0
    }

    override func layout() {
        super.layout()
        let contentWidth = scrollView.contentSize.width
        if contentWidth > 40 {
            if abs(textView.frame.width - contentWidth) > 1 {
                textView.setFrameSize(NSSize(width: contentWidth, height: max(textView.frame.height, scrollView.contentSize.height)))
            }
            textView.textContainer?.widthTracksTextView = true
        }
        gutterView.needsDisplay = true
    }
}

private struct PlainTextKit2View: NSViewRepresentable {
    let documentID: String
    @Binding var text: String
    let showLineNumbers: Bool
    let theme: FoliaThemePalette
    let isDark: Bool
    @Binding var jumpToLine: Int?

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeNSView(context: Context) -> PlainTextEditorHostView {
        let host = PlainTextEditorHostView(frame: .zero)
        host.setShowLineNumbers(showLineNumbers)
        host.textView.delegate = context.coordinator

        context.coordinator.hostView = host
        context.coordinator.applyTheme(theme, isDark: isDark)
        context.coordinator.lastDocumentID = documentID
        context.coordinator.startObserving()
        context.coordinator.setText(text)
        return host
    }

    func updateNSView(_ host: PlainTextEditorHostView, context: Context) {
        context.coordinator.parent = self
        host.setShowLineNumbers(showLineNumbers)

        let themeKey = "\(theme.mode.rawValue)-\(isDark)"
        if context.coordinator.lastThemeKey != themeKey {
            context.coordinator.applyTheme(theme, isDark: isDark)
        }

        let docChanged = context.coordinator.lastDocumentID != documentID
        if (!context.coordinator.isUpdating && host.textView.string != text) || docChanged {
            context.coordinator.lastDocumentID = documentID
            context.coordinator.setText(text)
            if docChanged {
                host.scrollView.contentView.scroll(to: .zero)
                host.scrollView.reflectScrolledClipView(host.scrollView.contentView)
            }
        }

        if let line = jumpToLine {
            let lines = host.textView.string.components(separatedBy: "\n")
            let targetIdx = max(0, min(line - 1, max(0, lines.count - 1)))
            var offset = 0
            for i in 0..<targetIdx {
                offset += (lines[i] as NSString).length + 1
            }
            let len = targetIdx < lines.count ? (lines[targetIdx] as NSString).length : 0
            let range = NSRange(location: offset, length: len)
            host.textView.scrollRangeToVisible(range)
            host.textView.setSelectedRange(range)
            host.gutterView.needsDisplay = true
            DispatchQueue.main.async { self.jumpToLine = nil }
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: PlainTextKit2View
        weak var hostView: PlainTextEditorHostView?
        var isUpdating = false
        var lastDocumentID: String = ""
        var lastThemeKey: String = ""
        private nonisolated(unsafe) var observers: [NSObjectProtocol] = []

        init(parent: PlainTextKit2View) { self.parent = parent }

        deinit {
            for obs in observers {
                NotificationCenter.default.removeObserver(obs)
            }
        }

        func startObserving() {
            guard let host = hostView else { return }
            let boundsObs = NotificationCenter.default.addObserver(
                forName: NSView.boundsDidChangeNotification,
                object: host.scrollView.contentView,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    self?.hostView?.gutterView.needsDisplay = true
                }
            }
            let frameObs = NotificationCenter.default.addObserver(
                forName: NSView.frameDidChangeNotification,
                object: host.scrollView,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    self?.hostView?.gutterView.needsDisplay = true
                }
            }
            host.scrollView.postsFrameChangedNotifications = true
            observers.append(contentsOf: [boundsObs, frameObs])
        }

        func applyTheme(_ theme: FoliaThemePalette, isDark: Bool) {
            lastThemeKey = "\(theme.mode.rawValue)-\(isDark)"
            guard let host = hostView else { return }
            let paper = theme.resolvedEditorPaperNSColor(isDark: isDark)
            let fg = theme.resolvedEditorTextNSColor(isDark: isDark)
            let secondary = theme.resolvedEditorSecondaryNSColor(isDark: isDark)
            let gutterBg = theme.resolvedRulerBackgroundNSColor(isDark: isDark)

            host.scrollView.backgroundColor = paper
            host.textView.backgroundColor = paper
            host.textView.textColor = fg
            host.textView.insertionPointColor = fg
            host.gutterView.gutterBackground = gutterBg
            host.gutterView.lineNumberColor = secondary.withAlphaComponent(0.75)
            host.gutterView.separatorColor = secondary.withAlphaComponent(0.18)

            let para = NSMutableParagraphStyle()
            para.lineSpacing = 5
            let font = NSFont.monospacedSystemFont(ofSize: 14, weight: .regular)
            let attrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: fg,
                .paragraphStyle: para,
            ]
            host.textView.font = font
            host.textView.defaultParagraphStyle = para
            host.textView.typingAttributes = attrs

            if let storage = host.textView.textStorage, storage.length > 0 {
                storage.beginEditing()
                storage.setAttributes(attrs, range: NSRange(location: 0, length: storage.length))
                storage.endEditing()
            }
            host.gutterView.needsDisplay = true
        }

        func setText(_ content: String) {
            guard let host = hostView else { return }
            isUpdating = true
            host.textView.string = content
            applyTheme(parent.theme, isDark: parent.isDark)
            host.gutterView.invalidateLineIndex(for: content)
            isUpdating = false
        }

        func textDidChange(_ notification: Notification) {
            guard let host = hostView else { return }
            isUpdating = true
            let current = host.textView.string
            parent.text = current
            host.gutterView.invalidateLineIndex(for: current)
            isUpdating = false
        }
    }
}
