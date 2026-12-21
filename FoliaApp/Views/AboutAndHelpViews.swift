import AppKit
import FoliaCore
import SwiftUI

// MARK: - About Folia Window (Version + Clickable Apache-2.0 Full License Only)

struct AboutFoliaView: View {
    @Environment(AppState.self) private var appState
    @State private var showFullLicense = false

    private var versionLabel: String {
        let short = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
        return "V\(short)"
    }

    var body: some View {
        let palette = appState.theme
        let isDark = appState.resolvedColorScheme == .dark

        VStack(spacing: 16) {
            Spacer(minLength: 10)

            Image("FoliaBrandIcon")
                .resizable()
                .interpolation(.high)
                .frame(width: 88, height: 88)
                .shadow(color: .black.opacity(isDark ? 0.36 : 0.14), radius: 10, y: 4)

            VStack(spacing: 6) {
                Text("Folia")
                    .font(.system(size: 24, weight: .bold))
                    .tracking(-0.3)

                Text(versionLabel)
                    .font(.system(size: 13.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 3)
                    .background(Color.primary.opacity(isDark ? 0.10 : 0.06), in: Capsule())
            }

            Button {
                showFullLicense = true
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "doc.text")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(palette.accentColor)
                    Text("Apache-2.0")
                        .font(.system(size: 13, weight: .medium))
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.tertiary)
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
            }
            .buttonStyle(FoliaHoverPillButtonStyle(accentColor: palette.accentColor))
            .help(appState.tr("查看完整 Apache-2.0 协议", "View full Apache-2.0 license"))

            Spacer(minLength: 12)
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 22)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            FoliaThemeSkinBackdrop(
                palette: palette,
                isDark: isDark,
                isEnabled: appState.settings.themeSkinEnabled,
                prominence: .chrome
            )
            .ignoresSafeArea()
        )
        .sheet(isPresented: $showFullLicense) {
            ApacheLicenseSheet(palette: palette, isDark: isDark, isEnglish: appState.isEnglish)
        }
    }
}

private struct ApacheLicenseSheet: View {
    @Environment(\.dismiss) private var dismiss
    let palette: FoliaThemePalette
    let isDark: Bool
    let isEnglish: Bool
    @State private var copied = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                HStack(spacing: 8) {
                    Image(systemName: "doc.plaintext")
                        .foregroundStyle(palette.accentColor)
                    Text("Apache License 2.0")
                        .font(FoliaType.sectionHeading)
                }
                Spacer()
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(FoliaLicenseText.apache20, forType: .string)
                    copied = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                        copied = false
                    }
                } label: {
                    Label(
                        copied
                            ? (isEnglish ? "Copied" : "已复制")
                            : (isEnglish ? "Copy" : "复制"),
                        systemImage: copied ? "checkmark" : "doc.on.doc"
                    )
                    .font(.system(size: 12.5, weight: .medium))
                }
                .buttonStyle(FoliaHoverPillButtonStyle(accentColor: palette.accentColor))

                Button {
                    dismiss()
                } label: {
                    Text(isEnglish ? "Done" : "完成")
                        .font(.system(size: 12.5, weight: .semibold))
                }
                .buttonStyle(FoliaHoverPillButtonStyle(accentColor: palette.accentColor, prominent: true))
                .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 13)
            .background(FoliaLiquidGlassBar(palette: palette, isDark: isDark))

            FoliaHairlineDivider(isDark: isDark)

            ScrollView {
                Text(FoliaLicenseText.apache20)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(.primary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(20)
            }
            .background(palette.resolvedCanvasColor(isDark: isDark))
        }
        .frame(width: 600, height: 520)
    }
}

// MARK: - Bilingual Native Folia Help Window

struct FoliaHelpView: View {
    @Environment(AppState.self) private var appState
    @State private var selectedTopic: HelpTopic = .gettingStarted

    enum HelpTopic: String, CaseIterable, Identifiable {
        case gettingStarted
        case reading
        case notesAndCitations
        case searchAndSync
        case shortcuts

        var id: String { rawValue }

        var icon: String {
            switch self {
            case .gettingStarted: return "sparkles"
            case .reading: return "book.pages"
            case .notesAndCitations: return "square.and.pencil"
            case .searchAndSync: return "magnifyingglass"
            case .shortcuts: return "keyboard"
            }
        }

        func title(english: Bool) -> String {
            switch self {
            case .gettingStarted: return english ? "Getting Started" : "快速上手"
            case .reading: return english ? "Reading & Bookshelf" : "阅读与书架"
            case .notesAndCitations: return english ? "Notes & Citations" : "笔记与引用"
            case .searchAndSync: return english ? "Search & Cloud" : "检索与云备份"
            case .shortcuts: return english ? "Shortcuts" : "快捷键"
            }
        }
    }

    private struct HelpCardItem: Identifiable {
        let id = UUID()
        let icon: String
        let title: String
        let body: String
    }

    var body: some View {
        let palette = appState.theme
        let isDark = appState.resolvedColorScheme == .dark
        let en = appState.isEnglish

        VStack(spacing: 0) {
            // Seamless Liquid Glass Help Header Bar
            HStack(spacing: 10) {
                Image("FoliaBrandIcon")
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 24, height: 24)
                Text(en ? "Folia Help" : "Folia 帮助")
                    .font(FoliaType.sectionHeading)
                Spacer()
                Text("V\(FoliaUpdateService.currentAppVersion)")
                    .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.primary.opacity(isDark ? 0.10 : 0.06), in: Capsule())
            }
            .padding(.leading, 78)
            .padding(.trailing, 18)
            .frame(height: 46)
            .background(
                FoliaLiquidGlassBar(palette: palette, isDark: isDark)
                    .ignoresSafeArea(.all, edges: .top)
            )

            FoliaHairlineDivider(isDark: isDark)

            HStack(spacing: 0) {
                // Left Help Topics Navigation
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(HelpTopic.allCases) { topic in
                        let active = (selectedTopic == topic)
                        Button {
                            selectedTopic = topic
                        } label: {
                            HStack(spacing: 9) {
                                Image(systemName: topic.icon)
                                    .font(.system(size: 13.5, weight: .medium))
                                    .foregroundStyle(active ? palette.accentColor : .secondary)
                                    .frame(width: 18)
                                Text(topic.title(english: en))
                                    .font(.system(size: 13.5, weight: active ? .semibold : .medium))
                                    .foregroundStyle(.primary)
                                Spacer()
                            }
                            .padding(.horizontal, 11)
                            .padding(.vertical, 8.5)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(FoliaHoverRowButtonStyle(cornerRadius: 8, accentColor: palette.accentColor, isSelected: active))
                    }
                    Spacer()
                }
                .padding(12)
                .frame(width: 205)
                .background(palette.resolvedSidebarColor(isDark: isDark).opacity(appState.settings.themeSkinEnabled ? 0.55 : 0.92))

                Rectangle()
                    .fill(Color.primary.opacity(isDark ? 0.11 : 0.08))
                    .frame(width: 0.5)

                // Right Topic Detail Content
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack(spacing: 9) {
                            Image(systemName: selectedTopic.icon)
                                .font(.system(size: 18, weight: .semibold))
                                .foregroundStyle(palette.accentColor)
                            Text(selectedTopic.title(english: en))
                                .font(.system(size: 19, weight: .bold))
                                .tracking(-0.2)
                        }
                        .padding(.bottom, 2)

                        if selectedTopic == .shortcuts {
                            shortcutsCard(palette: palette, isDark: isDark, english: en)
                        } else {
                            ForEach(cards(for: selectedTopic, english: en)) { item in
                                VStack(alignment: .leading, spacing: 7) {
                                    HStack(spacing: 8) {
                                        Image(systemName: item.icon)
                                            .font(.system(size: 14, weight: .semibold))
                                            .foregroundStyle(palette.accentColor)
                                        Text(item.title)
                                            .font(.system(size: 14.5, weight: .semibold))
                                    }
                                    Text(item.body)
                                        .font(.system(size: 13.5))
                                        .foregroundStyle(.secondary)
                                        .lineSpacing(4)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                .padding(15)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(
                                    FoliaGlassCardSurface(
                                        palette: palette,
                                        isDark: isDark,
                                        cornerRadius: 12,
                                        translucentOverSkin: appState.settings.themeSkinEnabled
                                    )
                                )
                            }
                        }
                    }
                    .padding(22)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .background(
                FoliaThemeSkinBackdrop(
                    palette: palette,
                    isDark: isDark,
                    isEnabled: appState.settings.themeSkinEnabled,
                    prominence: .chrome
                )
            )
        }
        .ignoresSafeArea(.container, edges: .top)
    }

    private func cards(for topic: HelpTopic, english: Bool) -> [HelpCardItem] {
        switch topic {
        case .gettingStarted:
            return english ? [
                HelpCardItem(icon: "square.and.arrow.down", title: "Import Files & Folders", body: "Click Import in the toolbar or drag PDF, EPUB, MOBI, Markdown, or TXT files directly into Folia. Importing a folder preserves its subfolder structure as Groups automatically."),
                HelpCardItem(icon: "folder.fill", title: "Groups & Multi-Select Dragging", body: "Hold ⌘ or ⇧ to select multiple documents in the list, then drag them onto any Group in the sidebar. Documents stay stored cleanly under their Group directories without hash-obfuscated filenames."),
                HelpCardItem(icon: "rectangle.split.2x1", title: "Multi-Tab & Split View", body: "Open multiple documents simultaneously as tabs at the top with minimal memory overhead. Right-click a tab or click the Split View toolbar icon to read a paper alongside your notes."),
                HelpCardItem(icon: "trash", title: "Trash & Restore", body: "Deleted items move to Trash first. Select any item in Trash to Put Back to its original group and file location, or permanently remove it."),
            ] : [
                HelpCardItem(icon: "square.and.arrow.down", title: "导入文件与文件夹", body: "点击顶部导入按钮或直接将 PDF、EPUB、MOBI、Markdown、TXT 拖入窗口即可入库；导入文件夹时会自动按子目录结构建立分组。"),
                HelpCardItem(icon: "folder.fill", title: "分组与批量拖拽", body: "在文档列表中按住 ⌘ 或 ⇧ 多选文献，直接拖拽到左侧任意分组即可批量归类。本地文件库直接按分组目录明文组织，无需哈希乱码。"),
                HelpCardItem(icon: "rectangle.split.2x1", title: "多标签页与分屏对照", body: "支持同时打开多篇文档标签页并保持低内存占用；右键标签页或点击工具栏分屏按钮，即可左右对照阅读文献与撰写笔记。"),
                HelpCardItem(icon: "trash", title: "废纸篓与放回原位", body: "删除的文档会先移入废纸篓；在废纸篓中可随时一键「放回原位置」恢复分组与文件，或确认永久清空。"),
            ]

        case .reading:
            return english ? [
                HelpCardItem(icon: "highlighter", title: "PDF Annotations & Excerpts", body: "Select text in any PDF to highlight or underline with customizable colors, or enable Excerpt mode to capture rectangular regions. Deleting an annotation from the Inspector or PDF removes both automatically."),
                HelpCardItem(icon: "book.pages", title: "EPUB & MOBI Physical Page Curl", body: "Swipe with two fingers on the trackpad or drag from a corner to peel pages realistically, or switch to Continuous Scroll mode for seamless vertical reading. Adjust font size, line height, and paper tone in the Aa menu."),
                HelpCardItem(icon: "books.vertical.fill", title: "Bookshelf Gallery", body: "Open Gallery in Smart Views to browse all e-books on visual shelves grouped intelligently by category, group, or author. Hover any cover to preview its synopsis, and click to start reading."),
                HelpCardItem(icon: "paintpalette", title: "Color Spectrum & Theme Skins", body: "Pick any of 13 spectral colors in the palette popover or Settings. Keep Theme OFF for crisp solid surfaces, or switch Theme ON to reveal bespoke artwork matching each color while keeping active reading pages pure."),
            ] : [
                HelpCardItem(icon: "highlighter", title: "PDF 高亮、下划线与区域摘录", body: "在 PDF 中选中文字即可添加多色高亮或下划线，也可切换区域摘录框选公式与图表。在右侧检查器或页面中删除批注时，高亮与下划线会同步清除。"),
                HelpCardItem(icon: "book.pages", title: "EPUB / MOBI 仿真翻页与滚动阅读", body: "双指轻滑或拖动页角即可体验真实书籍翻页效果，也可切换为连续滚动模式。点击右上角 Aa 可随时调整纸张色调、字号、行距与单双页版面。"),
                HelpCardItem(icon: "books.vertical.fill", title: "智能书架视图", body: "在左侧智能视图点击「书架」，自动汇总所有电子书并识别封面与简介，支持按智能分类、分组或作者陈列。光标悬停封面预览简介，点击即刻阅读。"),
                HelpCardItem(icon: "paintpalette", title: "13 色色谱与主题皮肤", body: "在顶部调色板或设置中任选 13 种光谱颜色。主题默认关闭呈纯色界面；开启主题后将为非文档预览区呈现各色系专属艺术皮肤，同时保持阅读纸面纯净无干扰。"),
            ]

        case .notesAndCitations:
            return english ? [
                HelpCardItem(icon: "doc.plaintext", title: "Edit, Split & Preview Modes", body: "Markdown notes open in fast Edit mode by default and support Split (synchronized scrolling between editor and preview) and Preview modes with full KaTeX/GFM styling."),
                HelpCardItem(icon: "at", title: "Editable Literature Citations & Backlinks", body: "Type @ or click Cite in a Markdown note to insert an inline link to any document in the current group or library. Customize the visible citation label without breaking the underlying document link, and inspect backlinks in the Links tab."),
                HelpCardItem(icon: "quote.opening", title: "Metadata Fetch & Citation Export", body: "Click Fetch in the Inspector to retrieve DOI, arXiv, venue, year, and abstract metadata automatically, Save & Rename to format physical filenames, or copy BibTeX, APA, IEEE, and GB/T 7714 citations in one click."),
            ] : [
                HelpCardItem(icon: "doc.plaintext", title: "编辑、对照与预览三模式", body: "Markdown 笔记默认以轻量编辑模式打开，可一键切换分屏对照（编辑与渲染双向同步滚动）或纯预览模式，支持常见学术排版与代码高亮。"),
                HelpCardItem(icon: "at", title: "可编辑文献引用与双向反链", body: "在笔记中输入 @ 或点击插入引用，可检索当前分组或全部文献并插入链接；插入后的显示文本可自由编辑而不破坏跳转链接，右侧「关联」栏自动聚合双向引用。"),
                HelpCardItem(icon: "quote.opening", title: "元数据自动抓取与引用复制", body: "在右侧检查器点击「自动抓取」补全 DOI/arXiv/期刊与摘要，点击「保存并重命名」按模板同步物理文件名，并支持 BibTeX、APA、IEEE、GB/T 7714 一键复制。"),
            ]

        case .searchAndSync:
            return english ? [
                HelpCardItem(icon: "magnifyingglass", title: "Instant Full-Text Search (⇧⌘F)", body: "Powered by SQLite FTS5 with CJK tokenization, global search locates matches across PDF full text, e-books, Markdown notes, metadata, and annotations in milliseconds."),
                HelpCardItem(icon: "command", title: "Command Palette (⌘K)", body: "Press ⌘K anywhere to jump to any document, run actions, copy citations, toggle theme skins, or switch colors and language purely from the keyboard."),
                HelpCardItem(icon: "icloud.and.arrow.up", title: "Zero-Config Cloud Folder Backup", body: "In Settings → Cloud Backup, select any detected cloud drive (iCloud Drive, Google Drive, OneDrive, Dropbox) or custom folder. Folia performs incremental SHA-256 backups with zero API keys or hardcoded accounts."),
            ] : [
                HelpCardItem(icon: "magnifyingglass", title: "毫秒级全文检索（⇧⌘F）", body: "基于 SQLite FTS5 与中文分词索引，支持跨 PDF 正文、电子书、Markdown 笔记、元数据与批注的即时全文检索。"),
                HelpCardItem(icon: "command", title: "全局命令面板（⌘K）", body: "随时按下 ⌘K 打开命令面板，快速跳转任意文档、复制引用格式、开关主题皮肤或切换色系与中英文界面。"),
                HelpCardItem(icon: "icloud.and.arrow.up", title: "零配置本地云盘增量备份", body: "在「设置 → 云备份」中自动识别 iCloud Drive、Google Drive、OneDrive 等本地同步盘目录或手动指定路径，基于 SHA-256 增量备份，无需配置凭证或内置个人账号。"),
            ]

        case .shortcuts:
            return []
        }
    }

    @ViewBuilder
    private func shortcutsCard(palette: FoliaThemePalette, isDark: Bool, english: Bool) -> some View {
        let rows: [(key: String, zh: String, en: String)] = [
            ("⌘O", "导入文件", "Import Files"),
            ("⇧⌘O", "导入文件夹", "Import Folder"),
            ("⌘N", "新建 Markdown 笔记", "New Markdown Note"),
            ("⇧⌘N", "新建关联笔记", "New Linked Note"),
            ("⌘S", "保存当前文档", "Save Active Document"),
            ("⌫ / Delete", "删除选中文档、分组或批注", "Delete Selected Item(s)"),
            ("⇧⌘F", "全局全文检索", "Global Full-Text Search"),
            ("⌘K", "命令面板", "Command Palette"),
            ("⌘\\", "切换侧边栏", "Toggle Sidebar"),
            ("⌥⌘S", "切换分屏对照", "Toggle Split View"),
            ("⌥⌘I", "切换检查器", "Toggle Inspector"),
            ("⇧⌘B", "立即云端增量备份", "Back Up to Cloud Now"),
            ("⌘,", "打开设置", "Open Settings"),
            ("⌘?", "打开 Folia 帮助", "Open Folia Help"),
        ]

        VStack(spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.offset) { idx, row in
                HStack {
                    Text(english ? row.en : row.zh)
                        .font(.system(size: 13.5))
                    Spacer()
                    Text(row.key)
                        .font(.system(size: 12, weight: .semibold).monospaced())
                        .foregroundStyle(palette.accentColor)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 3.5)
                        .background(palette.accentColor.opacity(isDark ? 0.16 : 0.10), in: RoundedRectangle(cornerRadius: 6))
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                if idx < rows.count - 1 {
                    FoliaHairlineDivider(isDark: isDark)
                }
            }
        }
        .background(
            FoliaGlassCardSurface(
                palette: palette,
                isDark: isDark,
                cornerRadius: 12,
                translucentOverSkin: appState.settings.themeSkinEnabled
            )
        )
    }
}

// MARK: - Complete Apache License 2.0 Text

enum FoliaLicenseText {
    static let apache20: String = """
                                     Apache License
                               Version 2.0, January 2004
                            http://www.apache.org/licenses/

       TERMS AND CONDITIONS FOR USE, REPRODUCTION, AND DISTRIBUTION

       1. Definitions.

          "License" shall mean the terms and conditions for use, reproduction,
          and distribution as defined by Sections 1 through 9 of this document.

          "Licensor" shall mean the copyright owner or entity authorized by
          the copyright owner that is granting the License.

          "Legal Entity" shall mean the union of the acting entity and all
          other entities that control, are controlled by, or are under common
          control with that entity. For the purposes of this definition,
          "control" means (i) the power, direct or indirect, to cause the
          direction or management of such entity, whether by contract or
          otherwise, or (ii) ownership of fifty percent (50%) or more of the
          outstanding shares, or (iii) beneficial ownership of such entity.

          "You" (or "Your") shall mean an individual or Legal Entity
          exercising permissions granted by this License.

          "Source" form shall mean the preferred form for making modifications,
          including but not limited to software source code, documentation
          source, and configuration files.

          "Object" form shall mean any form resulting from mechanical
          transformation or translation of a Source form, including but
          not limited to compiled object code, generated documentation,
          and conversions to other media types.

          "Work" shall mean the work of authorship, whether in Source or
          Object form, made available under the License, as indicated by a
          copyright notice that is included in or attached to the work
          (an example is provided in the Appendix below).

          "Derivative Works" shall mean any work, whether in Source or Object
          form, that is based on (or derived from) the Work and for which the
          editorial revisions, annotations, elaborations, or other modifications
          represent, as a whole, an original work of authorship. For the purposes
          of this License, Derivative Works shall not include works that remain
          separable from, or merely link (or bind) to the interfaces of,
          the Work and Derivative Works thereof.

          "Contribution" shall mean any work of authorship, including
          the original version of the Work and any modifications or additions
          to that Work or Derivative Works thereof, that is intentionally
          submitted to Licensor for inclusion in the Work by the copyright owner
          or by an individual or Legal Entity authorized to submit on behalf of
          the copyright owner. For the purposes of this definition, "submitted"
          means any form of electronic, verbal, or written communication sent
          to the Licensor or its representatives, including but not limited to
          communication on electronic mailing lists, source code control systems,
          and issue tracking systems that are managed by the Licensor for the
          purpose of discussing and improving the Work, but excluding
          communication that is conspicuously marked or otherwise designated in
          writing by the copyright owner as "Not a Contribution."

          "Contributor" shall mean Licensor and any individual or Legal Entity
          on behalf of whom a Contribution has been received by Licensor and
          subsequently incorporated within the Work.

       2. Grant of Copyright License. Subject to the terms and conditions of
          this License, each Contributor hereby grants to You a perpetual,
          worldwide, non-exclusive, no-charge, royalty-free, irrevocable
          copyright license to reproduce, prepare Derivative Works of,
          publicly display, publicly perform, sublicense, and distribute the
          Work and such Derivative Works in Source or Object form.

       3. Grant of Patent License. Subject to the terms and conditions of
          this License, each Contributor hereby grants to You a perpetual,
          worldwide, non-exclusive, no-charge, royalty-free, irrevocable
          (except as stated in this section) patent license to make, have made,
          use, offer to sell, sell, import, and otherwise transfer the Work,
          where such license applies only to those patent claims licensable
          by such Contributor that are necessarily infringed by their
          Contribution(s) alone or by combination of their Contribution(s)
          with the Work to which such Contribution(s) was submitted. If You
          institute patent litigation against any entity (including a
          cross-claim or counterclaim in a lawsuit) alleging that the Work
          or a Contribution incorporated within the Work constitutes direct
          or contributory patent infringement, then any patent licenses
          granted to You under this License for that Work shall terminate
          as of the date such litigation is filed.

       4. Redistribution. You may reproduce and distribute copies of the
          Work or Derivative Works thereof in any medium, with or without
          modifications, and in Source or Object form, provided that You
          meet the following conditions:

          (a) You must give any other recipients of the Work or
              Derivative Works a copy of this License; and

          (b) You must cause any modified files to carry prominent notices
              stating that You changed the files; and

          (c) You must retain, in the Source form of any Derivative Works
              that You distribute, all copyright notices, patent notices,
              trademark notices, and attribution notices from the Source
              form of the Work, excluding those notices that do not pertain
              to any part of the Work; and

          (d) If the Work includes a "NOTICE" text file as part of its
              distribution, then any Derivative Works that You distribute must
              include a readable copy of the attribution notices contained
              within such NOTICE file, excluding those notices that do not
              pertain to any part of the Work, in at least one of the following
              places: within a NOTICE text file distributed as part of the
              Work; within the Source form or documentation, if provided along
              with the Work; or, within the display generated by the
              Derivative Works, if and wherever such third-party notices
              normally appear. The contents of the NOTICE file are for
              informational purposes only and do not modify the License. You
              may add Your own attribution notices within Derivative Works
              that You distribute, alongside or as an addendum to the NOTICE
              file, provided that such additional notices cannot be construed
              as modifying the License.

          You may add Your own copyright notice to Your modifications and
          may provide additional or different license terms and conditions
          for use, reproduction, or distribution of Your modifications, or
          for any such Derivative Works as a whole, provided Your use,
          reproduction, and distribution of the Work otherwise complies with
          the conditions stated in this License.

       5. Submission of Contributions. Unless You explicitly state otherwise,
          any Contribution intentionally submitted for inclusion in the Work
          by You to the Licensor shall be under the terms and conditions of
          this License, without any additional terms or conditions.
          Notwithstanding the above, nothing herein shall supersede or modify
          the terms of any separate license agreement you may have executed
          with Licensor regarding such Contributions.

       6. Trademarks. This License does not grant permission to use the trade
          names, trademarks, service marks, or product names of the Licensor,
          except as required for reasonable and customary use in describing the
          origin of the Work and reproducing the content of the NOTICE file.

       7. Disclaimer of Warranty. Unless required by applicable law or
          agreed to in writing, Licensor provides the Work (and each
          Contributor provides its Contributions) on an "AS IS" BASIS,
          WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or
          implied, including, without limitation, any warranties or conditions
          of TITLE, NON-INFRINGEMENT, MERCHANTABILITY, or FITNESS FOR A
          PARTICULAR PURPOSE. You are solely responsible for determining the
          appropriateness of using or redistributing the Work and assume any
          risks associated with Your exercise of permissions under this License.

       8. Limitation of Liability. In no event and under no legal theory,
          whether in tort (including negligence), contract, or otherwise,
          unless required by applicable law (such as deliberate and grossly
          negligent acts) or agreed to in writing, shall any Contributor be
          liable to You for damages, including any direct, indirect, special,
          incidental, or consequential damages of any character arising as a
          result of this License or out of the use or inability to use the
          Work (including but not limited to damages for loss of goodwill,
          work stoppage, computer failure or malfunction, or any and all
          other commercial damages or losses), even if such Contributor
          has been advised of the possibility of such damages.

       9. Accepting Warranty or Additional Liability. While redistributing
          the Work or Derivative Works thereof, You may accept support,
          warranty, or additional liability obligations and/or rights consistent
          with this License. However, in accepting such obligations, You may
          act only on Your own behalf and on Your own sole responsibility, not
          on behalf of any other Contributor, and only if You agree to indemnify,
          defend, and hold each Contributor harmless for any liability
          incurred by, or claims asserted against, such Contributor by reason
          of your accepting any such warranty or additional liability.

       END OF TERMS AND CONDITIONS

       Copyright 2026 Folia Contributors

       Licensed under the Apache License, Version 2.0 (the "License");
       you may not use this file except in compliance with the License.
       You may obtain a copy of the License at

           http://www.apache.org/licenses/LICENSE-2.0

       Unless required by applicable law or agreed to in writing, software
       distributed under the License is distributed on an "AS IS" BASIS,
       WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
       See the License for the specific language governing permissions and
       limitations under the License.
    """
}
