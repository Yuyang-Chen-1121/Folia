import FoliaCore
import SwiftUI

struct WorkspaceView: View {
    @Environment(AppState.self) private var appState
    @State private var workspaceMinX: CGFloat = 575

    /// When Sidebar + List are visible, tabs & gallery bar lift seamlessly into the 52pt titlebar row
    /// aligned with the floating multi-function toolbar pill, while reader subbars align 1:1 with the 48pt Filter bar.
    private var liftsIntoTitlebar: Bool {
        appState.columnVisibility != .detailOnly
    }

    /// Dynamic safety clearance if the user drags the left columns narrower than the floating toolbar pill (~548pt).
    private var titlebarLeadingClearance: CGFloat {
        guard liftsIntoTitlebar else { return 0 }
        return max(0, 548 - workspaceMinX)
    }

    var body: some View {
        Group {
            if appState.isViewingGallery && (appState.isGalleryBrowseMode || appState.selectedDocument == nil) {
                BookshelfGalleryView(leadingHeaderClearance: titlebarLeadingClearance)
            } else {
                VStack(spacing: 0) {
                    if !appState.openTabDocuments.isEmpty || appState.isViewingGallery {
                        OpenDocumentTabsBar(
                            barHeight: liftsIntoTitlebar ? 52 : 46,
                            leadingClearance: titlebarLeadingClearance
                        )
                        FoliaHairlineDivider(isDark: appState.resolvedColorScheme == .dark)
                    }

                    Group {
                        if let primary = appState.selectedDocument, !primary.isTrashed {
                            if appState.isSplitViewEnabled {
                                HSplitView {
                                    DocumentPaneView(document: primary, isSecondary: false)
                                        .frame(minWidth: 260, maxWidth: .infinity, maxHeight: .infinity)

                                    if let secondary = appState.secondaryDocument, !secondary.isTrashed {
                                        DocumentPaneView(document: secondary, isSecondary: true)
                                            .frame(minWidth: 260, maxWidth: .infinity, maxHeight: .infinity)
                                    } else {
                                        SplitEmptyPaneView(primaryDoc: primary)
                                            .frame(minWidth: 260, maxWidth: .infinity, maxHeight: .infinity)
                                    }
                                }
                            } else {
                                DocumentPaneView(document: primary, isSecondary: false)
                            }
                        } else if let trashed = appState.selectedDocument, trashed.isTrashed {
                            TrashedDocumentPlaceholderView(document: trashed)
                        } else {
                            let isDark = appState.resolvedColorScheme == .dark
                            VStack(spacing: 14) {
                                Image(systemName: "books.vertical")
                                    .font(.system(size: 42, weight: .ultraLight))
                                    .foregroundStyle(.tertiary)
                                HStack(spacing: 10) {
                                    Button {
                                        appState.promptImportFiles()
                                    } label: {
                                        Label(appState.tr("导入文件", "Import Files"), systemImage: "doc.badge.plus")
                                            .font(FoliaType.control)
                                    }
                                    .buttonStyle(FoliaHoverPillButtonStyle(accentColor: appState.theme.accentColor, prominent: true))

                                    Button {
                                        appState.promptImportFolder()
                                    } label: {
                                        Label(appState.tr("导入文件夹", "Import Folder"), systemImage: "folder.badge.plus")
                                            .font(FoliaType.control)
                                    }
                                    .buttonStyle(FoliaHoverPillButtonStyle(accentColor: appState.theme.accentColor))

                                    Button {
                                        Task { await appState.createNewMarkdownNote() }
                                    } label: {
                                        Label(appState.tr("新建笔记", "New Note"), systemImage: "square.and.pencil")
                                            .font(FoliaType.control)
                                    }
                                    .buttonStyle(FoliaHoverPillButtonStyle(accentColor: appState.theme.accentColor))
                                }
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(
                                FoliaWindowAlignedSkinBackdrop(
                                    palette: appState.theme,
                                    isDark: isDark,
                                    isEnabled: appState.settings.themeSkinEnabled,
                                    prominence: .full
                                )
                                .ignoresSafeArea()
                            )
                        }
                    }
                }
            }
        }
        .background(
            GeometryReader { geo in
                Color.clear
                    .onAppear {
                        let x = geo.frame(in: .global).minX
                        if abs(x - workspaceMinX) > 1 { workspaceMinX = x }
                    }
                    .onChange(of: geo.frame(in: .global).minX) { _, newX in
                        if abs(newX - workspaceMinX) > 1 { workspaceMinX = newX }
                    }
            }
            .allowsHitTesting(false)
        )
        .ignoresSafeArea(.container, edges: liftsIntoTitlebar ? .top : [])
    }
}

// MARK: - Low-Memory Multi-Document Liquid Glass Tab Bar

private struct OpenDocumentTabsBar: View {
    @Environment(AppState.self) private var appState
    let barHeight: CGFloat
    let leadingClearance: CGFloat

    var body: some View {
        let palette = appState.theme
        let isDark = appState.resolvedColorScheme == .dark

        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                if appState.isViewingGallery {
                    BackToBookshelfPill(
                        palette: palette,
                        isDark: isDark,
                        isEnglish: appState.isEnglish,
                        onReturn: {
                            appState.isGalleryBrowseMode = true
                        }
                    )
                }

                ForEach(appState.openTabDocuments) { doc in
                    DocumentTabPill(
                        doc: doc,
                        isActive: appState.selectedDocumentID == doc.id,
                        palette: palette,
                        isDark: isDark,
                        isEnglish: appState.isEnglish,
                        onActivate: {
                            appState.selectDocument(doc, openInTab: true)
                        },
                        onClose: {
                            appState.closeTab(doc.id)
                        },
                        onOpenInSplit: {
                            appState.openInSplitView(doc)
                        },
                        onCloseOthers: {
                            appState.closeOtherTabs(keeping: doc.id)
                        },
                        onCloseAll: {
                            appState.closeAllTabs()
                        }
                    )
                }
            }
            .padding(.leading, 12 + leadingClearance)
            .padding(.trailing, 12)
            .frame(minHeight: barHeight)
        }
        .frame(height: barHeight)
        .background(FoliaUnifiedHeaderBar(palette: palette, isDark: isDark, skinEnabled: appState.settings.themeSkinEnabled))
    }
}

private struct BackToBookshelfPill: View {
    let palette: FoliaThemePalette
    let isDark: Bool
    let isEnglish: Bool
    let onReturn: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: onReturn) {
            HStack(spacing: 5) {
                Image(systemName: "chevron.left")
                    .font(.system(size: 10.5, weight: .bold))
                Image(systemName: "books.vertical.fill")
                    .font(.system(size: 12, weight: .medium))
                Text(isEnglish ? "Bookshelf" : "书架")
                    .font(FoliaType.control)
            }
            .foregroundStyle(palette.accentColor)
            .padding(.horizontal, 11)
            .padding(.vertical, 7.5)
            .background(
                FoliaGlassPillSurface(
                    palette: palette,
                    isDark: isDark,
                    isActive: false,
                    isHovered: isHovered,
                    cornerRadius: 10
                )
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(FoliaTactileButtonStyle())
        .onHover { isHovered = $0 }
        .help(isEnglish ? "Bookshelf" : "返回书架")
    }
}

private struct DocumentTabPill: View {
    let doc: Document
    let isActive: Bool
    let palette: FoliaThemePalette
    let isDark: Bool
    let isEnglish: Bool
    let onActivate: () -> Void
    let onClose: () -> Void
    let onOpenInSplit: () -> Void
    let onCloseOthers: () -> Void
    let onCloseAll: () -> Void

    @State private var isHovered = false
    @State private var isCloseHovered = false

    var body: some View {
        HStack(spacing: 6) {
            Button(action: onActivate) {
                HStack(spacing: 6) {
                    Image(systemName: doc.fileFormat.symbolName)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(isActive ? palette.accentColor : .secondary)
                    Text(doc.title)
                        .font(.system(size: 12.5, weight: isActive ? .semibold : .medium))
                        .foregroundStyle(isActive ? .primary : .secondary)
                        .lineLimit(1)
                        .frame(maxWidth: 230, alignment: .leading)
                }
                .padding(.leading, 12)
                .padding(.vertical, 7.5)
                .contentShape(Rectangle())
            }
            .buttonStyle(FoliaTactileButtonStyle(pressedScale: 0.985))

            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(isCloseHovered ? .primary : .secondary)
                    .opacity(isActive || isHovered ? 1.0 : 0.30)
            }
            .buttonStyle(FoliaHoverIconButtonStyle(accentColor: palette.accentColor, size: 20, cornerRadius: 10))
            .onHover { isCloseHovered = $0 }
            .padding(.trailing, 6)
            .help(isEnglish ? "Close Tab" : "关闭标签页")
        }
        .background(
            FoliaGlassPillSurface(
                palette: palette,
                isDark: isDark,
                isActive: isActive,
                isHovered: isHovered,
                cornerRadius: 10
            )
        )
        .onHover { isHovered = $0 }
        .contextMenu {
            Button(isEnglish ? "Open in Split View" : "在右侧分屏打开", action: onOpenInSplit)
            Divider()
            Button(isEnglish ? "Close Tab" : "关闭标签页", action: onClose)
            Button(isEnglish ? "Close Other Tabs" : "关闭其他标签页", action: onCloseOthers)
            Button(isEnglish ? "Close All Tabs" : "关闭全部标签页", action: onCloseAll)
        }
    }
}

private struct TrashedDocumentPlaceholderView: View {
    @Environment(AppState.self) private var appState
    let document: Document

    var body: some View {
        let isDark = appState.resolvedColorScheme == .dark
        VStack(spacing: 16) {
            Image(systemName: "trash")
                .font(.system(size: 38, weight: .ultraLight))
                .foregroundStyle(.tertiary)
            Text(document.title)
                .font(FoliaType.displayTitle)
                .tracking(-0.25)
            HStack(spacing: 10) {
                Button {
                    Task { await appState.restoreDocumentsFromTrash([document.id]) }
                } label: {
                    Label(appState.tr("放回原位置", "Put Back"), systemImage: "arrow.uturn.backward")
                        .font(FoliaType.control)
                }
                .buttonStyle(FoliaHoverPillButtonStyle(accentColor: appState.theme.accentColor, prominent: true))

                Button {
                    Task { await appState.permanentlyDeleteDocuments([document.id]) }
                } label: {
                    Label(appState.tr("永久删除", "Delete Permanently"), systemImage: "trash.slash")
                        .font(FoliaType.control)
                }
                .buttonStyle(FoliaHoverPillButtonStyle(accentColor: appState.theme.accentColor, destructive: true))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            FoliaWindowAlignedSkinBackdrop(
                palette: appState.theme,
                isDark: isDark,
                isEnabled: appState.settings.themeSkinEnabled,
                prominence: .full
            )
            .ignoresSafeArea()
        )
    }
}

private struct DocumentPaneView: View {
    @Environment(AppState.self) private var appState
    let document: Document
    let isSecondary: Bool

    var body: some View {
        VStack(spacing: 0) {
            if isSecondary {
                HStack(spacing: 8) {
                    FormatBadge(format: document.fileFormat)
                    Text(document.title)
                        .font(.caption.weight(.medium))
                        .lineLimit(1)
                    Spacer()
                    Button {
                        appState.secondaryDocumentID = nil
                        appState.isSplitViewEnabled = false
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption2.weight(.semibold))
                    }
                    .buttonStyle(FoliaHoverIconButtonStyle(accentColor: appState.theme.accentColor, size: 22, cornerRadius: 6))
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(FoliaLiquidGlassBar(palette: appState.theme, isDark: appState.resolvedColorScheme == .dark))
                Divider()
            }

            if document.isCloudOnly {
                CloudPlaceholderView(document: document)
            } else {
                switch document.fileFormat {
                case .pdf:
                    // Reuse live PDFView instance across PDF switches (no .id teardown -> instant switching!)
                    PDFReaderContainerView(document: document)
                case .markdown:
                    // Reuse live TextKit 2 + WKWebView instance across Markdown switches!
                    MarkdownEditorContainerView(document: document)
                case .txt:
                    PlainTextEditorContainerView(document: document)
                case .epub, .mobi, .azw:
                    EPUBReaderContainerView(document: document)
                        .id(document.id)
                }
            }
        }
        // Pure solid distraction-free canvas for active document preview (NEVER covered by artistic skin!)
        .background(appState.theme.resolvedCanvasColor(isDark: appState.resolvedColorScheme == .dark))
    }
}

private struct SplitEmptyPaneView: View {
    @Environment(AppState.self) private var appState
    let primaryDoc: Document

    var body: some View {
        let isDark = appState.resolvedColorScheme == .dark
        VStack(spacing: 14) {
            Image(systemName: "rectangle.split.2x1")
                .font(.system(size: 32, weight: .ultraLight))
                .foregroundStyle(.tertiary)
            Button {
                Task { await appState.createNewMarkdownNote(linkedTo: primaryDoc) }
            } label: {
                Label(appState.tr("新建关联笔记", "New Linked Note"), systemImage: "square.and.pencil")
                    .font(FoliaType.control)
            }
            .buttonStyle(FoliaHoverPillButtonStyle(accentColor: appState.theme.accentColor, prominent: true))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            FoliaWindowAlignedSkinBackdrop(
                palette: appState.theme,
                isDark: isDark,
                isEnabled: appState.settings.themeSkinEnabled,
                prominence: .full
            )
            .ignoresSafeArea()
        )
    }
}

private struct CloudPlaceholderView: View {
    @Environment(AppState.self) private var appState
    let document: Document

    var body: some View {
        let isDark = appState.resolvedColorScheme == .dark
        VStack(spacing: 16) {
            Image(systemName: "icloud.and.arrow.down")
                .font(.system(size: 40, weight: .ultraLight))
                .foregroundStyle(appState.theme.secondaryAccentColor)
            Text(document.title)
                .font(FoliaType.displayTitle)
                .tracking(-0.25)
            Button {
                Task { await appState.downloadOnDemandAndOpen(document) }
            } label: {
                Label(appState.tr("下载并阅读", "Download & Open"), systemImage: "arrow.down.circle.fill")
                    .font(FoliaType.control)
            }
            .buttonStyle(FoliaHoverPillButtonStyle(accentColor: appState.theme.accentColor, prominent: true))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            FoliaWindowAlignedSkinBackdrop(
                palette: appState.theme,
                isDark: isDark,
                isEnabled: appState.settings.themeSkinEnabled,
                prominence: .full
            )
            .ignoresSafeArea()
        )
    }
}
