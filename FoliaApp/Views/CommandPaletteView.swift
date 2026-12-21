import FoliaCore
import SwiftUI

struct CommandPaletteView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.openWindow) private var openWindow
    @State private var query = ""
    @State private var selectedIndex = 0
    @FocusState private var isSearchFocused: Bool

    private struct PaletteItem: Identifiable {
        let id: String
        let title: String
        let subtitle: String
        let keywords: String
        let icon: String
        let shortcut: String?
        let action: @MainActor () -> Void
    }

    private var allItems: [PaletteItem] {
        var commands: [PaletteItem] = [
            PaletteItem(
                id: "cmd.newNote",
                title: appState.tr("新建笔记", "New Note"),
                subtitle: "",
                keywords: "new note markdown 新建笔记",
                icon: "square.and.pencil",
                shortcut: "⌘N"
            ) {
                Task { await appState.createNewMarkdownNote() }
            },
            PaletteItem(
                id: "cmd.import",
                title: appState.tr("导入文件", "Import Files"),
                subtitle: "",
                keywords: "import open file 导入文件",
                icon: "doc.badge.plus",
                shortcut: "⌘O"
            ) {
                appState.promptImportFiles()
            },
            PaletteItem(
                id: "cmd.importFolder",
                title: appState.tr("导入文件夹", "Import Folder"),
                subtitle: "",
                keywords: "import folder directory 导入文件夹 分组 目录",
                icon: "folder.badge.plus",
                shortcut: "⇧⌘O"
            ) {
                appState.promptImportFolder()
            },
            PaletteItem(
                id: "cmd.search",
                title: appState.tr("全文检索", "Full-Text Search"),
                subtitle: "",
                keywords: "search fts5 find 全文检索 搜索",
                icon: "magnifyingglass",
                shortcut: "⇧⌘F"
            ) {
                appState.isGlobalSearchPresented = true
            },
            PaletteItem(
                id: "cmd.backup",
                title: appState.tr("立即云端备份", "Back Up Now"),
                subtitle: "",
                keywords: "backup sync cloud drive 云备份 同步",
                icon: "icloud.and.arrow.up",
                shortcut: "⇧⌘B"
            ) {
                Task { await appState.triggerIncrementalBackup() }
            },
            PaletteItem(
                id: "cmd.split",
                title: appState.tr("分屏对照", "Toggle Split View"),
                subtitle: "",
                keywords: "split view side by side 分屏",
                icon: "rectangle.split.2x1",
                shortcut: "⌥⌘S"
            ) {
                appState.isSplitViewEnabled.toggle()
            },
            PaletteItem(
                id: "cmd.lang.toggle",
                title: appState.isEnglish ? "切换为简体中文" : "Switch to English",
                subtitle: "",
                keywords: "language english chinese 语言 中文 英文",
                icon: "globe",
                shortcut: nil
            ) {
                appState.settings.language = appState.isEnglish ? .zhHans : .en
            },
            PaletteItem(
                id: "cmd.help",
                title: appState.tr("Folia 帮助", "Folia Help"),
                subtitle: "",
                keywords: "help guide manual docs 帮助 指南 使用说明",
                icon: "questionmark.circle",
                shortcut: "⌘?"
            ) {
                openWindow(id: "folia-help")
            },
            PaletteItem(
                id: "cmd.about",
                title: appState.tr("关于 Folia", "About Folia"),
                subtitle: "V\(FoliaUpdateService.currentAppVersion) · Apache-2.0",
                keywords: "about version license apache 关于 版本 协议",
                icon: "info.circle",
                shortcut: nil
            ) {
                openWindow(id: "folia-about")
            },
        ]

        // All 10 spectrum colors + Theme Skin toggle searchable in Command Palette
        commands.append(PaletteItem(
            id: "cmd.skin.toggle",
            title: appState.settings.themeSkinEnabled
                ? appState.tr("关闭主题皮肤", "Disable Theme Skin")
                : appState.tr("开启主题皮肤", "Enable Theme Skin"),
            subtitle: "",
            keywords: "theme skin 主题 皮肤 水墨",
            icon: "sparkles.rectangle.stack",
            shortcut: nil
        ) {
            appState.settings.themeSkinEnabled.toggle()
        })

        for mode in AppThemeMode.allCases {
            let zhName = mode.localizedName(english: false)
            let enName = mode.localizedName(english: true)
            commands.append(PaletteItem(
                id: "cmd.color.\(mode.rawValue)",
                title: appState.tr("颜色 · \(zhName)", "Color · \(enName)"),
                subtitle: "",
                keywords: "color theme 颜色 主题 色调 \(zhName) \(enName)",
                icon: "paintpalette",
                shortcut: nil
            ) {
                appState.settings.themeMode = mode
            })
        }

        if let doc = appState.selectedDocument {
            for style in CitationStyle.allCases {
                commands.append(PaletteItem(
                    id: "cmd.cite.\(style.rawValue)",
                    title: appState.tr("复制引用 · \(style.rawValue)", "Copy Citation · \(style.rawValue)"),
                    subtitle: "",
                    keywords: "citation copy bibtex apa ieee gbt 引用 复制 \(style.rawValue)",
                    icon: "quote.opening",
                    shortcut: nil
                ) {
                    appState.copyCitation(for: doc, style: style)
                })
            }
        }

        let docItems: [PaletteItem] = appState.documents.map { doc in
            PaletteItem(
                id: "doc.\(doc.id)",
                title: doc.title,
                subtitle: [doc.firstAuthor, doc.year.map(String.init) ?? "", doc.fileFormat.badgeLabel]
                    .filter { !$0.isEmpty }
                    .joined(separator: " · "),
                keywords: "\(doc.title) \(doc.authors.joined(separator: " ")) \(doc.citeKey)",
                icon: doc.fileFormat.symbolName,
                shortcut: nil
            ) {
                appState.selectDocument(doc)
            }
        }

        let combined = commands + docItems
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return Array(combined.prefix(16)) }
        return combined.filter {
            $0.title.localizedCaseInsensitiveContains(trimmed)
                || $0.subtitle.localizedCaseInsensitiveContains(trimmed)
                || $0.keywords.localizedCaseInsensitiveContains(trimmed)
        }.prefix(18).map { $0 }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "command")
                    .font(.title3)
                    .foregroundStyle(.secondary)
                TextField(
                    appState.tr("搜索命令或文档…", "Search commands or documents…"),
                    text: $query
                )
                .textFieldStyle(.plain)
                .font(.system(size: 16, weight: .regular))
                .focused($isSearchFocused)
                .onSubmit(executeSelected)
                Button {
                    appState.isCommandPalettePresented = false
                } label: {
                    Text("ESC")
                        .font(.caption2.monospaced())
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3.5)
                }
                .buttonStyle(FoliaTactileButtonStyle(pressedScale: 0.92, hoverFill: true, cornerRadius: 5))
                .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 13)

            Divider()

            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(Array(allItems.enumerated()), id: \.element.id) { idx, item in
                        HStack(spacing: 11) {
                            Image(systemName: item.icon)
                                .font(.system(size: 13.5, weight: .medium))
                                .frame(width: 22)
                                .foregroundStyle(idx == selectedIndex ? Color.white : appState.theme.accentColor)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.title)
                                    .font(FoliaType.sidebarItem)
                                    .lineLimit(1)
                                if !item.subtitle.isEmpty {
                                    Text(item.subtitle)
                                        .font(FoliaType.meta)
                                        .foregroundStyle(idx == selectedIndex ? AnyShapeStyle(.white.opacity(0.8)) : AnyShapeStyle(.secondary))
                                        .lineLimit(1)
                                }
                            }
                            Spacer()
                            if let sc = item.shortcut {
                                Text(sc)
                                    .font(.system(size: 11, weight: .medium).monospaced())
                                    .foregroundStyle(idx == selectedIndex ? AnyShapeStyle(.white.opacity(0.88)) : AnyShapeStyle(.tertiary))
                            }
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .background(
                            idx == selectedIndex ? appState.theme.accentColor : Color.clear,
                            in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                        )
                        .foregroundStyle(idx == selectedIndex ? .white : .primary)
                        .contentShape(Rectangle())
                        .onHover { hovering in
                            if hovering { selectedIndex = idx }
                        }
                        .onTapGesture {
                            selectedIndex = idx
                            executeSelected()
                        }
                    }
                }
                .padding(8)
            }
            .frame(maxHeight: 380)
        }
        .frame(width: 600)
        .background {
            let isDark = appState.resolvedColorScheme == .dark
            ZStack {
                RoundedRectangle(cornerRadius: 16, style: .continuous).fill(.ultraThinMaterial)
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(appState.theme.resolvedCardColor(isDark: isDark).opacity(isDark ? 0.56 : 0.65))
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [Color.white.opacity(isDark ? 0.12 : 0.55), Color.clear],
                            startPoint: .top,
                            endPoint: .center
                        )
                    )
            }
        }
        .overlay(
            FoliaGlassSpecularBorder(
                cornerRadius: 16,
                isDark: appState.resolvedColorScheme == .dark,
                isActive: false,
                accentColor: appState.theme.accentColor,
                lineWidth: 1.1
            )
        )
        .shadow(color: .black.opacity(0.28), radius: 28, y: 14)
        .onAppear {
            isSearchFocused = true
            selectedIndex = 0
        }
        .onChange(of: query) { _, _ in selectedIndex = 0 }
        .onKeyPress(.upArrow) {
            if selectedIndex > 0 { selectedIndex -= 1 }
            return .handled
        }
        .onKeyPress(.downArrow) {
            if selectedIndex + 1 < allItems.count { selectedIndex += 1 }
            return .handled
        }
    }

    private func executeSelected() {
        let items = allItems
        guard selectedIndex >= 0, selectedIndex < items.count else { return }
        let chosen = items[selectedIndex]
        appState.isCommandPalettePresented = false
        chosen.action()
    }
}
