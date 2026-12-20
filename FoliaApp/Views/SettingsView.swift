import AppKit
import FoliaCore
import FoliaSync
import SwiftUI

struct SettingsView: View {
    @Environment(AppState.self) private var appState
    @State private var selectedTab: SettingsTab = .general

    enum SettingsTab: String, CaseIterable, Identifiable {
        case general
        case cloud
        case shortcuts

        var id: String { rawValue }

        var icon: String {
            switch self {
            case .general: return "gearshape"
            case .cloud: return "icloud"
            case .shortcuts: return "keyboard"
            }
        }

        func title(english: Bool) -> String {
            switch self {
            case .general: return english ? "General" : "通用"
            case .cloud: return english ? "Cloud Backup" : "云备份"
            case .shortcuts: return english ? "Shortcuts" : "快捷键"
            }
        }
    }

    private var isDark: Bool {
        appState.resolvedColorScheme == .dark
    }

    private var windowBackground: Color {
        appState.theme.resolvedListWellColor(isDark: isDark)
    }

    var body: some View {
        VStack(spacing: 0) {
            // Pure SwiftUI Liquid Glass icon tab bar seamlessly extending behind traffic lights
            HStack(spacing: 12) {
                ForEach(SettingsTab.allCases) { tab in
                    SettingsTabButton(
                        title: tab.title(english: appState.isEnglish),
                        icon: tab.icon,
                        isSelected: selectedTab == tab,
                        palette: appState.theme,
                        isDark: isDark
                    ) {
                        selectedTab = tab
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)
            .padding(.bottom, 10)
            .frame(maxWidth: .infinity)
            .background(
                FoliaLiquidGlassBar(palette: appState.theme, isDark: isDark)
                    .ignoresSafeArea(.all, edges: .top)
            )

            FoliaHairlineDivider(isDark: isDark)

            Group {
                switch selectedTab {
                case .general:
                    GeneralSettingsPane()
                case .cloud:
                    CloudSyncSettingsPane()
                case .shortcuts:
                    ShortcutsSettingsPane()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(
                FoliaThemeSkinBackdrop(
                    palette: appState.theme,
                    isDark: isDark,
                    isEnabled: appState.settings.themeSkinEnabled,
                    prominence: .chrome
                )
            )
        }
        .ignoresSafeArea(.container, edges: .top)
    }
}

private struct SettingsTabButton: View {
    let title: String
    let icon: String
    let isSelected: Bool
    let palette: FoliaThemePalette
    let isDark: Bool
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 18, weight: .regular))
                Text(title)
                    .font(.caption.weight(isSelected ? .semibold : .regular))
            }
            .foregroundStyle(isSelected ? palette.accentColor : Color.secondary)
            .frame(minWidth: 82)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(
                FoliaGlassPillSurface(
                    palette: palette,
                    isDark: isDark,
                    isActive: isSelected,
                    isHovered: isHovered,
                    cornerRadius: 10
                )
            )
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(FoliaTactileButtonStyle())
        .onHover { isHovered = $0 }
    }
}

private struct SettingsCard<Content: View>: View {
    @Environment(AppState.self) private var appState
    let title: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        let isDark = appState.resolvedColorScheme == .dark

        VStack(alignment: .leading, spacing: 9) {
            Text(title)
                .font(FoliaType.sectionHeading)
                .tracking(-0.15)
                .foregroundStyle(.primary)
                .padding(.horizontal, 4)

            VStack(alignment: .leading, spacing: 13) {
                content()
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                FoliaGlassCardSurface(
                    palette: appState.theme,
                    isDark: isDark,
                    isSelected: false,
                    isHovered: false,
                    cornerRadius: 14,
                    translucentOverSkin: appState.settings.themeSkinEnabled
                )
            )
        }
    }
}

private struct GeneralSettingsPane: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        @Bindable var state = appState

        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                SettingsCard(title: appState.tr("语言", "Language")) {
                    HStack {
                        Text(appState.tr("界面语言", "Interface Language"))
                            .font(.callout)
                        Spacer()
                        Picker("", selection: $state.settings.language) {
                            Text("简体中文").tag(AppLanguage.zhHans)
                            Text("English").tag(AppLanguage.en)
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                        .frame(width: 170)
                    }
                }

                SettingsCard(title: appState.tr("颜色", "Color")) {
                    FoliaColorSpectrumPicker(
                        selection: $state.settings.themeMode,
                        dotSize: 22,
                        fillWidth: true
                    )
                }

                SettingsCard(title: appState.tr("主题", "Theme")) {
                    Toggle(
                        appState.tr("开启主题皮肤", "Enable Theme Skin"),
                        isOn: $state.settings.themeSkinEnabled
                    )
                    .toggleStyle(.switch)
                }

                SettingsCard(title: appState.tr("本地文献库", "Local Library")) {
                    HStack(spacing: 10) {
                        Text(appState.settings.libraryPath)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        Button(action: pickLibraryFolder) {
                            Text(appState.tr("更改目录…", "Change…"))
                                .font(FoliaType.control)
                        }
                        .buttonStyle(FoliaHoverPillButtonStyle(accentColor: appState.theme.accentColor))
                    }
                }

                SettingsCard(title: appState.tr("自动重命名", "Auto-Rename")) {
                    Toggle(
                        appState.tr("元数据更新时同步物理文件名", "Sync filename on metadata update"),
                        isOn: $state.settings.autoRenameOnMetadataUpdate
                    )
                    .toggleStyle(.switch)

                    Divider()

                    HStack(spacing: 12) {
                        Text(appState.tr("命名模板", "Template"))
                            .font(.callout)
                        Spacer()
                        TextField(
                            "",
                            text: $state.settings.renameTemplate,
                            prompt: Text(RenameTemplateEngine.localizedDefaultTemplate(english: appState.isEnglish))
                        )
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 260)
                    }
                }

                SettingsCard(title: appState.tr("文档保存", "Document Saving")) {
                    Toggle(
                        appState.tr("自动保存编辑内容", "Auto-save edits"),
                        isOn: $state.settings.autoSaveEdits
                    )
                    .toggleStyle(.switch)
                }
            }
            .padding(20)
        }
    }

    private func pickLibraryFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = appState.tr("选择目录", "Choose Folder")
        if panel.runModal() == .OK, let url = panel.url {
            Task { await appState.openLibrary(at: url) }
        }
    }
}

private struct CloudSyncSettingsPane: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        @Bindable var state = appState

        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                SettingsCard(title: appState.tr("云盘连接", "Cloud Drive")) {
                    if let connectedName = appState.activeCloudDisplayName {
                        HStack(spacing: 10) {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(.green)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(connectedName)
                                    .font(.callout.weight(.medium))
                                if !appState.settings.cloudBackupFolderPath.isEmpty {
                                    Text(appState.settings.cloudBackupFolderPath)
                                        .font(.caption2.monospaced())
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }
                            }
                            Spacer()
                            if !appState.settings.cloudBackupFolderPath.isEmpty {
                                Button {
                                    appState.revealCloudBackupInFinder()
                                } label: {
                                    Text(appState.tr("在 Finder 打开", "Open"))
                                        .font(FoliaType.control)
                                }
                                .buttonStyle(FoliaHoverPillButtonStyle(accentColor: appState.theme.accentColor))
                            }
                            Button {
                                appState.disconnectCloudDrive()
                            } label: {
                                Text(appState.tr("断开", "Disconnect"))
                                    .font(FoliaType.control)
                            }
                            .buttonStyle(FoliaHoverPillButtonStyle(accentColor: appState.theme.accentColor, destructive: true))
                        }
                    } else {
                        VStack(alignment: .leading, spacing: 10) {
                            if !appState.detectedCloudDrives.isEmpty {
                                ForEach(appState.detectedCloudDrives) { drive in
                                    HStack(spacing: 10) {
                                        Image(systemName: drive.iconName)
                                            .foregroundStyle(appState.theme.accentColor)
                                            .frame(width: 18)
                                        Text(drive.displayName)
                                            .font(.callout)
                                            .lineLimit(1)
                                        Spacer()
                                        Button {
                                            Task { await appState.connectCloudDrive(drive) }
                                        } label: {
                                            Text(appState.tr("一键连接", "Connect"))
                                                .font(FoliaType.control)
                                        }
                                        .buttonStyle(FoliaHoverPillButtonStyle(accentColor: appState.theme.accentColor, prominent: true))
                                    }
                                }
                                Divider()
                            }

                            HStack(spacing: 10) {
                                Button {
                                    appState.pickCustomCloudBackupFolder()
                                } label: {
                                    Label(appState.tr("选择云盘目录…", "Choose Cloud Folder…"), systemImage: "folder.badge.plus")
                                        .font(FoliaType.control)
                                }
                                .buttonStyle(FoliaHoverPillButtonStyle(accentColor: appState.theme.accentColor))

                                Spacer()

                                Button {
                                    appState.refreshDetectedCloudDrives()
                                } label: {
                                    Image(systemName: "arrow.clockwise")
                                        .font(.system(size: 12.5, weight: .medium))
                                }
                                .buttonStyle(FoliaHoverIconButtonStyle(accentColor: appState.theme.accentColor, size: 28))
                                .help(appState.tr("重新检测本机云盘", "Rescan Cloud Drives"))
                            }
                        }
                    }
                }

                SettingsCard(title: appState.tr("增量备份与恢复", "Backup & Restore")) {
                    HStack(spacing: 10) {
                        Button {
                            Task { await appState.triggerIncrementalBackup() }
                        } label: {
                            Label(appState.tr("立即增量备份", "Back Up Now"), systemImage: "icloud.and.arrow.up")
                                .font(FoliaType.control)
                        }
                        .buttonStyle(FoliaHoverPillButtonStyle(accentColor: appState.theme.accentColor, prominent: true))
                        .disabled(!appState.isCloudConnected || appState.isSyncing)

                        Button {
                            Task { await appState.restoreNewDeviceFromCloud() }
                        } label: {
                            Label(appState.tr("新设备一键恢复", "Restore Library"), systemImage: "icloud.and.arrow.down")
                                .font(FoliaType.control)
                        }
                        .buttonStyle(FoliaHoverPillButtonStyle(accentColor: appState.theme.accentColor))
                        .disabled(!appState.isCloudConnected || appState.isSyncing)
                    }

                    Divider()

                    Toggle(appState.tr("后台定时静默备份", "Scheduled background backup"), isOn: $state.settings.autoBackupEnabled)
                        .toggleStyle(.switch)
                        .onChange(of: appState.settings.autoBackupEnabled) { _, _ in
                            appState.configureAutoBackupTimer()
                        }

                    if appState.settings.autoBackupEnabled {
                        Stepper(
                            appState.tr("每隔 \(appState.settings.autoBackupIntervalMinutes) 分钟",
                                        "Every \(appState.settings.autoBackupIntervalMinutes) minutes"),
                            value: $state.settings.autoBackupIntervalMinutes,
                            in: 15...720,
                            step: 15
                        )
                        .onChange(of: appState.settings.autoBackupIntervalMinutes) { _, _ in
                            appState.configureAutoBackupTimer()
                        }
                    }
                }

                SettingsCard(title: appState.tr("版本回滚", "Version Rollback")) {
                    if appState.remoteSnapshots.isEmpty {
                        HStack {
                            Text(appState.tr("暂无云端快照", "No snapshots loaded"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button {
                                Task { await appState.refreshRemoteSnapshots() }
                            } label: {
                                Text(appState.tr("刷新", "Refresh"))
                                    .font(FoliaType.control)
                            }
                            .buttonStyle(FoliaHoverPillButtonStyle(accentColor: appState.theme.accentColor))
                            .disabled(!appState.isCloudConnected)
                        }
                    } else {
                        ForEach(appState.remoteSnapshots) { snap in
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(snap.name)
                                        .font(.caption.monospaced())
                                    Text("\(snap.createdAt.formatted()) · \(ByteCountFormatter.string(fromByteCount: snap.sizeBytes, countStyle: .file))")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button {
                                    Task { await appState.rollbackToSnapshot(snap) }
                                } label: {
                                    Text(appState.tr("回滚", "Rollback"))
                                        .font(FoliaType.control)
                                }
                                .buttonStyle(FoliaHoverPillButtonStyle(accentColor: appState.theme.accentColor))
                            }
                        }
                    }
                }
            }
            .padding(20)
        }
        .task {
            appState.refreshDetectedCloudDrives()
            if appState.isCloudConnected {
                await appState.refreshRemoteSnapshots()
            }
        }
    }
}

private struct ShortcutsSettingsPane: View {
    @Environment(AppState.self) private var appState

    private var rows: [(key: String, zh: String, en: String)] {
        [
            ("⌘ K", "打开命令面板", "Open Command Palette"),
            ("⇧ ⌘ F", "全局全文检索", "Global Full-Text Search"),
            ("⌘ F", "当前文档内搜索", "Find in Current Document"),
            ("⌘ N", "新建笔记", "New Note"),
            ("⇧ ⌘ N", "新建关联笔记", "New Linked Note"),
            ("⌘ S", "保存当前文档", "Save Document"),
            ("⌘ O", "导入文件", "Import Files"),
            ("⇧ ⌘ O", "导入文件夹", "Import Folder"),
            ("⌘ \\", "切换侧边栏", "Toggle Sidebar"),
            ("⌥ ⌘ I", "切换右侧检查器", "Toggle Inspector"),
            ("⌥ ⌘ S", "切换分屏对照", "Toggle Split View"),
            ("⇧ ⌘ B", "立即云端备份", "Back Up to Cloud"),
            ("⌘ ?", "打开 Folia 帮助", "Open Folia Help"),
        ]
    }

    var body: some View {
        ScrollView {
            SettingsCard(title: appState.tr("键盘快捷键", "Keyboard Shortcuts")) {
                VStack(spacing: 0) {
                    ForEach(Array(rows.enumerated()), id: \.element.key) { idx, row in
                        HStack {
                            Text(appState.isEnglish ? row.en : row.zh)
                                .font(.callout)
                            Spacer()
                            Text(row.key)
                                .font(.caption.monospaced().weight(.semibold))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 5))
                        }
                        .padding(.vertical, 6)
                        if idx < rows.count - 1 {
                            Divider()
                        }
                    }
                }
            }
            .padding(20)
        }
    }
}
