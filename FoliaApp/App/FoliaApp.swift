import AppKit
import FoliaCore
import SwiftUI

@main
struct FoliaMainApp: App {
    @State private var appState = AppState.shared

    var body: some Scene {
        WindowGroup("Folia") {
            MainShellView()
                .environment(appState)
                .preferredColorScheme(appState.resolvedColorScheme)
                .tint(appState.theme.accentColor)
                .background(
                    WindowAppearanceBridge(
                        palette: appState.theme,
                        systemIsDark: appState.systemIsDark,
                        seamlessToolbar: true
                    )
                )
                .frame(minWidth: 980, minHeight: 640)
                .task {
                    await appState.bootstrap()
                }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didFinishLaunchingNotification)) { _ in
                    MenuBarLocalizer.apply(isEnglish: appState.isEnglish)
                }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                    MenuBarLocalizer.apply(isEnglish: appState.isEnglish)
                    Task { await appState.consumeSharedInbox() }
                }
        }
        .windowStyle(.automatic)
        .windowToolbarStyle(.unified(showsTitle: false))
        .commands {
            FoliaCommands(appState: appState)
        }

        // Singleton hidden-titlebar Settings Window
        Window(appState.tr("设置", "Settings"), id: "folia-settings") {
            let headerHex = appState.theme.usesCustomCanvas
                ? appState.theme.surfaceHex
                : (appState.resolvedColorScheme == .dark ? "#252528" : "#ECECEE")
            SettingsView()
                .environment(appState)
                .preferredColorScheme(appState.resolvedColorScheme)
                .tint(appState.theme.accentColor)
                .background(
                    WindowAppearanceBridge(
                        palette: appState.theme,
                        systemIsDark: appState.systemIsDark,
                        transparentTitlebar: true,
                        customBackgroundHex: headerHex,
                        windowTitle: appState.tr("设置", "Settings")
                    )
                )
                .frame(width: 560, height: 556)
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)

        // Minimal About Folia Window (Version + Clickable Apache-2.0 Full License)
        Window(appState.tr("关于 Folia", "About Folia"), id: "folia-about") {
            AboutFoliaView()
                .environment(appState)
                .preferredColorScheme(appState.resolvedColorScheme)
                .tint(appState.theme.accentColor)
                .background(
                    WindowAppearanceBridge(
                        palette: appState.theme,
                        systemIsDark: appState.systemIsDark,
                        transparentTitlebar: true,
                        windowTitle: appState.tr("关于 Folia", "About Folia")
                    )
                )
                .frame(width: 320, height: 278)
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)

        // Native Bilingual Folia Help Window
        Window(appState.tr("Folia 帮助", "Folia Help"), id: "folia-help") {
            FoliaHelpView()
                .environment(appState)
                .preferredColorScheme(appState.resolvedColorScheme)
                .tint(appState.theme.accentColor)
                .background(
                    WindowAppearanceBridge(
                        palette: appState.theme,
                        systemIsDark: appState.systemIsDark,
                        transparentTitlebar: true,
                        windowTitle: appState.tr("Folia 帮助", "Folia Help")
                    )
                )
                .frame(minWidth: 700, idealWidth: 760, minHeight: 480, idealHeight: 540)
        }
        .windowStyle(.hiddenTitleBar)
    }
}

struct FoliaCommands: Commands {
    let appState: AppState
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .appInfo) {
            Button(appState.tr("关于 Folia", "About Folia")) {
                openWindow(id: "folia-about")
            }
        }

        CommandGroup(replacing: .help) {
            Button(appState.tr("Folia 帮助", "Folia Help")) {
                openWindow(id: "folia-help")
            }
            .keyboardShortcut("?", modifiers: .command)
        }

        CommandGroup(replacing: .appSettings) {
            Button(appState.tr("设置…", "Settings…")) {
                openWindow(id: "folia-settings")
            }
            .keyboardShortcut(",", modifiers: .command)
        }

        CommandGroup(replacing: .newItem) {
            Button(appState.tr("新建笔记", "New Note")) {
                Task { await appState.createNewMarkdownNote() }
            }
            .keyboardShortcut("n", modifiers: .command)

            Button(appState.tr("导入文件…", "Import Files…")) {
                appState.promptImportFiles()
            }
            .keyboardShortcut("o", modifiers: .command)

            Button(appState.tr("导入文件夹…", "Import Folder…")) {
                appState.promptImportFolder()
            }
            .keyboardShortcut("o", modifiers: [.command, .shift])

            Divider()

            Button(appState.tr("新建关联笔记", "New Linked Note")) {
                Task { await appState.createNewMarkdownNote(linkedTo: appState.selectedDocument) }
            }
            .keyboardShortcut("n", modifiers: [.command, .shift])
            .disabled(appState.selectedDocument == nil)
        }

        CommandGroup(replacing: .saveItem) {
            Button(appState.tr("保存", "Save")) {
                NotificationCenter.default.post(name: .foliaSaveActiveDocument, object: appState.selectedDocumentID)
            }
            .keyboardShortcut("s", modifiers: .command)
            .disabled(appState.selectedDocument == nil)
        }

        CommandGroup(after: .textEditing) {
            Button(appState.tr("全局全文检索…", "Global Full-Text Search…")) {
                appState.isGlobalSearchPresented = true
            }
            .keyboardShortcut("f", modifiers: [.command, .shift])

            Button(appState.tr("命令面板…", "Command Palette…")) {
                appState.isCommandPalettePresented = true
            }
            .keyboardShortcut("k", modifiers: .command)
        }

        // Inject directly into macOS's built-in View menu (no duplicate "显示" + "View" top-level menus!)
        CommandGroup(after: .sidebar) {
            Divider()

            Button(appState.tr("切换侧边栏", "Toggle Sidebar")) {
                withAnimation(.easeInOut(duration: 0.18)) {
                    appState.columnVisibility = (appState.columnVisibility == .detailOnly) ? .all : .detailOnly
                }
            }
            .keyboardShortcut("\\", modifiers: .command)

            Button(appState.tr("切换检查器", "Toggle Inspector")) {
                appState.isInspectorPresented.toggle()
            }
            .keyboardShortcut("i", modifiers: [.command, .option])

            Button(appState.tr("切换分屏对照", "Toggle Split View")) {
                appState.isSplitViewEnabled.toggle()
            }
            .keyboardShortcut("s", modifiers: [.command, .option])

            Divider()

            Menu(appState.tr("阅读色调", "Theme")) {
                ForEach(AppThemeMode.allCases) { mode in
                    Button {
                        appState.settings.themeMode = mode
                    } label: {
                        Text(mode.localizedName(english: appState.isEnglish))
                    }
                }
            }

            Menu(appState.tr("语言", "Language")) {
                ForEach(AppLanguage.allCases) { lang in
                    Button(lang.nativeDisplayName) {
                        appState.settings.language = lang
                    }
                }
            }
        }

        CommandMenu(appState.tr("文献", "Library")) {
            Menu(appState.tr("复制引用格式", "Copy Citation")) {
                ForEach(CitationStyle.allCases) { style in
                    Button(style.rawValue) {
                        if let doc = appState.selectedDocument {
                            appState.copyCitation(for: doc, style: style)
                        }
                    }
                }
            }
            .disabled(appState.selectedDocument == nil)

            Button(appState.tr("自动抓取元数据", "Fetch Metadata")) {
                if let doc = appState.selectedDocument {
                    Task { await appState.enrichMetadataNow(for: doc) }
                }
            }
            .disabled(appState.selectedDocument == nil)

            Divider()

            Button(appState.tr("立即云端增量备份", "Back Up to Cloud Now")) {
                Task { await appState.triggerIncrementalBackup() }
            }
            .keyboardShortcut("b", modifiers: [.command, .shift])
        }
    }
}
