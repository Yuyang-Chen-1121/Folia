import AppKit
import FoliaCore
import SwiftUI
import UniformTypeIdentifiers
import WebKit

struct MainShellView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showActivityPopover = false
    @State private var showThemePopover = false
    @State private var showImportPopover = false
    @State private var isWindowDropTargeted = false
    @State private var rootWindowFrame: CGRect = .zero
    @State private var inspectorWidth: CGFloat = 328
    @State private var deleteKeyMonitor: Any?

    var body: some View {
        @Bindable var state = appState
        let palette = appState.theme
        let isDark = appState.resolvedColorScheme == .dark

        ZStack {
            // ONE single continuous full-window background spanning behind Sidebar, List, Workspace & Inspector
            FoliaThemeSkinBackdrop(
                palette: palette,
                isDark: isDark,
                isEnabled: appState.settings.themeSkinEnabled,
                prominence: .full
            )
            .ignoresSafeArea()
            .background(
                GeometryReader { fullGeo in
                    Color.clear
                        .onAppear {
                            let frame = fullGeo.frame(in: .global)
                            if frame.width > 120, frame.height > 120 {
                                rootWindowFrame = frame
                            }
                        }
                        .onChange(of: fullGeo.frame(in: .global)) { _, newFrame in
                            if newFrame.width > 120, newFrame.height > 120, newFrame != rootWindowFrame {
                                rootWindowFrame = newFrame
                            }
                        }
                }
                .ignoresSafeArea()
            )

            NavigationSplitView(columnVisibility: $state.columnVisibility) {
                    SidebarView()
                        .navigationSplitViewColumnWidth(min: 185, ideal: 225, max: 420)
                } content: {
                    DocumentListView()
                        .navigationSplitViewColumnWidth(min: 260, ideal: 350, max: 960)
                } detail: {
                    HStack(spacing: 0) {
                        WorkspaceView()
                            .frame(maxWidth: .infinity, maxHeight: .infinity)

                        if appState.isInspectorPresented {
                            InspectorView(panelWidth: $inspectorWidth)
                                .transition(.move(edge: .trailing).combined(with: .opacity))
                        }
                    }
                    .animation(FoliaMotion.snappy(reduceMotion: reduceMotion), value: appState.isInspectorPresented)
                }
                .toolbarBackground(.hidden, for: .windowToolbar)
                .toolbar {
                ToolbarItemGroup(placement: .primaryAction) {
                    Button {
                        showImportPopover.toggle()
                    } label: {
                        Label(appState.tr("导入", "Import"), systemImage: "square.and.arrow.down")
                    }
                    .help(appState.tr("导入文件或文件夹", "Import Files or Folders"))
                    .popover(isPresented: $showImportPopover, arrowEdge: .bottom) {
                        VStack(alignment: .leading, spacing: 4) {
                            Button {
                                showImportPopover = false
                                appState.promptImportFiles()
                            } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: "doc.badge.plus")
                                        .frame(width: 16)
                                        .foregroundStyle(appState.theme.accentColor)
                                    Text(appState.tr("导入文件…", "Import Files…"))
                                    Spacer()
                                    Text("⌘O")
                                        .font(.caption2.monospaced())
                                        .foregroundStyle(.tertiary)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 7)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(FoliaHoverRowButtonStyle(cornerRadius: 7, accentColor: appState.theme.accentColor))

                            FoliaHairlineDivider(isDark: isDark)

                            Button {
                                showImportPopover = false
                                appState.promptImportFolder()
                            } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: "folder.badge.plus")
                                        .frame(width: 16)
                                        .foregroundStyle(appState.theme.accentColor)
                                    Text(appState.tr("导入文件夹…", "Import Folder…"))
                                    Spacer()
                                    Text("⇧⌘O")
                                        .font(.caption2.monospaced())
                                        .foregroundStyle(.tertiary)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 7)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(FoliaHoverRowButtonStyle(cornerRadius: 7, accentColor: appState.theme.accentColor))
                        }
                        .padding(6)
                        .frame(width: 210)
                    }

                    Button {
                        Task { await appState.createNewMarkdownNote() }
                    } label: {
                        Label(appState.tr("新建笔记", "New Note"), systemImage: "square.and.pencil")
                    }
                    .help(appState.tr("新建笔记", "New Note"))

                    Button {
                        appState.isGlobalSearchPresented = true
                    } label: {
                        Label(appState.tr("全文检索", "Search"), systemImage: "magnifyingglass")
                    }
                    .help(appState.tr("全局全文检索", "Global Full-Text Search"))

                    Button {
                        appState.isCommandPalettePresented = true
                    } label: {
                        Label(appState.tr("命令面板", "Commands"), systemImage: "command")
                    }
                    .help(appState.tr("命令面板", "Command Palette"))

                    Button {
                        appState.isSplitViewEnabled.toggle()
                    } label: {
                        Label(
                            appState.tr("分屏对照", "Split View"),
                            systemImage: appState.isSplitViewEnabled ? "rectangle.split.2x1.fill" : "rectangle.split.2x1"
                        )
                    }
                    .help(appState.tr("分屏对照", "Split View"))

                    Button {
                        showThemePopover.toggle()
                    } label: {
                        Label(appState.tr("颜色", "Color"), systemImage: "paintpalette")
                    }
                    .help(appState.tr("颜色与主题", "Color & Theme"))
                    .popover(isPresented: $showThemePopover, arrowEdge: .bottom) {
                        QuickThemeLanguagePopover()
                            .environment(appState)
                    }

                    Button {
                        showActivityPopover.toggle()
                    } label: {
                        ActivityStatusBadge(
                            activities: appState.activities,
                            isConnectedToCloud: appState.isCloudConnected
                        )
                    }
                    .buttonStyle(.borderless)
                    .help(appState.tr("后台状态", "Activity"))
                    .popover(isPresented: $showActivityPopover, arrowEdge: .bottom) {
                        ActivityStatusPopover()
                            .environment(appState)
                    }

                    Button {
                        appState.isInspectorPresented.toggle()
                    } label: {
                        Label(appState.tr("检查器", "Inspector"), systemImage: "sidebar.right")
                    }
                    .help(appState.tr("检查器", "Inspector"))
                }
            }

            if isWindowDropTargeted {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [7]))
                    .background(Color.accentColor.opacity(0.05))
                    .padding(8)
                    .allowsHitTesting(false)
            }

            if appState.isCommandPalettePresented {
                Color.black.opacity(0.22)
                    .ignoresSafeArea()
                    .onTapGesture { appState.isCommandPalettePresented = false }
                CommandPaletteView()
                    .transition(.opacity.combined(with: .scale(scale: 0.97)))
            }

            if appState.isGlobalSearchPresented {
                Color.black.opacity(0.22)
                    .ignoresSafeArea()
                    .onTapGesture { appState.isGlobalSearchPresented = false }
                GlobalSearchView()
                    .transition(.opacity.combined(with: .scale(scale: 0.97)))
            }

            if let message = appState.toastMessage {
                let isDark = appState.resolvedColorScheme == .dark
                VStack {
                    Spacer()
                    HStack(spacing: 8) {
                        Image(systemName: appState.toastIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                            .foregroundStyle(appState.toastIsError ? .orange : .green)
                        Text(message)
                            .font(.callout.weight(.medium))
                            .lineLimit(2)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background {
                        ZStack {
                            Capsule().fill(.ultraThinMaterial)
                            Capsule().fill(appState.theme.resolvedCardColor(isDark: isDark).opacity(isDark ? 0.52 : 0.65))
                            Capsule().fill(
                                LinearGradient(
                                    colors: [Color.white.opacity(isDark ? 0.14 : 0.62), Color.clear],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                            )
                        }
                    }
                    .overlay(
                        Capsule().strokeBorder(
                            LinearGradient(
                                colors: [Color.white.opacity(isDark ? 0.24 : 0.78), Color.primary.opacity(0.08)],
                                startPoint: .top,
                                endPoint: .bottom
                            ),
                            lineWidth: 0.9
                        )
                    )
                    .shadow(color: .black.opacity(isDark ? 0.34 : 0.15), radius: 14, y: 6)
                    .padding(.bottom, 20)
                }
                .allowsHitTesting(false)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $isWindowDropTargeted) { providers in
            appState.handleFileDrop(providers)
        }
        .animation(FoliaMotion.fluid(reduceMotion: reduceMotion), value: appState.isCommandPalettePresented)
        .animation(FoliaMotion.fluid(reduceMotion: reduceMotion), value: appState.isGlobalSearchPresented)
        .animation(FoliaMotion.snappy(reduceMotion: reduceMotion), value: appState.toastMessage)
        .sheet(isPresented: $state.isNewSmartViewPresented) {
            SmartViewEditorSheet()
                .environment(appState)
        }
        .sheet(isPresented: $state.isNewCollectionPresented) {
            NewCollectionSheet()
                .environment(appState)
        }
        .alert(
            appState.tr("永久删除选中文档？", "Delete Selected Permanently?"),
            isPresented: Binding(
                get: { appState.pendingPermanentDeleteDocIDs != nil },
                set: { if !$0 { appState.pendingPermanentDeleteDocIDs = nil } }
            )
        ) {
            Button(appState.tr("取消", "Cancel"), role: .cancel) {
                appState.pendingPermanentDeleteDocIDs = nil
            }
            Button(appState.tr("永久删除", "Delete Permanently"), role: .destructive) {
                let ids = appState.pendingPermanentDeleteDocIDs ?? []
                appState.pendingPermanentDeleteDocIDs = nil
                Task { await appState.permanentlyDeleteDocuments(ids) }
            }
        } message: {
            let count = appState.pendingPermanentDeleteDocIDs?.count ?? 0
            Text(appState.tr(
                "已选中的 \(count) 篇文档将从 Folia 中永久移除，原文件会移至系统废纸篓。",
                "\(count) selected document(s) will be permanently removed from Folia."
            ))
        }
        .onAppear {
            installDeleteKeyMonitor()
        }
        .onDisappear {
            if let monitor = deleteKeyMonitor {
                NSEvent.removeMonitor(monitor)
                deleteKeyMonitor = nil
            }
        }
        .environment(\.foliaWindowFrame, rootWindowFrame)
    }

    private func installDeleteKeyMonitor() {
        guard deleteKeyMonitor == nil else { return }
        deleteKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak appState] event in
            guard let appState else { return event }
            // Support Backspace (51) & Forward Delete (117), bare or with Command (⌘⌫)
            guard event.keyCode == 51 || event.keyCode == 117 else { return event }
            let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
            guard mods.isEmpty || mods == .command else { return event }

            // Only act on the main Folia workspace window when no modal/sheet/overlay is open
            guard let win = event.window,
                  win.attachedSheet == nil,
                  !(win is NSPanel),
                  win.title == "Folia",
                  !appState.isCommandPalettePresented,
                  !appState.isGlobalSearchPresented,
                  !appState.isNewSmartViewPresented,
                  !appState.isNewCollectionPresented,
                  appState.pendingPermanentDeleteDocIDs == nil
            else {
                return event
            }

            // Never hijack Delete while user is editing text, web views, or deleting a selected PDF canvas annotation
            if let responder = win.firstResponder {
                if responder is NSText || responder is NSTextView || responder is NSTextField || responder is WKWebView {
                    return event
                }
                if let pdfOwner = responder as? FoliaPDFAnnotationOwner, pdfOwner.hasSelectedPDFAnnotation {
                    return event
                }
                let className = NSStringFromClass(type(of: responder))
                if className.contains("Text") || className.contains("Field") || className.contains("WKContent") || className.contains("Editor") || className.contains("PDF") {
                    return event
                }
            }

            return appState.performContextualDelete() ? nil : event
        }
    }
}

private struct QuickThemeLanguagePopover: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        @Bindable var state = appState
        let isDark = appState.resolvedColorScheme == .dark

        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(appState.tr("颜色", "Color"))
                    .font(FoliaType.sectionHeading)
                    .tracking(-0.15)
                Spacer()
                Picker("", selection: $state.settings.language) {
                    Text("中文").tag(AppLanguage.zhHans)
                    Text("English").tag(AppLanguage.en)
                }
                .pickerStyle(.segmented)
                .frame(width: 118)
            }

            // macOS-style 13-dot spectrum color row (zero text labels, multicolor first, full width)
            FoliaColorSpectrumPicker(
                selection: $state.settings.themeMode,
                dotSize: 19,
                fillWidth: true
            )

            FoliaHairlineDivider(isDark: isDark)

            // Artistic Theme Skin switch (default OFF = pure solid color; ON = curated skin matching Color)
            Toggle(isOn: $state.settings.themeSkinEnabled) {
                HStack(spacing: 7) {
                    Image(systemName: "sparkles.rectangle.stack")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(appState.theme.accentColor)
                    Text(appState.tr("主题", "Theme"))
                        .font(FoliaType.sidebarItem)
                }
            }
            .toggleStyle(.switch)
        }
        .padding(16)
        .frame(width: 428)
    }
}

private struct ActivityStatusBadge: View {
    let activities: [BackgroundActivity]
    let isConnectedToCloud: Bool

    var body: some View {
        HStack(spacing: 5) {
            if let active = activities.first {
                if let progress = active.progress {
                    ProgressView(value: progress)
                        .progressViewStyle(.circular)
                        .controlSize(.small)
                } else {
                    ProgressView()
                        .controlSize(.small)
                }
            } else {
                Image(systemName: isConnectedToCloud ? "icloud.and.arrow.up" : "checkmark.circle")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: 24, height: 24)
    }
}

private struct ActivityStatusPopover: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(appState.tr("后台任务", "Activity"))
                    .font(.headline)
                Spacer()
                if appState.isCloudConnected {
                    Button {
                        Task { await appState.triggerIncrementalBackup() }
                    } label: {
                        Label(appState.tr("备份", "Sync"), systemImage: "arrow.triangle.2.circlepath")
                            .font(.caption.weight(.medium))
                    }
                    .buttonStyle(FoliaHoverPillButtonStyle(accentColor: appState.theme.accentColor))
                    .disabled(appState.isSyncing)
                }
            }

            Divider()

            if appState.activities.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    Text(appState.tr("已同步", "Up to Date"))
                        .font(FoliaType.control)
                    Spacer()
                    if let last = appState.lastBackupDateString {
                        Text(last)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 4)
            } else {
                ForEach(appState.activities) { activity in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(activity.title)
                            .font(.subheadline.weight(.medium))
                        if !activity.detail.isEmpty {
                            Text(activity.detail)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                        if let p = activity.progress {
                            ProgressView(value: p)
                        } else {
                            ProgressView()
                                .controlSize(.small)
                        }
                    }
                }
            }
        }
        .padding(14)
        .frame(width: 280)
    }
}
