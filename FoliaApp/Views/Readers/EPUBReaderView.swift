import AppKit
import FoliaCore
import FoliaReader
import SwiftUI
import WebKit

private enum EPUBLayoutMode: String, CaseIterable, Identifiable {
    case paginated
    case scroll

    var id: String { rawValue }

    func title(english: Bool) -> String {
        switch self {
        case .paginated: return english ? "Paginated" : "翻页"
        case .scroll: return english ? "Scroll" : "滚动"
        }
    }
}

private enum EPUBSpreadMode: String, CaseIterable, Identifiable {
    case auto
    case single

    var id: String { rawValue }

    func title(english: Bool) -> String {
        switch self {
        case .auto: return english ? "Auto Two-Page" : "自动双页"
        case .single: return english ? "Single Page" : "单页"
        }
    }
}

private struct EPUBPageCommand: Equatable {
    enum Action: Equatable {
        case next
        case previous
        case scrollToChapter(Int)
        case scrollToRatio(Double)
    }

    let id = UUID()
    let action: Action
}

struct EPUBReaderContainerView: View {
    @Environment(AppState.self) private var appState
    let document: Document

    @AppStorage("com.folia.epub.layoutMode") private var layoutModeRaw: String = EPUBLayoutMode.paginated.rawValue
    @AppStorage("com.folia.epub.spreadMode") private var spreadModeRaw: String = EPUBSpreadMode.auto.rawValue

    @State private var package: EPUBPackage?
    @State private var continuousScroll: (bookRoot: URL, html: URL?)?
    @State private var loadError: String?
    @State private var currentChapterIndex: Int = 0
    @State private var startChapterAtEnd: Bool = false
    @State private var currentPageInChapter: Int = 1
    @State private var totalPagesInChapter: Int = 1
    @State private var scrollProgressRatio: Double = 0
    @State private var isShowingTwoPages: Bool = false
    @State private var pageCommand: EPUBPageCommand?
    @State private var showTOC = false
    @State private var tocWidth: CGFloat = 260
    @State private var showAppearancePopover = false
    @State private var hoverLeftEdge = false
    @State private var hoverRightEdge = false
    @State private var hoverReaderArea = false

    private var layoutMode: EPUBLayoutMode {
        EPUBLayoutMode(rawValue: layoutModeRaw) ?? .paginated
    }

    private var spreadMode: EPUBSpreadMode {
        EPUBSpreadMode(rawValue: spreadModeRaw) ?? .auto
    }

    private var resolvedPaper: (bg: String, fg: String, link: String, isMonochrome: Bool) {
        EPUBEngine.resolvedPaperColors(
            theme: appState.settings.epubTheme,
            fallbackAppTheme: appState.settings.themeMode,
            systemIsDark: appState.resolvedColorScheme == .dark
        )
    }

    private var paperColor: Color {
        Color(hex: resolvedPaper.bg)
    }

    private var isPaperDark: Bool {
        if appState.settings.epubTheme == .midnight || appState.settings.epubTheme == .obsidian {
            return true
        }
        if appState.settings.epubTheme == .followApp {
            return appState.resolvedColorScheme == .dark
        }
        return false
    }

    var body: some View {
        @Bindable var state = appState
        let isDark = appState.resolvedColorScheme == .dark

        VStack(spacing: 0) {
            // Minimalist Apple Books-style reader subbar blending seamlessly into the book canvas
            HStack(spacing: 10) {
                Button {
                    withAnimation(FoliaMotion.snappy()) { showTOC.toggle() }
                } label: {
                    Image(systemName: "list.bullet")
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(showTOC ? appState.theme.accentColor : Color.primary)
                }
                .buttonStyle(FoliaHoverIconButtonStyle(isActive: showTOC, accentColor: appState.theme.accentColor, size: 28))
                .help(appState.tr("章节目录", "Table of Contents"))

                if let pkg = package, !pkg.chapters.isEmpty {
                    let safeIdx = min(max(0, currentChapterIndex), pkg.chapters.count - 1)
                    Text(pkg.title)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)

                    Text("·")
                        .foregroundStyle(.quaternary)

                    Text(pkg.chapters[safeIdx].title)
                        .font(.system(size: 12.5))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }

                Spacer()

                // Paginated / Continuous Scroll toggle
                Picker("", selection: $layoutModeRaw) {
                    ForEach(EPUBLayoutMode.allCases) { mode in
                        Text(mode.title(english: appState.isEnglish)).tag(mode.rawValue)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 112)
                .controlSize(.small)

                Button {
                    showAppearancePopover.toggle()
                } label: {
                    Text("Aa")
                        .font(.system(size: 13.5, weight: .semibold, design: .serif))
                        .foregroundStyle(showAppearancePopover ? appState.theme.accentColor : Color.primary)
                }
                .buttonStyle(FoliaHoverIconButtonStyle(isActive: showAppearancePopover, accentColor: appState.theme.accentColor, size: 28))
                .help(appState.tr("阅读排版设置", "Themes & Settings"))
                .popover(isPresented: $showAppearancePopover, arrowEdge: .bottom) {
                    VStack(alignment: .leading, spacing: 14) {
                        Text(appState.tr("阅读与排版", "Reading & Typography"))
                            .font(.headline)

                        HStack {
                            Text(appState.tr("阅读模式", "Reading Mode"))
                                .font(.callout)
                            Spacer()
                            Picker("", selection: $layoutModeRaw) {
                                ForEach(EPUBLayoutMode.allCases) { mode in
                                    Text(mode.title(english: appState.isEnglish)).tag(mode.rawValue)
                                }
                            }
                            .labelsHidden()
                            .pickerStyle(.segmented)
                            .frame(width: 132)
                        }

                        if layoutMode == .paginated {
                            HStack {
                                Text(appState.tr("版面视图", "Page Spread"))
                                    .font(.callout)
                                Spacer()
                                Picker("", selection: $spreadModeRaw) {
                                    ForEach(EPUBSpreadMode.allCases) { sp in
                                        Text(sp.title(english: appState.isEnglish)).tag(sp.rawValue)
                                    }
                                }
                                .labelsHidden()
                                .pickerStyle(.segmented)
                                .frame(width: 156)
                            }
                        }

                        Divider()

                        Picker(appState.tr("纸张色调", "Paper Tone"), selection: $state.settings.epubTheme) {
                            ForEach(EPUBTheme.allCases) { theme in
                                Text(theme.localizedName(english: appState.isEnglish)).tag(theme)
                            }
                        }

                        HStack(spacing: 10) {
                            Text(appState.tr("字号", "Size"))
                                .font(.callout)
                            Spacer()
                            Button {
                                state.settings.epubFontSize = max(13, state.settings.epubFontSize - 1)
                            } label: {
                                Text("A-")
                                    .font(.system(size: 12, weight: .medium))
                                    .frame(width: 32, height: 24)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)

                            Text("\(Int(appState.settings.epubFontSize))px")
                                .font(.caption.monospacedDigit())
                                .frame(width: 38)

                            Button {
                                state.settings.epubFontSize = min(28, state.settings.epubFontSize + 1)
                            } label: {
                                Text("A+")
                                    .font(.system(size: 13, weight: .semibold))
                                    .frame(width: 32, height: 24)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }

                        HStack {
                            Text(appState.tr(
                                String(format: "行距 %.2f", appState.settings.epubLineHeight),
                                String(format: "Line Height %.2f", appState.settings.epubLineHeight)
                            ))
                            .font(.caption)
                            Slider(value: $state.settings.epubLineHeight, in: 1.3...2.2, step: 0.05)
                        }
                    }
                    .padding(16)
                    .frame(width: 310)
                }
            }
            .padding(.horizontal, 14)
            .frame(height: 48)
            .background(paperColor)

            Divider().opacity(0.45)

            if let error = loadError {
                VStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.largeTitle)
                        .foregroundStyle(.orange)
                    Text(error)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 24)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(paperColor)
            } else if let pkg = package, !pkg.chapters.isEmpty,
                      layoutMode == .paginated || continuousScroll?.bookRoot == pkg.rootURL {
                let safeIdx = min(max(0, currentChapterIndex), pkg.chapters.count - 1)
                let chapter = pkg.chapters[safeIdx]
                let activeURL = (layoutMode == .scroll)
                    ? (continuousScroll?.html ?? pkg.chapterURL(for: chapter))
                    : pkg.chapterURL(for: chapter)
                let prevURL: URL? = (layoutMode == .paginated && safeIdx > 0)
                    ? pkg.chapterURL(for: pkg.chapters[safeIdx - 1])
                    : nil
                let nextURL: URL? = (layoutMode == .paginated && safeIdx + 1 < pkg.chapters.count)
                    ? pkg.chapterURL(for: pkg.chapters[safeIdx + 1])
                    : nil

                HStack(spacing: 0) {
                    // Resizable, large-font (13pt) Table of Contents Sidebar
                    if showTOC {
                        VStack(alignment: .leading, spacing: 0) {
                            HStack {
                                Text(appState.tr("章节目录", "Contents"))
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Text("\(pkg.chapters.count)")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.tertiary)
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)

                            Divider()

                            ScrollView {
                                LazyVStack(alignment: .leading, spacing: 3) {
                                    ForEach(pkg.chapters) { ch in
                                        let active = (ch.index == safeIdx)
                                        Button {
                                            startChapterAtEnd = false
                                            currentChapterIndex = ch.index
                                            if layoutMode == .scroll {
                                                pageCommand = EPUBPageCommand(action: .scrollToChapter(ch.index))
                                            }
                                        } label: {
                                            HStack(spacing: 8) {
                                                Text(ch.title)
                                                    .font(.system(size: 13, weight: active ? .semibold : .regular))
                                                    .foregroundStyle(active ? appState.theme.accentColor : .primary)
                                                    .lineLimit(2)
                                                    .multilineTextAlignment(.leading)
                                                Spacer(minLength: 4)
                                                Text("\(ch.index + 1)")
                                                    .font(.system(size: 11.5).monospacedDigit())
                                                    .foregroundStyle(.tertiary)
                                            }
                                            .padding(.horizontal, 10)
                                            .padding(.vertical, 7)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                            .contentShape(Rectangle())
                                        }
                                        .buttonStyle(FoliaHoverRowButtonStyle(cornerRadius: 7, accentColor: appState.theme.accentColor, isSelected: active))
                                        .help(ch.title)
                                    }
                                }
                                .padding(8)
                            }
                        }
                        .frame(width: tocWidth)
                        .background(appState.theme.resolvedSidebarColor(isDark: isDark))

                        FoliaOutlineResizeHandle(width: $tocWidth, minWidth: 200, maxWidth: 560)
                    }

                    // Main Apple Books Reading Stage
                    VStack(spacing: 0) {
                        ZStack {
                            paperColor

                            EPUBWebView(
                                contentURL: activeURL,
                                prevChapterURL: prevURL,
                                nextChapterURL: nextURL,
                                rootAccessURL: pkg.rootURL,
                                css: EPUBEngine.readerCSS(
                                    fontFamily: appState.settings.epubFontFamily,
                                    fontSize: appState.settings.epubFontSize,
                                    lineHeight: appState.settings.epubLineHeight,
                                    theme: appState.settings.epubTheme,
                                    fallbackAppTheme: appState.settings.themeMode,
                                    systemIsDark: isDark,
                                    paginated: layoutMode == .paginated
                                ),
                                paperBgHex: resolvedPaper.bg,
                                isPaperDark: isPaperDark,
                                paginated: layoutMode == .paginated,
                                allowTwoPageSpread: spreadMode == .auto,
                                hasPrevChapter: safeIdx > 0,
                                hasNextChapter: safeIdx + 1 < pkg.chapters.count,
                                startAtEnd: startChapterAtEnd,
                                initialChapterForScroll: safeIdx,
                                initialScrollOffset: (safeIdx == document.readingProgress?.chapterIndex && !startChapterAtEnd)
                                    ? (document.readingProgress?.scrollOffset ?? 0)
                                    : 0,
                                pageCommand: pageCommand,
                                onPageMetricsChanged: { page, total, twoUp in
                                    currentPageInChapter = page
                                    totalPagesInChapter = max(total, 1)
                                    isShowingTwoPages = twoUp
                                },
                                onContinuousScrollUpdated: { activeChIdx, ratio in
                                    if activeChIdx >= 0 && activeChIdx < pkg.chapters.count && activeChIdx != currentChapterIndex {
                                        currentChapterIndex = activeChIdx
                                    }
                                    scrollProgressRatio = ratio
                                    appState.updateReadingProgress(
                                        for: document.id,
                                        progress: ReadingProgress(chapterIndex: max(0, activeChIdx), scrollOffset: ratio)
                                    )
                                },
                                onRequestNextChapter: {
                                    goToNextChapter()
                                },
                                onRequestPrevChapter: {
                                    goToPreviousChapter(landAtEnd: true)
                                },
                                onPaginatedProgressChanged: { ratio in
                                    appState.updateReadingProgress(
                                        for: document.id,
                                        progress: ReadingProgress(chapterIndex: safeIdx, scrollOffset: ratio)
                                    )
                                }
                            )
                            // A layout switch replaces the deck so scroll mode releases the adjacent web views.
                            .id(layoutMode)

                            // Note: The two-page book spine gutter shadow is rendered INSIDE EPUBWebView
                            // beneath #folia-curl-canvas so the physical curling paper sheet cleanly occludes it!

                            // Floating Left & Right edge page-turn chevrons (Paginated Mode ONLY)
                            if layoutMode == .paginated {
                                HStack {
                                    edgePageTurnButton(
                                        systemImage: "chevron.left",
                                        disabled: safeIdx == 0 && currentPageInChapter <= 1,
                                        isVisible: hoverLeftEdge || hoverReaderArea,
                                        isEmphasized: hoverLeftEdge
                                    ) {
                                        triggerPageTurn(.previous)
                                    }
                                    .onHover { hoverLeftEdge = $0 }

                                    Spacer()

                                    edgePageTurnButton(
                                        systemImage: "chevron.right",
                                        disabled: safeIdx >= pkg.chapters.count - 1 && currentPageInChapter >= totalPagesInChapter,
                                        isVisible: hoverRightEdge || hoverReaderArea,
                                        isEmphasized: hoverRightEdge
                                    ) {
                                        triggerPageTurn(.next)
                                    }
                                    .onHover { hoverRightEdge = $0 }
                                }
                                .padding(.horizontal, 12)
                            }
                        }
                        .onHover { hoverReaderArea = $0 }

                        // Clean Apple Books-style Bottom Progress Footer Bar
                        readerFooterBar(package: pkg, chapterIndex: safeIdx)
                    }
                }
            } else {
                ProgressView {
                    if package != nil, layoutMode == .scroll {
                        Text(appState.tr("正在准备滚动阅读…", "Preparing scroll view…"))
                    } else {
                        Text(document.fileFormat.requiresTranscoding
                            ? appState.tr("正在静默转码电子书…", "Transcoding e-book…")
                            : appState.tr("正在解包 EPUB…", "Preparing EPUB…"))
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(paperColor)
            }
        }
        .background(paperColor)
        .onKeyPress(.rightArrow) {
            guard layoutMode == .paginated else { return .ignored }
            triggerPageTurn(.next)
            return .handled
        }
        .onKeyPress(.leftArrow) {
            guard layoutMode == .paginated else { return .ignored }
            triggerPageTurn(.previous)
            return .handled
        }
        .onKeyPress(.space) {
            guard layoutMode == .paginated else { return .ignored }
            triggerPageTurn(.next)
            return .handled
        }
        .task(id: document.id) {
            await prepareEbook()
        }
        .task(id: layoutMode == .scroll ? package?.rootURL : nil) {
            guard layoutMode == .scroll, let package, continuousScroll?.bookRoot != package.rootURL else { return }
            let html = await Task.detached(priority: .userInitiated) {
                try? EPUBEngine.prepareContinuousScrollHTML(for: package)
            }.value
            guard !Task.isCancelled else { return }
            continuousScroll = (package.rootURL, html)
        }
        .onChange(of: currentChapterIndex) { _, newIdx in
            if layoutMode == .paginated {
                appState.updateReadingProgress(
                    for: document.id,
                    progress: ReadingProgress(chapterIndex: newIdx, scrollOffset: 0)
                )
            }
        }
        .onChange(of: appState.pendingJumpTarget) { _, target in
            guard let target, target.documentID == document.id, let chapter = target.pageIndex else { return }
            startChapterAtEnd = false
            currentChapterIndex = chapter
            if layoutMode == .scroll {
                pageCommand = EPUBPageCommand(action: .scrollToChapter(chapter))
            }
        }
    }

    @ViewBuilder
    private func edgePageTurnButton(
        systemImage: String,
        disabled: Bool,
        isVisible: Bool,
        isEmphasized: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(isPaperDark ? Color.white.opacity(0.88) : Color.black.opacity(0.70))
                .frame(width: 40, height: 68)
                .background {
                    let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
                    ZStack {
                        shape.fill(.ultraThinMaterial)
                        shape.fill(paperColor.opacity(isEmphasized ? 0.35 : 0.18))
                    }
                }
                .overlay(
                    FoliaGlassSpecularBorder(
                        cornerRadius: 12,
                        isDark: isPaperDark,
                        isActive: false,
                        accentColor: appState.theme.accentColor,
                        lineWidth: 0.9
                    )
                )
                .shadow(color: .black.opacity(isPaperDark ? 0.30 : 0.10), radius: 8, y: 3)
                .contentShape(Rectangle())
        }
        .buttonStyle(FoliaTactileButtonStyle(pressedScale: 0.92))
        .disabled(disabled)
        .opacity(disabled ? 0 : (isEmphasized ? 0.98 : (isVisible ? 0.36 : 0.0)))
        .animation(.easeOut(duration: 0.16), value: isVisible)
        .animation(.easeOut(duration: 0.14), value: isEmphasized)
    }

    @ViewBuilder
    private func readerFooterBar(package pkg: EPUBPackage, chapterIndex safeIdx: Int) -> some View {
        let totalChapters = max(pkg.chapters.count, 1)
        let chapterFraction = Double(max(0, currentPageInChapter - 1)) / Double(max(totalPagesInChapter, 1))
        let overallProgress: Double = (layoutMode == .scroll)
            ? min(max(scrollProgressRatio, 0), 1)
            : min(1.0, (Double(safeIdx) + chapterFraction) / Double(totalChapters))
        let percent = Int((overallProgress * 100).rounded())

        VStack(spacing: 0) {
            Divider().opacity(0.35)
            HStack(spacing: 12) {
                if layoutMode == .paginated {
                    Button {
                        triggerPageTurn(.previous)
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 12, weight: .medium))
                    }
                    .buttonStyle(FoliaHoverIconButtonStyle(accentColor: appState.theme.accentColor, size: 24))
                    .disabled(safeIdx == 0 && currentPageInChapter <= 1)
                }

                // Continuous scrubbing bar (Paginated jumps chapter; Scroll smoothly scrubs whole book like PDF)
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(Color.primary.opacity(isPaperDark ? 0.16 : 0.10))
                            .frame(height: 3.5)
                        Capsule()
                            .fill(appState.theme.accentColor.opacity(0.82))
                            .frame(width: max(8, geo.size.width * overallProgress), height: 3.5)
                    }
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .onTapGesture { location in
                        let ratio = min(max(location.x / max(geo.size.width, 1), 0), 0.999)
                        if layoutMode == .scroll {
                            scrollProgressRatio = ratio
                            pageCommand = EPUBPageCommand(action: .scrollToRatio(ratio))
                        } else {
                            let targetChapter = min(pkg.chapters.count - 1, Int(ratio * Double(pkg.chapters.count)))
                            startChapterAtEnd = false
                            currentChapterIndex = targetChapter
                        }
                    }
                }
                .frame(height: 18)

                if layoutMode == .paginated {
                    Text(appState.tr(
                        "本章 \(currentPageInChapter)/\(totalPagesInChapter) 页 · 第 \(safeIdx + 1)/\(pkg.chapters.count) 章 · \(percent)%",
                        "p.\(currentPageInChapter)/\(totalPagesInChapter) · Ch.\(safeIdx + 1)/\(pkg.chapters.count) · \(percent)%"
                    ))
                    .font(.system(size: 11.5).monospacedDigit())
                    .foregroundStyle(.secondary)

                    Button {
                        triggerPageTurn(.next)
                    } label: {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 12, weight: .medium))
                    }
                    .buttonStyle(FoliaHoverIconButtonStyle(accentColor: appState.theme.accentColor, size: 24))
                    .disabled(safeIdx >= pkg.chapters.count - 1 && currentPageInChapter >= totalPagesInChapter)
                } else {
                    // Scroll Mode: purely continuous progress display (NO click-to-turn-chapter buttons!)
                    Text(appState.tr(
                        "第 \(safeIdx + 1)/\(pkg.chapters.count) 章 · \(percent)%",
                        "Ch.\(safeIdx + 1)/\(pkg.chapters.count) · \(percent)%"
                    ))
                    .font(.system(size: 11.5).monospacedDigit())
                    .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 7)
            .background(paperColor)
        }
    }

    private func triggerPageTurn(_ action: EPUBPageCommand.Action) {
        pageCommand = EPUBPageCommand(action: action)
    }

    private func goToNextChapter() {
        guard let pkg = package, currentChapterIndex + 1 < pkg.chapters.count else { return }
        startChapterAtEnd = false
        currentChapterIndex += 1
    }

    private func goToPreviousChapter(landAtEnd: Bool) {
        guard currentChapterIndex > 0 else { return }
        startChapterAtEnd = landAtEnd
        currentChapterIndex -= 1
    }

    private func prepareEbook() async {
        guard let manager = appState.libraryManager else { return }
        let paths = manager.paths
        let url = paths.resolveRelativePath(document.fileRelPath)
        let format = document.fileFormat
        let sha = document.sha256

        do {
            let book = try await Task.detached(priority: .userInitiated) {
                if format.requiresTranscoding {
                    return try MobiTranscoder.transcode(mobiURL: url, sha256: sha, cacheRoot: paths.mobiCacheURL)
                }
                return try EPUBEngine.prepareBook(epubURL: url, sha256: sha, cacheRoot: paths.epubCacheURL)
            }.value
            guard !Task.isCancelled else { return }
            if let jump = appState.pendingJumpTarget, jump.documentID == document.id,
               let chapter = jump.pageIndex, book.chapters.indices.contains(chapter) {
                currentChapterIndex = chapter
            } else if let saved = appState.latestProgress(for: document)?.chapterIndex,
                      book.chapters.indices.contains(saved) {
                currentChapterIndex = saved
            }
            package = book
        } catch {
            guard !Task.isCancelled else { return }
            loadError = error.localizedDescription
        }
    }
}

// MARK: - Native Trackpad Two-Finger Interactive Page-Curl WKWebView

private final class FoliaBookWebView: WKWebView {
    var isPaginatedMode: Bool = true
    var onWillStartCurl: ((Int) -> Void)?

    private var isTrackingCurl = false
    private var gestureAutoCommitted = false
    private var curlDir: Int = 0
    private var accumulatedDX: CGFloat = 0
    private var accumulatedDY: CGFloat = 0
    private var lastVelocityX: CGFloat = 0
    private var currentProgress: CGFloat = 0
    private var lastMouseWheelTurnAt: CFAbsoluteTime = 0

    override func scrollWheel(with event: NSEvent) {
        // In Continuous Scroll Mode, preserve 100% native macOS rubber-band vertical scrolling like PDF!
        guard isPaginatedMode else {
            super.scrollWheel(with: event)
            return
        }

        // Ignore post-lift inertial momentum ticks so one gesture never double-turns
        if !event.momentumPhase.isEmpty {
            return
        }

        // Traditional stepped mouse wheel (no trackpad phases)
        if event.phase.isEmpty {
            let now = CFAbsoluteTimeGetCurrent()
            guard now - lastMouseWheelTurnAt > 0.40 else { return }
            let primary = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY)
                ? -event.scrollingDeltaX
                : -event.scrollingDeltaY
            if primary > 4 {
                lastMouseWheelTurnAt = now
                onWillStartCurl?(1)
                evaluateJavaScript("window.__foliaBook && window.__foliaBook.animateTurn(1);", completionHandler: nil)
            } else if primary < -4 {
                lastMouseWheelTurnAt = now
                onWillStartCurl?(-1)
                evaluateJavaScript("window.__foliaBook && window.__foliaBook.animateTurn(-1);", completionHandler: nil)
            }
            return
        }

        if event.phase == .began {
            isTrackingCurl = false
            gestureAutoCommitted = false
            curlDir = 0
            accumulatedDX = 0
            accumulatedDY = 0
            lastVelocityX = 0
            currentProgress = 0
            return
        }

        if event.phase == .changed {
            // Once a held swipe crosses the auto-flip threshold, ignore remaining ticks until fingers lift
            guard !gestureAutoCommitted else { return }

            let dx = event.scrollingDeltaX
            let dy = event.scrollingDeltaY
            accumulatedDX += dx
            accumulatedDY += dy
            lastVelocityX = dx

            if !isTrackingCurl {
                // Begin interactive page-corner curl as soon as horizontal finger drag is detected
                if abs(accumulatedDX) > 2.5 && abs(accumulatedDX) >= abs(accumulatedDY) * 0.55 {
                    isTrackingCurl = true
                    // Natural scrolling: swipe fingers LEFT (dx < 0) peels bottom-right corner forward (+1)
                    curlDir = (accumulatedDX < 0) ? 1 : -1
                    onWillStartCurl?(curlDir)
                } else {
                    return
                }
            }

            let dragSpan = max(bounds.width * 0.46, 230)
            let signedDrag: CGFloat = (curlDir == 1) ? -accumulatedDX : accumulatedDX
            let rawProgress = max(signedDrag / dragSpan, 0.0)
            let liftRatio = min(max(0.14 - (accumulatedDY / max(bounds.height * 0.72, 260)), 0.03), 0.42)

            // Auto-commit cleanly BEFORE the fold bottom edge reaches the center book spine (x = 0.50 * W):
            // At p = 0.32, fold midpoint sits safely around 0.67 * W (never crossing the 0.50 * W spine crease!).
            if rawProgress >= 0.32 {
                gestureAutoCommitted = true
                isTrackingCurl = false
                currentProgress = 0.32
                evaluateJavaScript(
                    "window.__foliaBook && window.__foliaBook.updateCurl(\(curlDir), 0.32, \(liftRatio)); window.__foliaBook && window.__foliaBook.finishCurl(true);",
                    completionHandler: nil
                )
                return
            }

            currentProgress = rawProgress
            evaluateJavaScript(
                "window.__foliaBook && window.__foliaBook.updateCurl(\(curlDir), \(rawProgress), \(liftRatio));",
                completionHandler: nil
            )
            return
        }

        if event.phase == .ended || event.phase == .cancelled {
            if isTrackingCurl && !gestureAutoCommitted {
                // Apple Design §6 momentum projection: flick velocity projects forward to decide commit vs spring-back
                let directionalV = (curlDir == 1) ? -lastVelocityX : lastVelocityX
                let projectedP = currentProgress + max(0, directionalV) * 0.012
                let shouldCommit = (event.phase != .cancelled) && (projectedP >= 0.18 || (directionalV > 8 && currentProgress >= 0.04))
                evaluateJavaScript(
                    "window.__foliaBook && window.__foliaBook.finishCurl(\(shouldCommit ? "true" : "false"));",
                    completionHandler: nil
                )
            }
            isTrackingCurl = false
            gestureAutoCommitted = false
            curlDir = 0
            accumulatedDX = 0
            accumulatedDY = 0
            currentProgress = 0
        }
    }
}

// MARK: - Apple Books-Style 3-Slot Always-Warm Physical Page-Curl & Continuous Scroll Deck

private final class EPUBBookDeckView: NSView {
    override var isFlipped: Bool { true }
    weak var activeWebView: NSView?

    override func hitTest(_ point: NSPoint) -> NSView? {
        let localPoint = convert(point, from: superview)
        guard bounds.contains(localPoint), let activeWebView else { return nil }
        return activeWebView.hitTest(localPoint)
    }
}

/// Breaks the strong retain cycle between WKUserContentController and Coordinator
/// so closing an EPUB tab releases all 3 pre-warmed WKWebViews immediately.
private final class WeakScriptMessageHandler: NSObject, WKScriptMessageHandler {
    weak var delegate: WKScriptMessageHandler?
    init(delegate: WKScriptMessageHandler) {
        self.delegate = delegate
    }
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        delegate?.userContentController(userContentController, didReceive: message)
    }
}

private func nsColorFromHex(_ hex: String) -> NSColor {
    let cleaned = hex.trimmingCharacters(in: CharacterSet(charactersIn: "# "))
    guard cleaned.count == 6, let value = UInt64(cleaned, radix: 16) else {
        return .windowBackgroundColor
    }
    let r = CGFloat((value >> 16) & 0xFF) / 255.0
    let g = CGFloat((value >> 8) & 0xFF) / 255.0
    let b = CGFloat(value & 0xFF) / 255.0
    return NSColor(srgbRed: r, green: g, blue: b, alpha: 1.0)
}

private struct EPUBWebView: NSViewRepresentable {
    let contentURL: URL
    let prevChapterURL: URL?
    let nextChapterURL: URL?
    let rootAccessURL: URL
    let css: String
    let paperBgHex: String
    let isPaperDark: Bool
    let paginated: Bool
    let allowTwoPageSpread: Bool
    let hasPrevChapter: Bool
    let hasNextChapter: Bool
    let startAtEnd: Bool
    let initialChapterForScroll: Int
    let initialScrollOffset: Double
    let pageCommand: EPUBPageCommand?
    let onPageMetricsChanged: (Int, Int, Bool) -> Void
    let onContinuousScrollUpdated: (Int, Double) -> Void
    let onRequestNextChapter: () -> Void
    let onRequestPrevChapter: () -> Void
    let onPaginatedProgressChanged: (Double) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeNSView(context: Context) -> EPUBBookDeckView {
        let deck = EPUBBookDeckView(frame: .zero)
        context.coordinator.setupDeck(deck)
        context.coordinator.syncFromParent(self, initial: true)
        return deck
    }

    func updateNSView(_ deck: EPUBBookDeckView, context: Context) {
        context.coordinator.syncFromParent(self, initial: false)
    }

    @MainActor
    final class BookSlot {
        let webView: FoliaBookWebView
        var url: URL?
        var startAtEnd: Bool = false
        var initialRatio: Double = 0
        var isReady: Bool = false
        var loadGeneration: Int = 0
        var lastPage: Int = 1
        var lastTotal: Int = 1
        var lastTwoUp: Bool = false
        var lastCSS: String?
        var lastPaperHex: String = "#FFFFFF"

        init(webView: FoliaBookWebView) {
            self.webView = webView
        }
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        var parent: EPUBWebView
        weak var deckView: EPUBBookDeckView?

        // 3-slot always-warm Apple Books deck (4-layer Z-stack, NEVER uses isHidden = true on WKWebView!):
        //   Layer 0: offscreenSlot   (pre-warmed & GPU-rasterized in background)
        //   Layer 1: paperShieldView (opaque theme paper mask blocking offscreenSlot)
        //   Layer 2: underlaySlot    (live pre-warmed next/prev chapter revealed by corner peel)
        //   Layer 3: activeSlot      (frontmost interactive chapter)
        private var activeSlot: BookSlot!
        private var nextSlot: BookSlot!
        private var prevSlot: BookSlot!
        private var paperShieldView: NSView!

        private var lastAllowTwoUp: Bool = true
        private var lastCommandID: UUID?
        private var activeBoundaryDir: Int = 1

        init(parent: EPUBWebView) {
            self.parent = parent
        }

        private var allSlots: [BookSlot] {
            [activeSlot, nextSlot, prevSlot].compactMap { $0 }
        }

        private func makeWebView() -> FoliaBookWebView {
            let config = WKWebViewConfiguration()
            config.userContentController.add(WeakScriptMessageHandler(delegate: self), name: "foliaBook")
            let wv = FoliaBookWebView(frame: .zero, configuration: config)
            wv.navigationDelegate = self
            wv.isPaginatedMode = parent.paginated
            wv.setValue(false, forKey: "drawsBackground")
            wv.autoresizingMask = [.width, .height]
            wv.onWillStartCurl = { [weak self] dir in
                self?.prepareUnderlayForDirection(dir)
            }
            return wv
        }

        func setupDeck(_ deck: EPUBBookDeckView) {
            self.deckView = deck
            activeSlot = BookSlot(webView: makeWebView())
            activeSlot.webView.frame = deck.bounds
            deck.addSubview(activeSlot.webView)
            deck.activeWebView = activeSlot.webView

            guard parent.paginated else { return }
            paperShieldView = NSView(frame: deck.bounds)
            paperShieldView.wantsLayer = true
            paperShieldView.layer?.backgroundColor = nsColorFromHex(parent.paperBgHex).cgColor
            paperShieldView.autoresizingMask = [.width, .height]

            nextSlot = BookSlot(webView: makeWebView())
            prevSlot = BookSlot(webView: makeWebView())
            for view in [prevSlot.webView, paperShieldView!, nextSlot.webView] {
                view.frame = deck.bounds
                deck.addSubview(view, positioned: .below, relativeTo: activeSlot.webView)
            }
            // Keep all WKWebViews isHidden = false so WebKit NEVER throttles rAF or defers GPU tile rasterization!
            nextSlot.webView.alphaValue = 0
            prevSlot.webView.alphaValue = 0
        }

        private func prepareUnderlayForDirection(_ dir: Int) {
            guard parent.paginated else { return }
            let targetDir = dir < 0 ? -1 : 1
            if activeBoundaryDir != targetDir {
                activeBoundaryDir = targetDir
                updateDeckZOrder()
            }
        }

        private func slot(for webView: WKWebView?) -> BookSlot? {
            guard let webView else { return nil }
            return allSlots.first { $0.webView === webView }
        }

        func syncFromParent(_ newParent: EPUBWebView, initial: Bool) {
            self.parent = newParent
            if initial || activeSlot.url != newParent.contentURL {
                if !initial && newParent.paginated {
                    if nextSlot.url == newParent.contentURL {
                        promoteNextSlot(newParent)
                        syncAdjacentPreloads()
                        return
                    }
                    if prevSlot.url == newParent.contentURL {
                        promotePrevSlot(newParent)
                        syncAdjacentPreloads()
                        return
                    }
                }

                // Cold jump (first open, TOC jump, or mode toggle): load into activeSlot with zero-flash preload
                load(
                    url: newParent.contentURL,
                    into: activeSlot,
                    startAtEnd: newParent.startAtEnd,
                    initialRatio: newParent.initialScrollOffset
                )
                lastAllowTwoUp = newParent.allowTwoPageSpread
                syncAdjacentPreloads()
                updateDeckZOrder()
                return
            }

            // Style / paper / two-up live updates propagate across ALL 3 slots so pre-warmed chapters stay in sync!
            let cssChanged = (activeSlot.lastCSS != newParent.css)
            let paperChanged = (activeSlot.lastPaperHex != newParent.paperBgHex)
            let twoUpChanged = (lastAllowTwoUp != newParent.allowTwoPageSpread)

            if cssChanged || paperChanged {
                paperShieldView?.layer?.backgroundColor = nsColorFromHex(newParent.paperBgHex).cgColor
                for slot in allSlots {
                    installPreloadScript(into: slot, css: newParent.css, paperBgHex: newParent.paperBgHex, paginated: newParent.paginated)
                    if slot.url != nil && slot.isReady {
                        if cssChanged {
                            injectCSS(into: slot, css: newParent.css)
                            if parent.paginated {
                                slot.webView.evaluateJavaScript(
                                    "window.__foliaBook && window.__foliaBook.updatePaper('\(newParent.paperBgHex)', \(newParent.isPaperDark ? "true" : "false")); window.__foliaBook && window.__foliaBook.relayout();",
                                    completionHandler: nil
                                )
                            }
                        } else if paperChanged && newParent.paginated {
                            slot.webView.evaluateJavaScript(
                                "window.__foliaBook && window.__foliaBook.updatePaper('\(newParent.paperBgHex)', \(newParent.isPaperDark ? "true" : "false"));",
                                completionHandler: nil
                            )
                        }
                    }
                }
            }

            if twoUpChanged && newParent.paginated {
                lastAllowTwoUp = newParent.allowTwoPageSpread
                for slot in allSlots where slot.url != nil && slot.isReady {
                    slot.webView.evaluateJavaScript(
                        "window.__foliaBook && window.__foliaBook.setAllowTwoUp(\(newParent.allowTwoPageSpread ? "true" : "false"));",
                        completionHandler: nil
                    )
                }
            }

            // Keep chapter boundary flags & adjacent preloads up to date
            if newParent.paginated && activeSlot.isReady {
                activeSlot.webView.evaluateJavaScript(
                    "window.__foliaBook && window.__foliaBook.setChapterBounds(\(newParent.hasPrevChapter ? "true" : "false"), \(newParent.hasNextChapter ? "true" : "false"));",
                    completionHandler: nil
                )
            }
            syncAdjacentPreloads()

            if let cmd = newParent.pageCommand, cmd.id != lastCommandID {
                lastCommandID = cmd.id
                switch cmd.action {
                case .next:
                    prepareUnderlayForDirection(1)
                    activeSlot.webView.evaluateJavaScript("window.__foliaBook && window.__foliaBook.animateTurn(1);", completionHandler: nil)
                case .previous:
                    prepareUnderlayForDirection(-1)
                    activeSlot.webView.evaluateJavaScript("window.__foliaBook && window.__foliaBook.animateTurn(-1);", completionHandler: nil)
                case let .scrollToChapter(chIdx):
                    activeSlot.webView.evaluateJavaScript(
                        "window.__foliaScrollBook && window.__foliaScrollBook.scrollToChapter(\(chIdx));",
                        completionHandler: nil
                    )
                case let .scrollToRatio(ratio):
                    activeSlot.webView.evaluateJavaScript(
                        "window.__foliaScrollBook && window.__foliaScrollBook.scrollToRatio(\(ratio));",
                        completionHandler: nil
                    )
                }
            }
        }

        private func promoteNextSlot(_ newParent: EPUBWebView) {
            let oldPrev = prevSlot!
            let oldActive = activeSlot!
            activeSlot = nextSlot!
            prevSlot = oldActive
            nextSlot = oldPrev
            deckView?.activeWebView = activeSlot.webView

            // New activeSlot is ALREADY rendered & GPU-rasterized at spread 0 — bring straight to front at alpha 1!
            if activeSlot.isReady {
                activeSlot.webView.alphaValue = 1.0
                activeSlot.webView.evaluateJavaScript(
                    "window.__foliaBook && window.__foliaBook.activate(false, \(newParent.hasPrevChapter ? "true" : "false"), \(newParent.hasNextChapter ? "true" : "false"));",
                    completionHandler: nil
                )
                newParent.onPageMetricsChanged(activeSlot.lastPage, activeSlot.lastTotal, activeSlot.lastTwoUp)
            } else {
                activeSlot.webView.alphaValue = 0
            }

            // Reset oldActive behind activeSlot to its last spread so turning backward is ALSO 0ms instant!
            prevSlot.startAtEnd = true
            prevSlot.lastPage = max(1, prevSlot.lastTotal)
            if prevSlot.isReady {
                prevSlot.webView.alphaValue = 1.0
                prevSlot.webView.evaluateJavaScript(
                    "window.__foliaBook && window.__foliaBook.parkAtEnd(true);",
                    completionHandler: nil
                )
            }

            // Keep nextSlot tucked behind paperShieldView while its next chapter loads
            nextSlot.url = nil
            nextSlot.isReady = false
            nextSlot.webView.alphaValue = 0
            activeBoundaryDir = (activeSlot.lastTotal > 1) ? -1 : 1
            updateDeckZOrder()
        }

        private func promotePrevSlot(_ newParent: EPUBWebView) {
            let oldNext = nextSlot!
            let oldActive = activeSlot!
            activeSlot = prevSlot!
            nextSlot = oldActive
            prevSlot = oldNext
            deckView?.activeWebView = activeSlot.webView

            // New activeSlot is ALREADY rendered & parked at its last spread — bring straight to front at alpha 1!
            if activeSlot.isReady {
                activeSlot.webView.alphaValue = 1.0
                activeSlot.webView.evaluateJavaScript(
                    "window.__foliaBook && window.__foliaBook.activate(true, \(newParent.hasPrevChapter ? "true" : "false"), \(newParent.hasNextChapter ? "true" : "false"));",
                    completionHandler: nil
                )
                newParent.onPageMetricsChanged(activeSlot.lastPage, activeSlot.lastTotal, activeSlot.lastTwoUp)
            } else {
                activeSlot.webView.alphaValue = 0
            }

            // Reset oldActive behind activeSlot to spread 0 so turning forward again is ALSO 0ms instant!
            nextSlot.startAtEnd = false
            nextSlot.lastPage = 1
            if nextSlot.isReady {
                nextSlot.webView.alphaValue = 1.0
                nextSlot.webView.evaluateJavaScript(
                    "window.__foliaBook && window.__foliaBook.parkAtEnd(false);",
                    completionHandler: nil
                )
            }

            // Keep prevSlot tucked behind paperShieldView while its previous chapter loads
            prevSlot.url = nil
            prevSlot.isReady = false
            prevSlot.webView.alphaValue = 0
            activeBoundaryDir = 1
            updateDeckZOrder()
        }

        private func syncAdjacentPreloads() {
            guard parent.paginated else { return }

            if let nextURL = parent.nextChapterURL {
                if nextSlot.url != nextURL {
                    load(url: nextURL, into: nextSlot, startAtEnd: false, initialRatio: 0)
                }
            } else {
                nextSlot.url = nil
                nextSlot.isReady = false
                nextSlot.webView.alphaValue = 0
            }

            if let prevURL = parent.prevChapterURL {
                if prevSlot.url != prevURL {
                    load(url: prevURL, into: prevSlot, startAtEnd: true, initialRatio: 0)
                }
            } else {
                prevSlot.url = nil
                prevSlot.isReady = false
                prevSlot.webView.alphaValue = 0
            }
            updateDeckZOrder()
        }

        private func updateDeckZOrder() {
            guard let deck = deckView, let shield = paperShieldView else { return }
            deck.activeWebView = activeSlot.webView

            // Choose which pre-warmed neighbor sits in Layer 2 (directly beneath activeSlot)
            let underlaySlot: BookSlot
            let offscreenSlot: BookSlot
            if activeBoundaryDir < 0 {
                underlaySlot = prevSlot
                offscreenSlot = nextSlot
            } else {
                underlaySlot = nextSlot
                offscreenSlot = prevSlot
            }

            let underlayValid: Bool = parent.paginated && underlaySlot.isReady && (
                (underlaySlot === nextSlot && underlaySlot.url == parent.nextChapterURL) ||
                (underlaySlot === prevSlot && underlaySlot.url == parent.prevChapterURL)
            )
            // Keep offscreenSlot alive at alpha 1 BEHIND opaque paperShieldView so WebKit pre-rasterizes GPU tiles!
            offscreenSlot.webView.alphaValue = (parent.paginated && offscreenSlot.isReady) ? 1.0 : 0.0
            underlaySlot.webView.alphaValue = underlayValid ? 1.0 : 0.0

            // Enforce exact 4-layer bottom-to-top Z-stack:
            //   Layer 0: offscreenSlot  (always-warm, masked by shield)
            //   Layer 1: paperShieldView (opaque theme paper)
            //   Layer 2: underlaySlot   (ready target chapter exposed during cross-chapter curl)
            //   Layer 3: activeSlot     (frontmost chapter)
            let ordered: [NSView] = [offscreenSlot.webView, shield, underlaySlot.webView, activeSlot.webView]
            if deck.subviews != ordered {
                deck.subviews = ordered
            }
        }

        /// Pre-injects the active reader stylesheet + paper-matched prehide shield at `.atDocumentStart`
        /// so WebKit NEVER paints raw white-background / black-text unstyled chapter XHTML before layout!
        func installPreloadScript(into slot: BookSlot, css: String, paperBgHex: String, paginated: Bool) {
            let escapedCSS = css
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "`", with: "\\`")
            let bgRule = paginated ? "transparent" : paperBgHex
            let preloadSource = """
            (function() {
                const target = document.head || document.documentElement;
                if (!target) return;
                const makeStyle = function(id, text) {
                    const s = document.createElementNS('http://www.w3.org/1999/xhtml', 'style');
                    s.id = id;
                    s.textContent = text;
                    target.appendChild(s);
                };
                makeStyle('folia-prehide', 'html, body { background-color: \(bgRule) !important; visibility: hidden !important; opacity: 0 !important; }');
                makeStyle('folia-reader-style', `\(escapedCSS)`);
            })();
            """
            let ucc = slot.webView.configuration.userContentController
            ucc.removeAllUserScripts()
            ucc.addUserScript(
                WKUserScript(
                    source: preloadSource,
                    injectionTime: .atDocumentStart,
                    forMainFrameOnly: true
                )
            )
            slot.lastCSS = css
            slot.lastPaperHex = paperBgHex
        }

        private func load(
            url: URL,
            into slot: BookSlot,
            startAtEnd: Bool,
            initialRatio: Double
        ) {
            slot.url = url
            slot.startAtEnd = startAtEnd
            slot.initialRatio = initialRatio
            slot.isReady = false
            slot.loadGeneration &+= 1
            let token = slot.loadGeneration

            installPreloadScript(into: slot, css: parent.css, paperBgHex: parent.paperBgHex, paginated: parent.paginated)
            slot.webView.alphaValue = 0
            slot.webView.loadFileURL(url, allowingReadAccessTo: parent.rootAccessURL)

            // Safety reveal guard for active slot
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self, weak slot] in
                guard let self, let slot, slot.loadGeneration == token, !slot.isReady else { return }
                slot.webView.evaluateJavaScript("var p=document.getElementById('folia-prehide'); if(p) p.remove();", completionHandler: nil)
                self.markSlotReady(slot)
            }
        }

        private func markSlotReady(_ slot: BookSlot) {
            guard !slot.isReady else { return }
            slot.isReady = true
            if slot === activeSlot {
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.06
                    ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                    slot.webView.animator().alphaValue = 1.0
                }
            } else {
                slot.webView.alphaValue = 1.0
                updateDeckZOrder()
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            guard let slot = slot(for: webView) else { return }
            injectCSS(into: slot, css: parent.css)
            if parent.paginated {
                installPhysicalPageCurlController(into: slot)
            } else {
                installContinuousScrollController(into: slot)
            }
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            if let slot = slot(for: webView) { markSlotReady(slot) }
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            if let slot = slot(for: webView) { markSlotReady(slot) }
        }

        func injectCSS(into slot: BookSlot, css: String) {
            slot.lastCSS = css
            let escaped = css
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "`", with: "\\`")
            let js = """
            (function() {
                let el = document.getElementById('folia-reader-style');
                if (!el) {
                    el = document.createElementNS('http://www.w3.org/1999/xhtml', 'style');
                    el.id = 'folia-reader-style';
                    (document.head || document.documentElement).appendChild(el);
                }
                el.textContent = `\(escaped)`;
            })();
            """
            slot.webView.evaluateJavaScript(js, completionHandler: nil)
        }

        // MARK: Continuous Full-Book Vertical Scroll (PDF-like)

        private func installContinuousScrollController(into slot: BookSlot) {
            let webView = slot.webView
            let initialChapter = parent.initialChapterForScroll
            let initialRatio = slot.initialRatio
            let js = """
            (function() {
                const sections = Array.from(document.querySelectorAll('section.folia-chapter-section'));
                let rafPending = false;
                let reportTimer = null;

                function computeActiveChapter() {
                    if (!sections.length) return 0;
                    const probeY = window.scrollY + Math.min(window.innerHeight * 0.25, 160);
                    let activeIdx = 0;
                    for (let i = 0; i < sections.length; i++) {
                        if (sections[i].offsetTop <= probeY) {
                            activeIdx = parseInt(sections[i].dataset.chapterIndex || String(i), 10);
                        } else {
                            break;
                        }
                    }
                    return activeIdx;
                }

                function reportProgress() {
                    const maxScroll = Math.max(document.documentElement.scrollHeight - window.innerHeight, 1);
                    const ratio = Math.min(Math.max(window.scrollY / maxScroll, 0), 1);
                    const ch = computeActiveChapter();
                    window.webkit.messageHandlers.foliaBook.postMessage({
                        type: 'continuousScroll',
                        chapter: ch,
                        ratio: ratio
                    });
                }

                window.__foliaScrollBook = {
                    scrollToChapter: function(idx) {
                        const target = document.getElementById('folia-chapter-' + idx);
                        if (target) {
                            target.scrollIntoView({ behavior: 'smooth', block: 'start' });
                        }
                    },
                    scrollToRatio: function(r) {
                        const maxScroll = Math.max(document.documentElement.scrollHeight - window.innerHeight, 0);
                        window.scrollTo({ top: r * maxScroll, behavior: 'smooth' });
                    }
                };

                window.addEventListener('scroll', function() {
                    if (!rafPending) {
                        rafPending = true;
                        requestAnimationFrame(function() {
                            rafPending = false;
                            clearTimeout(reportTimer);
                            reportTimer = setTimeout(reportProgress, 90);
                        });
                    }
                }, { passive: true });

                // Restore previous position cleanly, then lift prehide shield & signal Swift to reveal
                if (\(initialRatio) > 0 && \(initialRatio) <= 1.0) {
                    const maxScroll = Math.max(document.documentElement.scrollHeight - window.innerHeight, 0);
                    window.scrollTo(0, \(initialRatio) * maxScroll);
                } else if (\(initialChapter) > 0) {
                    const target = document.getElementById('folia-chapter-\(initialChapter)');
                    if (target) target.scrollIntoView({ behavior: 'auto', block: 'start' });
                }
                requestAnimationFrame(function() {
                    const pre = document.getElementById('folia-prehide');
                    if (pre) pre.remove();
                    window.webkit.messageHandlers.foliaBook.postMessage({ type: 'ready' });
                });
                setTimeout(reportProgress, 120);
            })();
            """
            webView.evaluateJavaScript(js, completionHandler: nil)
        }

        // MARK: Interactive Physical Page-Corner Curl Engine (Dual-Layer + Perpendicular-Bisector Canvas)

        private func installPhysicalPageCurlController(into slot: BookSlot) {
            let webView = slot.webView
            let allowTwo = parent.allowTwoPageSpread ? "true" : "false"
            let startEnd = slot.startAtEnd ? "true" : "false"
            let hasPrev = (slot === activeSlot ? parent.hasPrevChapter : true) ? "true" : "false"
            let hasNext = (slot === activeSlot ? parent.hasNextChapter : true) ? "true" : "false"
            let savedRatio = slot.initialRatio
            let paperHex = parent.paperBgHex
            let paperDark = parent.isPaperDark ? "true" : "false"

            let js = """
            (function() {
                if (window.__foliaBookInstalled) return;
                window.__foliaBookInstalled = true;

                // Snapshot original chapter DOM cleanly before building dual curl layers
                const origNodes = document.createDocumentFragment();
                while (document.body.firstChild) {
                    origNodes.appendChild(document.body.firstChild);
                }

                let paperHex = '\(paperHex)';
                let isPaperDark = \(paperDark);
                let hasPrevChapter = \(hasPrev);
                let hasNextChapter = \(hasNext);

                function parseHexRGB(hex) {
                    const h = (hex || '#FFFFFF').replace('#', '');
                    if (h.length !== 6) return [245, 242, 235];
                    return [parseInt(h.slice(0,2), 16), parseInt(h.slice(2,4), 16), parseInt(h.slice(4,6), 16)];
                }

                function shadeRGB(rgb, delta) {
                    return 'rgb(' +
                        Math.min(255, Math.max(0, Math.round(rgb[0] + delta))) + ',' +
                        Math.min(255, Math.max(0, Math.round(rgb[1] + delta))) + ',' +
                        Math.min(255, Math.max(0, Math.round(rgb[2] + delta))) + ')';
                }

                // Build Stage -> Under Layer (revealed destination page) + Top Layer (curling physical sheet) + Curl Canvas
                const stage = document.createElement('div');
                stage.id = 'folia-book-stage';
                stage.style.cssText = 'position:fixed;inset:0;overflow:hidden;box-sizing:border-box;user-select:text;';

                function spineGradientCSS() {
                    return isPaperDark
                        ? 'linear-gradient(to right, rgba(0,0,0,0), rgba(0,0,0,0.30) 32%, rgba(0,0,0,0.44) 50%, rgba(0,0,0,0.22) 68%, rgba(0,0,0,0))'
                        : 'linear-gradient(to right, rgba(0,0,0,0), rgba(0,0,0,0.06) 32%, rgba(0,0,0,0.115) 50%, rgba(0,0,0,0.045) 68%, rgba(0,0,0,0))';
                }

                function buildLayer(id, zIdx, nodesFragment) {
                    const layer = document.createElement('div');
                    layer.id = id;
                    layer.style.cssText = 'position:absolute;inset:0;overflow:hidden;box-sizing:border-box;z-index:' + zIdx + ';';
                    layer.style.setProperty('background-color', paperHex, 'important');

                    const clip = document.createElement('div');
                    clip.style.cssText = 'width:100%;height:100%;overflow:hidden;position:relative;';

                    const cols = document.createElement('div');
                    cols.style.cssText = 'position:relative;box-sizing:border-box;will-change:transform;';
                    cols.appendChild(nodesFragment);

                    // Book center spine crease lives INSIDE each page layer (below #folia-curl-canvas z-index:10)
                    // so the lifted curling paper sheet physically covers and occludes the spine indentation!
                    const spine = document.createElement('div');
                    spine.className = 'folia-book-spine';
                    spine.style.cssText = 'position:absolute;top:0;bottom:0;left:50%;width:28px;transform:translateX(-50%);pointer-events:none;z-index:4;display:none;';
                    spine.style.background = spineGradientCSS();

                    clip.appendChild(cols);
                    layer.appendChild(clip);
                    layer.appendChild(spine);
                    return { layer, clip, cols, spine };
                }

                const under = buildLayer('folia-under-layer', 1, origNodes.cloneNode(true));
                const top = buildLayer('folia-top-layer', 2, origNodes);
                under.layer.style.display = 'none';

                const canvas = document.createElement('canvas');
                canvas.id = 'folia-curl-canvas';
                canvas.style.cssText = 'position:fixed;inset:0;width:100vw;height:100vh;max-width:none;max-height:none;pointer-events:none;z-index:10;';
                const ctx = canvas.getContext('2d');

                stage.appendChild(under.layer);
                stage.appendChild(top.layer);
                stage.appendChild(canvas);
                document.body.appendChild(stage);

                // Prevent distracting default WebKit "Reload" context menu when interacting near book corners
                stage.addEventListener('contextmenu', function(e) {
                    const sel = window.getSelection();
                    if (!sel || sel.toString().trim().length === 0) {
                        e.preventDefault();
                    }
                });

                let allowTwoUp = \(allowTwo);
                let currentSpread = 0;
                let totalSpreads = 1;
                let spreadWidth = 1;
                let isTwoUp = false;
                let lastLayoutW = 0;
                let lastLayoutH = 0;

                // Interactive Curl State
                let curlActive = false;
                let curlDir = 1;      // +1 forward (bottom-right peel), -1 backward (bottom-left peel)
                let curlP = 0;        // 0..1
                let curlLift = 0.14;  // 0.03..0.48
                let animRAF = null;

                function reportMetrics() {
                    window.webkit.messageHandlers.foliaBook.postMessage({
                        type: 'metrics',
                        page: currentSpread + 1,
                        total: totalSpreads,
                        twoUp: isTwoUp,
                        ratio: totalSpreads > 1 ? (currentSpread / (totalSpreads - 1)) : 0
                    });
                }

                function positionCols(colsEl, spreadIdx) {
                    colsEl.style.transition = 'none';
                    colsEl.style.transform = 'translate3d(' + (-spreadIdx * spreadWidth) + 'px, 0, 0)';
                }

                function clearCurlVisuals() {
                    curlActive = false;
                    curlP = 0;
                    top.layer.style.clipPath = '';
                    top.layer.style.webkitClipPath = '';
                    // Use display:none (never visibility:hidden with visible children!) so under layer can never bleed through
                    under.layer.style.display = 'none';
                    top.cols.style.display = 'block';
                    under.cols.style.display = 'block';
                    positionCols(top.cols, currentSpread);
                    if (ctx) {
                        ctx.clearRect(0, 0, canvas.width, canvas.height);
                    }
                }

                function stageBounds() {
                    const r = stage.getBoundingClientRect();
                    return {
                        w: Math.max(Math.round(r.width || window.innerWidth), 1),
                        h: Math.max(Math.round(r.height || window.innerHeight), 1)
                    };
                }

                function resizeCanvas() {
                    const dpr = window.devicePixelRatio || 1;
                    const b = stageBounds();
                    const targetW = Math.round(b.w * dpr);
                    const targetH = Math.round(b.h * dpr);
                    if (canvas.width !== targetW || canvas.height !== targetH) {
                        canvas.width = targetW;
                        canvas.height = targetH;
                    }
                    if (ctx) ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
                }

                function configureLayerLayout(target, padTop, sideInset, padBottom, innerH, colWidth, gap, effectiveGap) {
                    target.layer.style.padding = padTop + 'px ' + sideInset + 'px ' + padBottom + 'px ' + sideInset + 'px';
                    target.layer.style.setProperty('background-color', paperHex, 'important');
                    target.cols.style.height = innerH + 'px';
                    target.cols.style.width = (isTwoUp ? (colWidth * 2 + gap) : colWidth) + 'px';
                    target.cols.style.columnWidth = colWidth + 'px';
                    target.cols.style.columnGap = effectiveGap + 'px';
                    target.cols.style.columnFill = 'auto';
                    if (target.spine) {
                        target.spine.style.display = isTwoUp ? 'block' : 'none';
                        target.spine.style.background = spineGradientCSS();
                    }
                }

                function relayout(preserveRatio, forceEnd) {
                    if (animRAF) { cancelAnimationFrame(animRAF); animRAF = null; }
                    const b = stageBounds();
                    if (b.w < 40 || b.h < 40) return false;
                    lastLayoutW = b.w;
                    lastLayoutH = b.h;
                    resizeCanvas();
                    const prevRatio = (preserveRatio && totalSpreads > 1) ? (currentSpread / (totalSpreads - 1)) : null;
                    const vw = Math.max(b.w, 320);
                    const vh = Math.max(b.h, 260);
                    const padTop = 34;
                    const padBottom = 34;
                    const padX = vw >= 900 ? 64 : 46;
                    const gap = vw >= 900 ? 76 : 56;
                    isTwoUp = allowTwoUp && vw >= 900;

                    const innerW = Math.max(vw - padX * 2, 220);
                    const innerH = Math.max(vh - padTop - padBottom, 200);
                    const colWidth = isTwoUp ? Math.floor((innerW - gap) / 2) : Math.min(innerW, 700);
                    const sideInset = isTwoUp ? padX : Math.max(padX, Math.floor((vw - colWidth) / 2));
                    const effectiveGap = isTwoUp ? gap : (sideInset * 2);

                    configureLayerLayout(under, padTop, sideInset, padBottom, innerH, colWidth, gap, effectiveGap);
                    configureLayerLayout(top, padTop, sideInset, padBottom, innerH, colWidth, gap, effectiveGap);

                    spreadWidth = isTwoUp ? (colWidth * 2 + gap + effectiveGap) : (colWidth + effectiveGap);

                    const rawScrollW = Math.max(top.cols.scrollWidth, colWidth);
                    const singlePageStep = colWidth + effectiveGap;
                    // Subtract 12px tolerance so stray trailing CSS margins never fabricate a ghost blank final page!
                    const totalColumns = Math.max(1, Math.ceil((rawScrollW - 12) / singlePageStep));
                    totalSpreads = isTwoUp ? Math.max(1, Math.ceil(totalColumns / 2)) : totalColumns;

                    if (forceEnd) {
                        currentSpread = totalSpreads - 1;
                    } else if (prevRatio !== null) {
                        currentSpread = Math.min(totalSpreads - 1, Math.max(0, Math.round(prevRatio * (totalSpreads - 1))));
                    } else {
                        currentSpread = Math.min(totalSpreads - 1, Math.max(0, currentSpread));
                    }
                    clearCurlVisuals();
                    reportMetrics();
                    return true;
                }

                // Sutherland-Hodgman half-plane clip: keep points where sign * ((Q - M) · n) <= 0
                function clipPoly(poly, mx, my, nx, ny, keepSide) {
                    const out = [];
                    const n = poly.length;
                    if (n === 0) return out;
                    for (let i = 0; i < n; i++) {
                        const a = poly[i];
                        const b = poly[(i + 1) % n];
                        const da = ((a[0] - mx) * nx + (a[1] - my) * ny) * keepSide;
                        const db = ((b[0] - mx) * nx + (b[1] - my) * ny) * keepSide;
                        const insideA = da <= 0;
                        const insideB = db <= 0;
                        if (insideA && insideB) {
                            out.push(b);
                        } else if (insideA && !insideB) {
                            const t = da / (da - db);
                            out.push([a[0] + t * (b[0] - a[0]), a[1] + t * (b[1] - a[1])]);
                        } else if (!insideA && insideB) {
                            const t = da / (da - db);
                            out.push([a[0] + t * (b[0] - a[0]), a[1] + t * (b[1] - a[1])]);
                            out.push(b);
                        }
                    }
                    return out;
                }

                function reflectPoint(pt, mx, my, ux, uy) {
                    const d = (pt[0] - mx) * ux + (pt[1] - my) * uy;
                    return [pt[0] - 2 * d * ux, pt[1] - 2 * d * uy];
                }

                function polyToCSSClip(poly) {
                    if (!poly || poly.length < 3) return 'polygon(0px 0px, 0px 0px, 0px 0px)';
                    return 'polygon(' + poly.map(p => p[0].toFixed(1) + 'px ' + p[1].toFixed(1) + 'px').join(', ') + ')';
                }

                function canTurn(dir) {
                    if (dir > 0) return (currentSpread + 1 < totalSpreads) || hasNextChapter;
                    return (currentSpread > 0) || hasPrevChapter;
                }

                let crossChapterCurl = false;

                function prepareLayersForCurl(dir) {
                    if (dir > 0) {
                        top.cols.style.display = 'block';
                        positionCols(top.cols, currentSpread);
                        if (currentSpread + 1 < totalSpreads) {
                            crossChapterCurl = false;
                            under.layer.style.display = 'block';
                            under.cols.style.display = 'block';
                            positionCols(under.cols, currentSpread + 1);
                        } else {
                            // Cross-chapter forward curl: hide under.layer so peeling top.layer transparently
                            // reveals the LIVE pre-warmed next chapter WKWebView sitting directly underneath!
                            crossChapterCurl = true;
                            under.layer.style.display = 'none';
                            window.webkit.messageHandlers.foliaBook.postMessage({ type: 'curlBoundary', dir: 1 });
                        }
                    } else {
                        if (currentSpread > 0) {
                            crossChapterCurl = false;
                            under.layer.style.display = 'block';
                            under.cols.style.display = 'block';
                            positionCols(under.cols, currentSpread);
                            top.cols.style.display = 'block';
                            positionCols(top.cols, currentSpread - 1);
                        } else {
                            // Cross-chapter backward curl: hide under.layer and clip top.layer (current chapter)
                            // to the right side so peeling reveals the LIVE pre-warmed previous chapter beneath!
                            crossChapterCurl = true;
                            under.layer.style.display = 'none';
                            top.cols.style.display = 'block';
                            positionCols(top.cols, currentSpread);
                            window.webkit.messageHandlers.foliaBook.postMessage({ type: 'curlBoundary', dir: -1 });
                        }
                    }
                }

                function renderCurl(dir, rawP, liftRatio) {
                    resizeCanvas();
                    const b = stageBounds();
                    const W = b.w;
                    const H = b.h;
                    const allowed = canTurn(dir);
                    // Subtle elastic rubber-band resistance at the very first/last page of the book
                    const p = allowed ? Math.min(Math.max(rawP, 0), 1) : Math.min(Math.max(rawP, 0) * 0.28, 0.14);
                    const lift = Math.min(Math.max(liftRatio || 0.14, 0.03), 0.48);

                    if (p <= 0.002) {
                        clearCurlVisuals();
                        return;
                    }

                    if (!curlActive || curlDir !== dir) {
                        curlActive = true;
                        curlDir = dir;
                        prepareLayersForCurl(dir);
                    }
                    curlP = p;
                    curlLift = lift;

                    const viewportPoly = [[0, 0], [W, 0], [W, H], [0, H]];
                    let flatPoly, shadowSidePoly, flapSourcePoly, flapClipPoly, mx, my, ux, uy, flapDirSign;
                    const edgeFade = Math.sin(Math.min(p, 1) * Math.PI);
                    const liftCurve = Math.sin(Math.min(p * 1.15, 1) * Math.PI);

                    if (dir > 0) {
                        // Forward peel: grab bottom-right corner C=(W,H) and drag left-up toward F
                        const cx = W, cy = H;
                        const fx = W - p * W * 2.06;
                        const fy = H - lift * H * (0.35 + 0.65 * liftCurve);

                        const vx = cx - fx;
                        const vy = cy - fy;
                        const len = Math.hypot(vx, vy) || 1;
                        ux = vx / len; // points toward revealed under-page (right-down)
                        uy = vy / len;
                        mx = (cx + fx) * 0.5;
                        my = (cy + fy) * 0.5;

                        // Un-peeled flat sheet sits on (Q - M)·u <= 0; revealed next page on (Q - M)·u >= 0
                        flatPoly = clipPoly(viewportPoly, mx, my, ux, uy, 1);
                        shadowSidePoly = clipPoly(viewportPoly, mx, my, ux, uy, -1);
                        flapSourcePoly = shadowSidePoly;
                        flapClipPoly = flatPoly;
                        flapDirSign = -1; // reflected flap extends along -u (onto flatPoly)
                    } else {
                        // Backward unfold: pull previous page from bottom-left corner C=(0,H) toward right-up F
                        const cx = 0, cy = H;
                        const fx = p * W * 2.06;
                        const fy = H - lift * H * (0.35 + 0.65 * liftCurve);

                        const vx = fx - cx;
                        const vy = fy - cy;
                        const len = Math.hypot(vx, vy) || 1;
                        ux = vx / len; // points toward still-visible current page (right-up)
                        uy = vy / len;
                        mx = (cx + fx) * 0.5;
                        my = (cy + fy) * 0.5;

                        // Incoming previous page occupies left half-plane (Q - M)·u <= 0
                        flatPoly = clipPoly(viewportPoly, mx, my, ux, uy, 1);
                        shadowSidePoly = clipPoly(viewportPoly, mx, my, ux, uy, -1);
                        flapSourcePoly = flatPoly;
                        flapClipPoly = shadowSidePoly;
                        flapDirSign = 1; // reflected flap extends along +u (hovering over current page)
                    }

                    // Clip top sheet cleanly along the exact physical fold crease
                    const activeTopPoly = (dir < 0 && crossChapterCurl) ? shadowSidePoly : flatPoly;
                    const clipCSS = polyToCSSClip(activeTopPoly);
                    top.layer.style.clipPath = clipCSS;
                    top.layer.style.webkitClipPath = clipCSS;

                    // Draw physical curled paper underside + cast shadow on Retina canvas
                    if (!ctx) return;
                    ctx.clearRect(0, 0, W, H);
                    if (flapSourcePoly.length < 3 || flapClipPoly.length < 3 || edgeFade <= 0.005) return;

                    const reflectedPoly = flapSourcePoly.map(pt => reflectPoint(pt, mx, my, ux, uy));

                    const shadowW = Math.min(50, Math.max(18, W * 0.055)) * (0.4 + 0.6 * edgeFade);

                    // 1. Soft crease drop shadow cast onto the underlying page
                    ctx.save();
                    ctx.beginPath();
                    ctx.moveTo(shadowSidePoly[0][0], shadowSidePoly[0][1]);
                    for (let i = 1; i < shadowSidePoly.length; i++) ctx.lineTo(shadowSidePoly[i][0], shadowSidePoly[i][1]);
                    ctx.closePath();
                    ctx.clip();

                    const castGrad = ctx.createLinearGradient(mx, my, mx + ux * shadowW, my + uy * shadowW);
                    const shadowAlpha = isPaperDark ? 0.55 : 0.24;
                    castGrad.addColorStop(0.0, 'rgba(0,0,0,' + (shadowAlpha * edgeFade).toFixed(3) + ')');
                    castGrad.addColorStop(0.35, 'rgba(0,0,0,' + (shadowAlpha * 0.42 * edgeFade).toFixed(3) + ')');
                    castGrad.addColorStop(1.0, 'rgba(0,0,0,0)');
                    ctx.fillStyle = castGrad;
                    ctx.fillRect(0, 0, W, H);
                    ctx.restore();

                    // 2. Curled paper back-face (reflected lifted corner) + soft drop shadow beneath flap
                    ctx.save();
                    ctx.beginPath();
                    ctx.moveTo(flapClipPoly[0][0], flapClipPoly[0][1]);
                    for (let i = 1; i < flapClipPoly.length; i++) ctx.lineTo(flapClipPoly[i][0], flapClipPoly[i][1]);
                    ctx.closePath();
                    ctx.clip();

                    let maxBackDepth = 0;
                    for (let i = 0; i < reflectedPoly.length; i++) {
                        const d = flapDirSign * ((reflectedPoly[i][0] - mx) * ux + (reflectedPoly[i][1] - my) * uy);
                        if (d > maxBackDepth) maxBackDepth = d;
                    }

                    ctx.save();
                    ctx.shadowColor = 'rgba(0,0,0,' + ((isPaperDark ? 0.55 : 0.26) * edgeFade).toFixed(3) + ')';
                    ctx.shadowBlur = 20 * (0.45 + 0.55 * edgeFade);
                    ctx.shadowOffsetX = flapDirSign * ux * 6;
                    ctx.shadowOffsetY = flapDirSign * uy * 6;
                    ctx.beginPath();
                    ctx.moveTo(reflectedPoly[0][0], reflectedPoly[0][1]);
                    for (let i = 1; i < reflectedPoly.length; i++) ctx.lineTo(reflectedPoly[i][0], reflectedPoly[i][1]);
                    ctx.closePath();

                    const rgb = parseHexRGB(paperHex);
                    const gradLen = Math.max(maxBackDepth, 24);
                    const curlGrad = ctx.createLinearGradient(
                        mx, my,
                        mx + flapDirSign * ux * gradLen,
                        my + flapDirSign * uy * gradLen
                    );
                    if (isPaperDark) {
                        curlGrad.addColorStop(0.0, shadeRGB(rgb, -12));
                        curlGrad.addColorStop(0.14, shadeRGB(rgb, 26));
                        curlGrad.addColorStop(0.32, shadeRGB(rgb, 14));
                        curlGrad.addColorStop(0.78, shadeRGB(rgb, 4));
                        curlGrad.addColorStop(1.0, shadeRGB(rgb, -8));
                    } else {
                        curlGrad.addColorStop(0.0, shadeRGB(rgb, -28));
                        curlGrad.addColorStop(0.12, shadeRGB(rgb, 22));
                        curlGrad.addColorStop(0.28, shadeRGB(rgb, 10));
                        curlGrad.addColorStop(0.78, shadeRGB(rgb, -6));
                        curlGrad.addColorStop(1.0, shadeRGB(rgb, -18));
                    }
                    ctx.fillStyle = curlGrad;
                    ctx.fill();
                    ctx.restore();

                    // Delicate paper-edge rim along the lifted corner boundary
                    ctx.beginPath();
                    ctx.moveTo(reflectedPoly[0][0], reflectedPoly[0][1]);
                    for (let i = 1; i < reflectedPoly.length; i++) ctx.lineTo(reflectedPoly[i][0], reflectedPoly[i][1]);
                    ctx.closePath();
                    ctx.strokeStyle = isPaperDark
                        ? 'rgba(255,255,255,' + (0.14 * edgeFade).toFixed(3) + ')'
                        : 'rgba(0,0,0,' + (0.12 * edgeFade).toFixed(3) + ')';
                    ctx.lineWidth = 0.85;
                    ctx.stroke();
                    ctx.restore();
                }

                function finishCurl(commit) {
                    if (animRAF) { cancelAnimationFrame(animRAF); animRAF = null; }
                    if (!curlActive) return;

                    const allowed = canTurn(curlDir);
                    const willCommit = commit && allowed;
                    const startP = curlP;
                    const targetP = willCommit ? 1.0 : 0.0;
                    const startLift = curlLift;
                    const dir = curlDir;
                    const duration = willCommit ? Math.max(150, (1 - startP) * 320) : Math.max(140, startP * 260);
                    const t0 = performance.now();

                    function step(now) {
                        const t = Math.min((now - t0) / duration, 1);
                        const eased = 1 - Math.pow(1 - t, 3);
                        const p = startP + (targetP - startP) * eased;
                        const lift = startLift * (1 - eased * 0.45);
                        renderCurl(dir, p, lift);
                        if (t < 1) {
                            animRAF = requestAnimationFrame(step);
                        } else {
                            animRAF = null;
                            if (willCommit) {
                                if (dir > 0) {
                                    if (currentSpread + 1 < totalSpreads) {
                                        // Zero-flash atomic swap:
                                        // 1. under.layer is already displaying the exact destination spread (currentSpread + 1).
                                        // 2. Keep top.layer clipped invisible while repositioning top.cols to currentSpread + 1.
                                        // 3. On the next compositor frame (after top.cols has painted), unclip top & hide under atomically!
                                        currentSpread += 1;
                                        top.layer.style.clipPath = 'polygon(0px 0px, 0px 0px, 0px 0px)';
                                        top.layer.style.webkitClipPath = 'polygon(0px 0px, 0px 0px, 0px 0px)';
                                        positionCols(top.cols, currentSpread);
                                        if (ctx) ctx.clearRect(0, 0, canvas.width, canvas.height);
                                        void top.cols.offsetWidth;
                                        requestAnimationFrame(function() {
                                            clearCurlVisuals();
                                            reportMetrics();
                                        });
                                    } else {
                                        // Chapter transition: keep clean paper visible (do NOT flash old page back!)
                                        curlActive = false;
                                        if (ctx) ctx.clearRect(0, 0, canvas.width, canvas.height);
                                        top.layer.style.clipPath = 'polygon(0px 0px, 0px 0px, 0px 0px)';
                                        top.layer.style.webkitClipPath = 'polygon(0px 0px, 0px 0px, 0px 0px)';
                                        window.webkit.messageHandlers.foliaBook.postMessage({ type: 'nextChapter' });
                                    }
                                } else {
                                    if (currentSpread > 0) {
                                        // For backward curl, top.layer ALREADY covers 100% of viewport with currentSpread - 1!
                                        currentSpread -= 1;
                                        clearCurlVisuals();
                                        reportMetrics();
                                    } else {
                                        // Previous chapter transition: keep active WebView transparent (prevSlot is ALREADY visible beneath!)
                                        curlActive = false;
                                        if (ctx) ctx.clearRect(0, 0, canvas.width, canvas.height);
                                        top.layer.style.clipPath = 'polygon(0px 0px, 0px 0px, 0px 0px)';
                                        top.layer.style.webkitClipPath = 'polygon(0px 0px, 0px 0px, 0px 0px)';
                                        under.layer.style.display = 'none';
                                        window.webkit.messageHandlers.foliaBook.postMessage({ type: 'prevChapter' });
                                    }
                                }
                            } else {
                                clearCurlVisuals();
                            }
                        }
                    }
                    animRAF = requestAnimationFrame(step);
                }

                function animateTurn(dir) {
                    if (!canTurn(dir)) {
                        // Gentle elastic corner peek & bounce at book boundaries
                        renderCurl(dir, 0.08, 0.14);
                        finishCurl(false);
                        return;
                    }
                    if (animRAF) { cancelAnimationFrame(animRAF); animRAF = null; }
                    curlActive = false;
                    renderCurl(dir, 0.02, 0.16);
                    finishCurl(true);
                }

                window.__foliaBook = {
                    updateCurl: function(dir, progress, lift) {
                        if (animRAF) { cancelAnimationFrame(animRAF); animRAF = null; }
                        renderCurl(dir, progress, lift);
                    },
                    finishCurl: finishCurl,
                    animateTurn: animateTurn,
                    relayout: function() { relayout(true, false); },
                    setAllowTwoUp: function(v) { allowTwoUp = !!v; relayout(true, false); },
                    setChapterBounds: function(prevFlag, nextFlag) {
                        hasPrevChapter = !!prevFlag;
                        hasNextChapter = !!nextFlag;
                    },
                    activate: function(landAtEnd, prevFlag, nextFlag) {
                        if (animRAF) { cancelAnimationFrame(animRAF); animRAF = null; }
                        hasPrevChapter = !!prevFlag;
                        hasNextChapter = !!nextFlag;
                        const b = stageBounds();
                        if (b.w !== lastLayoutW || b.h !== lastLayoutH) {
                            relayout(false, !!landAtEnd);
                        } else {
                            currentSpread = landAtEnd ? Math.max(0, totalSpreads - 1) : 0;
                            clearCurlVisuals();
                            reportMetrics();
                        }
                    },
                    parkAtEnd: function(endFlag) {
                        if (animRAF) { cancelAnimationFrame(animRAF); animRAF = null; }
                        const b = stageBounds();
                        if (b.w !== lastLayoutW || b.h !== lastLayoutH) {
                            relayout(false, !!endFlag);
                        } else {
                            currentSpread = endFlag ? Math.max(0, totalSpreads - 1) : 0;
                            clearCurlVisuals();
                            reportMetrics();
                        }
                    },
                    updatePaper: function(hex, dark) {
                        paperHex = hex;
                        isPaperDark = !!dark;
                        under.layer.style.setProperty('background-color', paperHex, 'important');
                        top.layer.style.setProperty('background-color', paperHex, 'important');
                        const grad = spineGradientCSS();
                        if (under.spine) under.spine.style.background = grad;
                        if (top.spine) top.spine.style.background = grad;
                    }
                };

                // Direct mouse-drag from right/left page corner or margin (interactive corner peel with mouse!)
                let mouseDrag = null;
                stage.addEventListener('mousedown', function(e) {
                    if (e.button !== 0) return;
                    if (e.target && e.target.closest('a, button, input')) return;
                    const W = window.innerWidth;
                    const H = window.innerHeight;
                    const xRatio = e.clientX / Math.max(W, 1);
                    const yRatio = e.clientY / Math.max(H, 1);
                    const inRightCorner = xRatio >= 0.80 || (xRatio >= 0.68 && yRatio >= 0.72);
                    const inLeftCorner = xRatio <= 0.20 || (xRatio <= 0.32 && yRatio >= 0.72);
                    if (!inRightCorner && !inLeftCorner) return;

                    mouseDrag = {
                        dir: inRightCorner ? 1 : -1,
                        startX: e.clientX,
                        startY: e.clientY,
                        active: false,
                        lastX: e.clientX,
                        vx: 0,
                        p: 0
                    };
                });

                window.addEventListener('mousemove', function(e) {
                    if (!mouseDrag) return;
                    const dx = e.clientX - mouseDrag.startX;
                    const dy = e.clientY - mouseDrag.startY;
                    mouseDrag.vx = e.clientX - mouseDrag.lastX;
                    mouseDrag.lastX = e.clientX;
                    if (!mouseDrag.active && Math.hypot(dx, dy) > 6) {
                        mouseDrag.active = true;
                        window.getSelection()?.removeAllRanges();
                    }
                    if (!mouseDrag.active) return;
                    const b = stageBounds();
                    const W = b.w;
                    const H = b.h;
                    const signed = mouseDrag.dir > 0 ? -dx : dx;
                    const rawP = Math.max(signed / Math.max(W * 0.46, 230), 0);
                    const lift = Math.min(Math.max((H - e.clientY) / Math.max(H * 1.5, 300), 0.04), 0.42);

                    // Auto-commit cleanly at 0.32 BEFORE fold bottom edge crosses the center spine crease!
                    if (rawP >= 0.32) {
                        const dir = mouseDrag.dir;
                        mouseDrag = null;
                        renderCurl(dir, 0.32, lift);
                        finishCurl(true);
                        return;
                    }
                    mouseDrag.p = rawP;
                    renderCurl(mouseDrag.dir, rawP, lift);
                });

                window.addEventListener('mouseup', function(e) {
                    if (!mouseDrag) return;
                    const md = mouseDrag;
                    mouseDrag = null;
                    if (md.active) {
                        const dirV = md.dir > 0 ? -md.vx : md.vx;
                        const projected = md.p + Math.max(0, dirV) * 0.012;
                        finishCurl(projected >= 0.18 || (dirV > 6 && md.p >= 0.04));
                    } else {
                        // Simple click in left/right edge turns page with smooth corner curl
                        const sel = window.getSelection();
                        if (!sel || sel.toString().trim().length === 0) {
                            const xRatio = e.clientX / Math.max(window.innerWidth, 1);
                            if (xRatio <= 0.14) animateTurn(-1);
                            else if (xRatio >= 0.86) animateTurn(1);
                        }
                    }
                });

                // Keyboard navigation
                window.addEventListener('keydown', function(e) {
                    if (e.metaKey || e.ctrlKey || e.altKey) return;
                    if (e.key === 'ArrowRight' || e.key === 'ArrowDown' || e.key === 'PageDown' || e.key === ' ') {
                        e.preventDefault();
                        animateTurn(1);
                    } else if (e.key === 'ArrowLeft' || e.key === 'ArrowUp' || e.key === 'PageUp') {
                        e.preventDefault();
                        animateTurn(-1);
                    }
                });

                // Wait cleanly for inline images (e.g. cover artwork) before signaling ready — NEVER flash after reveal!
                const imgs = Array.from(top.cols.querySelectorAll('img')).filter(function(im) { return !im.complete; });
                let resizeTimer = null;
                let readySent = false;

                function finishInitialReady() {
                    if (readySent) return;
                    const b = stageBounds();
                    if (b.w < 40 || b.h < 40) return;
                    readySent = true;
                    const prevW = top.cols.scrollWidth;
                    if (imgs.length > 0 || lastLayoutW !== b.w || lastLayoutH !== b.h) {
                        relayout(false, \(startEnd));
                    } else if (top.cols.scrollWidth !== prevW) {
                        relayout(true, \(startEnd));
                    }
                    if (!\(startEnd) && \(savedRatio) > 0 && \(savedRatio) <= 1.0 && totalSpreads > 1) {
                        currentSpread = Math.min(totalSpreads - 1, Math.round(\(savedRatio) * (totalSpreads - 1)));
                        clearCurlVisuals();
                        reportMetrics();
                    }
                    requestAnimationFrame(function() {
                        const pre = document.getElementById('folia-prehide');
                        if (pre) pre.remove();
                        requestAnimationFrame(function() {
                            window.webkit.messageHandlers.foliaBook.postMessage({ type: 'ready' });
                        });
                    });
                }

                function scheduleRelayout() {
                    clearTimeout(resizeTimer);
                    resizeTimer = setTimeout(function() {
                        if (!readySent) {
                            finishInitialReady();
                        } else {
                            relayout(true, false);
                        }
                    }, 35);
                }
                window.addEventListener('resize', scheduleRelayout);
                if (typeof ResizeObserver !== 'undefined') {
                    const ro = new ResizeObserver(scheduleRelayout);
                    ro.observe(stage);
                }

                relayout(false, \(startEnd));

                if (imgs.length === 0) {
                    finishInitialReady();
                } else {
                    let remaining = imgs.length;
                    const onImgDone = function() {
                        remaining -= 1;
                        if (remaining <= 0) finishInitialReady();
                    };
                    imgs.forEach(function(im) {
                        im.addEventListener('load', onImgDone, { once: true });
                        im.addEventListener('error', onImgDone, { once: true });
                    });
                    setTimeout(finishInitialReady, 90);
                }
            })();
            """
            webView.evaluateJavaScript(js, completionHandler: nil)
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let dict = message.body as? [String: Any],
                  let type = dict["type"] as? String,
                  let senderSlot = slot(for: message.webView)
            else { return }

            switch type {
            case "ready":
                markSlotReady(senderSlot)
            case "curlBoundary":
                guard senderSlot === activeSlot else { return }
                let dir = dict["dir"] as? Int ?? 1
                activeBoundaryDir = dir
                updateDeckZOrder()
            case "metrics":
                let page = dict["page"] as? Int ?? 1
                let total = dict["total"] as? Int ?? 1
                let twoUp = dict["twoUp"] as? Bool ?? false
                let ratio = dict["ratio"] as? Double ?? 0
                senderSlot.lastPage = page
                senderSlot.lastTotal = total
                senderSlot.lastTwoUp = twoUp
                if senderSlot === activeSlot {
                    parent.onPageMetricsChanged(page, total, twoUp)
                    parent.onPaginatedProgressChanged(ratio)
                    // Proactively keep the nearest boundary chapter positioned in Layer 2 before the user even gestures!
                    if total > 1 {
                        if page <= 1 && activeBoundaryDir != -1 {
                            activeBoundaryDir = -1
                            updateDeckZOrder()
                        } else if page >= total && activeBoundaryDir != 1 {
                            activeBoundaryDir = 1
                            updateDeckZOrder()
                        }
                    }
                }
            case "continuousScroll":
                guard senderSlot === activeSlot else { return }
                let ch = dict["chapter"] as? Int ?? 0
                let ratio = dict["ratio"] as? Double ?? 0
                parent.onContinuousScrollUpdated(ch, ratio)
            case "nextChapter":
                guard senderSlot === activeSlot else { return }
                parent.onRequestNextChapter()
            case "prevChapter":
                guard senderSlot === activeSlot else { return }
                parent.onRequestPrevChapter()
            default:
                break
            }
        }
    }
}
