import AppKit
import FoliaCore
import SwiftUI
import UniformTypeIdentifiers

struct DocumentListView: View {
    @Environment(AppState.self) private var appState
    @State private var isDropTargeted = false
    @State private var renamingDoc: Document?
    @State private var showEmptyTrashAlert = false

    var body: some View {
        @Bindable var state = appState
        let palette = appState.theme
        let isDark = appState.resolvedColorScheme == .dark

        VStack(spacing: 0) {
            HStack(spacing: 8) {
                HStack(spacing: 7) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(.secondary)
                    TextField(appState.tr("筛选…", "Filter…"), text: $state.listFilterText)
                        .textFieldStyle(.plain)
                        .font(FoliaType.body)
                    if !appState.listFilterText.isEmpty {
                        Button {
                            appState.listFilterText = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(FoliaHoverIconButtonStyle(accentColor: palette.accentColor, size: 20, cornerRadius: 10))
                    }
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 7.5)
                .background(
                    FoliaGlassPillSurface(
                        palette: palette,
                        isDark: isDark,
                        isActive: false,
                        isHovered: true,
                        cornerRadius: 10
                    )
                )

                Menu {
                    Picker(appState.tr("排序", "Sort"), selection: $state.sortOption) {
                        ForEach(DocumentSortOption.allCases) { opt in
                            Text(opt.localizedTitle(english: appState.isEnglish)).tag(opt)
                        }
                    }
                } label: {
                    Image(systemName: "arrow.up.arrow.down")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 31, height: 31)
                        .background(
                            FoliaGlassPillSurface(
                                palette: palette,
                                isDark: isDark,
                                isActive: false,
                                isHovered: false,
                                cornerRadius: 9
                            )
                        )
                }
                .menuStyle(.borderlessButton)
                .frame(width: 31, height: 31)
                .help(appState.tr("排序", "Sort"))
            }
            .padding(.horizontal, 12)
            .frame(height: 48)
            .background(FoliaUnifiedHeaderBar(palette: palette, isDark: isDark, skinEnabled: appState.settings.themeSkinEnabled))

            // Trash header bar when viewing Trash
            if appState.isViewingTrash {
                FoliaHairlineDivider(isDark: isDark)
                HStack(spacing: 8) {
                    Image(systemName: "trash")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(appState.tr("废纸篓 · \(appState.documents.count)", "Trash · \(appState.documents.count)"))
                        .font(FoliaType.control.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Spacer()
                    if !appState.documents.isEmpty {
                        Button(appState.tr("全部放回", "Restore All")) {
                            let allIDs = appState.documents.map(\.id)
                            Task { await appState.restoreDocumentsFromTrash(allIDs) }
                        }
                        .controlSize(.small)
                        .buttonStyle(.bordered)

                        Button(appState.tr("清空", "Empty"), role: .destructive) {
                            showEmptyTrashAlert = true
                        }
                        .controlSize(.small)
                        .buttonStyle(.bordered)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(palette.resolvedSidebarColor(isDark: isDark).opacity(0.6))
            } else if appState.selectedDocumentIDs.count > 1 {
                // Multi-select batch action bar (⌘+Click / ⇧+Click)
                FoliaHairlineDivider(isDark: isDark)
                HStack(spacing: 8) {
                    Text(appState.tr("已选 \(appState.selectedDocumentIDs.count)", "\(appState.selectedDocumentIDs.count) Selected"))
                        .font(FoliaType.control.monospacedDigit())
                        .foregroundStyle(appState.theme.accentColor)
                    Spacer()
                    if !appState.collections.isEmpty {
                        Menu {
                            ForEach(appState.collections) { col in
                                Button(col.name) {
                                    let ids = Array(appState.selectedDocumentIDs)
                                    Task {
                                        for id in ids {
                                            await appState.addDocument(id, toCollection: col.id)
                                        }
                                        appState.showToast(
                                            appState.tr("已将 \(ids.count) 篇文献加入分组「\(col.name)」", "Added \(ids.count) documents to \"\(col.name)\"")
                                        )
                                    }
                                }
                            }
                        } label: {
                            Label(appState.tr("归入分组", "Group"), systemImage: "folder.badge.plus")
                                .font(.caption2)
                        }
                        .menuStyle(.borderlessButton)
                    }
                    Button {
                        let ids = Array(appState.selectedDocumentIDs)
                        Task { await appState.moveDocumentsToTrash(ids) }
                    } label: {
                        Image(systemName: "trash")
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                    .buttonStyle(FoliaHoverIconButtonStyle(accentColor: .red, size: 24, cornerRadius: 6))
                    .help(appState.tr("移至废纸篓", "Move to Trash"))

                    Button {
                        if let active = appState.selectedDocumentID {
                            appState.selectedDocumentIDs = [active]
                        } else {
                            appState.selectedDocumentIDs = []
                        }
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(FoliaHoverIconButtonStyle(accentColor: palette.accentColor, size: 24, cornerRadius: 6))
                    .help(appState.tr("取消多选", "Clear Selection"))
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(appState.theme.accentColor.opacity(0.10))
            }

            FoliaHairlineDivider(isDark: isDark)

            if appState.filteredDocuments.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: appState.isViewingTrash ? "trash" : "doc.text")
                        .font(.system(size: 32, weight: .ultraLight))
                        .foregroundStyle(.tertiary)
                    Text(emptyStateText)
                        .font(FoliaType.control)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ZStack(alignment: .top) {
                    ScrollView {
                        LazyVStack(spacing: 10) {
                            ForEach(appState.filteredDocuments) { doc in
                                let isSelected = appState.selectedDocumentIDs.contains(doc.id) || appState.selectedDocumentID == doc.id
                                let dragIDs: [String] = (isSelected && appState.selectedDocumentIDs.count > 1)
                                    ? Array(appState.selectedDocumentIDs)
                                    : [doc.id]

                                DocumentCardRow(
                                    doc: doc,
                                    groups: appState.documentCollectionsMap[doc.id] ?? [],
                                    isSelected: isSelected,
                                    isTrashView: appState.isViewingTrash,
                                    isEnglish: appState.isEnglish,
                                    palette: palette,
                                    isDark: isDark,
                                    skinEnabled: appState.settings.themeSkinEnabled,
                                    dragIDs: dragIDs,
                                    onSelect: {
                                        let mods = NSEvent.modifierFlags
                                        appState.handleDocumentClick(
                                            doc,
                                            isCommandPressed: mods.contains(.command),
                                            isShiftPressed: mods.contains(.shift)
                                        )
                                    },
                                    onToggleStar: {
                                        Task { await appState.toggleStar(doc) }
                                    },
                                    onRestoreFromTrash: {
                                        Task { await appState.restoreDocumentsFromTrash([doc.id]) }
                                    }
                                )
                                .contextMenu {
                                    if appState.isViewingTrash {
                                        trashContextMenu(for: doc)
                                    } else {
                                        documentContextMenu(for: doc)
                                    }
                                }
                            }
                        }
                        .padding(.horizontal, 12)
                        .padding(.top, 11)
                        .padding(.bottom, 16)
                    }

                    if !appState.settings.themeSkinEnabled {
                        // Soft scroll-edge transition right under sticky header (Apple Design §12)
                        FoliaScrollEdgeFade(baseColor: palette.resolvedListWellColor(isDark: isDark), height: 10)
                    }
                }
            }
        }
        .background(
            FoliaWindowAlignedSkinBackdrop(
                palette: palette,
                isDark: isDark,
                isEnabled: appState.settings.themeSkinEnabled,
                prominence: .chrome
            )
            .ignoresSafeArea()
        )
        .overlay {
            if isDropTargeted && !appState.isViewingTrash {
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(appState.theme.accentColor, style: StrokeStyle(lineWidth: 2, dash: [6]))
                    .background(appState.theme.accentColor.opacity(0.06))
                    .padding(6)
                    .allowsHitTesting(false)
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            guard !appState.isViewingTrash else { return false }
            return appState.handleFileDrop(providers)
        }
        .sheet(item: $renamingDoc) { targetDoc in
            RenameDocumentSheet(document: targetDoc, isEnglish: appState.isEnglish) { newTitle in
                Task { await appState.renameDocument(targetDoc, newTitle: newTitle) }
            }
        }
        .alert(
            appState.tr("清空废纸篓？", "Empty Trash?"),
            isPresented: $showEmptyTrashAlert
        ) {
            Button(appState.tr("取消", "Cancel"), role: .cancel) {}
            Button(appState.tr("永久清空", "Empty Trash"), role: .destructive) {
                Task { await appState.emptyTrash() }
            }
        } message: {
            Text(appState.tr(
                "废纸篓中的 \(appState.documents.count) 篇文档将从 Folia 中永久移除，原文件会移至系统废纸篓。",
                "\(appState.documents.count) document(s) will be permanently removed from Folia."
            ))
        }
    }

    private var emptyStateText: String {
        if appState.isViewingTrash {
            return appState.tr("废纸篓为空", "Empty")
        }
        return appState.documents.isEmpty
            ? appState.tr("暂无文档", "No Documents")
            : appState.tr("无匹配结果", "No Matches")
    }

    @ViewBuilder
    private func trashContextMenu(for doc: Document) -> some View {
        let targetIDs = (appState.selectedDocumentIDs.contains(doc.id) && appState.selectedDocumentIDs.count > 1)
            ? Array(appState.selectedDocumentIDs)
            : [doc.id]

        Button {
            Task { await appState.restoreDocumentsFromTrash(targetIDs) }
        } label: {
            Label(
                targetIDs.count > 1
                    ? appState.tr("将已选 \(targetIDs.count) 篇放回原位置", "Put Back \(targetIDs.count) Items")
                    : appState.tr("放回原位置", "Put Back"),
                systemImage: "arrow.uturn.backward"
            )
        }

        Divider()

        Button(role: .destructive) {
            Task { await appState.permanentlyDeleteDocuments(targetIDs) }
        } label: {
            Label(
                targetIDs.count > 1
                    ? appState.tr("永久删除已选 \(targetIDs.count) 篇", "Delete \(targetIDs.count) Permanently")
                    : appState.tr("永久删除", "Delete Permanently"),
                systemImage: "trash.slash"
            )
        }
    }

    @ViewBuilder
    private func documentContextMenu(for doc: Document) -> some View {
        let targetIDs = (appState.selectedDocumentIDs.contains(doc.id) && appState.selectedDocumentIDs.count > 1)
            ? Array(appState.selectedDocumentIDs)
            : [doc.id]

        if targetIDs.count > 1 {
            if !appState.collections.isEmpty {
                Menu {
                    ForEach(appState.collections) { col in
                        Button(col.name) {
                            Task {
                                for id in targetIDs {
                                    await appState.addDocument(id, toCollection: col.id)
                                }
                                appState.showToast(
                                    appState.tr("已将 \(targetIDs.count) 篇文献加入分组「\(col.name)」", "Added \(targetIDs.count) documents to \"\(col.name)\"")
                                )
                            }
                        }
                    }
                } label: {
                    Label(appState.tr("将已选 \(targetIDs.count) 篇添加到分组", "Add \(targetIDs.count) to Group"), systemImage: "folder.badge.plus")
                }
            }

            Divider()

            Button(role: .destructive) {
                Task { await appState.moveDocumentsToTrash(targetIDs) }
            } label: {
                Label(appState.tr("将已选 \(targetIDs.count) 篇移至废纸篓", "Move \(targetIDs.count) to Trash"), systemImage: "trash")
            }
        } else {
            Button {
                appState.openInSplitView(doc)
            } label: {
                Label(appState.tr("在分屏中打开", "Open in Split View"), systemImage: "rectangle.split.2x1")
            }

            Button {
                Task { await appState.createNewMarkdownNote(linkedTo: doc) }
            } label: {
                Label(appState.tr("新建关联笔记", "New Linked Note"), systemImage: "square.and.pencil")
            }

            Button {
                renamingDoc = doc
            } label: {
                Label(appState.tr("重命名…", "Rename…"), systemImage: "pencil")
            }

            Divider()

            Menu {
                ForEach(CitationStyle.allCases) { style in
                    Button(style.rawValue) {
                        appState.copyCitation(for: doc, style: style)
                    }
                }
            } label: {
                Label(appState.tr("复制引用格式", "Copy Citation"), systemImage: "quote.opening")
            }

            if !appState.collections.isEmpty {
                Menu {
                    ForEach(appState.collections) { col in
                        Button(col.name) {
                            Task { await appState.addDocument(doc.id, toCollection: col.id) }
                        }
                    }
                } label: {
                    Label(appState.tr("添加到分组", "Add to Group"), systemImage: "folder.badge.plus")
                }
            }

            Divider()

            Button {
                Task { await appState.toggleStar(doc) }
            } label: {
                Label(
                    doc.isStarred ? appState.tr("取消星标", "Remove Star") : appState.tr("加星标", "Star"),
                    systemImage: doc.isStarred ? "star.slash" : "star"
                )
            }

            Button {
                Task { await appState.enrichMetadataNow(for: doc) }
            } label: {
                Label(appState.tr("自动抓取元数据", "Fetch Metadata"), systemImage: "wand.and.stars")
            }

            if doc.isCloudOnly {
                Button {
                    Task { await appState.downloadOnDemandAndOpen(doc) }
                } label: {
                    Label(appState.tr("从云端下载到本地", "Download from Cloud"), systemImage: "icloud.and.arrow.down")
                }
            } else {
                Button {
                    appState.revealInFinder(doc)
                } label: {
                    Label(appState.tr("在 Finder 中显示", "Reveal in Finder"), systemImage: "folder")
                }
            }

            Divider()

            Button(role: .destructive) {
                Task { await appState.moveDocumentsToTrash([doc.id]) }
            } label: {
                Label(appState.tr("移至废纸篓", "Move to Trash"), systemImage: "trash")
            }
        }
    }
}

// MARK: - Rename Document Sheet

private struct RenameDocumentSheet: View {
    @Environment(\.dismiss) private var dismiss
    let document: Document
    let isEnglish: Bool
    let onRename: (String) -> Void

    @State private var draftTitle: String = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(isEnglish ? "Rename Document" : "重命名文档")
                .font(.headline)

            TextField(isEnglish ? "Document title" : "输入新文档名称", text: $draftTitle)
                .textFieldStyle(.roundedBorder)
                .focused($isFocused)
                .onSubmit(commit)

            HStack {
                Spacer()
                Button(isEnglish ? "Cancel" : "取消") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(isEnglish ? "Rename" : "重命名", action: commit)
                    .buttonStyle(.borderedProminent)
                    .disabled(draftTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 400)
        .onAppear {
            draftTitle = document.title
            isFocused = true
        }
    }

    private func commit() {
        let trimmed = draftTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        onRename(trimmed)
        dismiss()
    }
}

// MARK: - Elevated Liquid Glass Document Card (100% Full-Surface Hit Area, Zero Click Swallowing)

private struct DocumentCardRow: View {
    let doc: Document
    let groups: [CollectionItem]
    let isSelected: Bool
    let isTrashView: Bool
    let isEnglish: Bool
    let palette: FoliaThemePalette
    let isDark: Bool
    let skinEnabled: Bool
    let dragIDs: [String]
    let onSelect: () -> Void
    let onToggleStar: () -> Void
    let onRestoreFromTrash: () -> Void

    @State private var isHovered = false
    @State private var isStarHovered = false

    private var accentColor: Color { palette.accentColor }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            // Entire card surface is a single zero-shift responsive click target
            Button(action: onSelect) {
                HStack(alignment: .top, spacing: 10) {
                    Capsule()
                        .fill(isSelected ? accentColor : Color.clear)
                        .frame(width: 3.5)
                        .padding(.vertical, 2)

                    VStack(alignment: .leading, spacing: 8) {
                        // Optical-tracked card title (Apple Design §15)
                        Text(doc.title)
                            .font(FoliaType.cardTitle)
                            .tracking(-0.15)
                            .foregroundStyle(.primary)
                            .lineSpacing(2.5)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.trailing, 32)

                        // Author · Year · Venue + Format Badge
                        HStack(alignment: .center, spacing: 6) {
                            HStack(spacing: 5) {
                                if !doc.authors.isEmpty {
                                    Text(doc.authors.prefix(2).joined(separator: ", "))
                                        .lineLimit(1)
                                }
                                if let year = doc.year {
                                    if !doc.authors.isEmpty {
                                        Text("·").foregroundStyle(.quaternary)
                                    }
                                    Text(String(year))
                                        .monospacedDigit()
                                }
                                if let venue = doc.venue, !venue.isEmpty {
                                    Text("· \(venue)")
                                        .lineLimit(1)
                                }
                            }
                            .font(FoliaType.meta)
                            .foregroundStyle(.secondary)

                            Spacer(minLength: 6)

                            if doc.isCloudOnly {
                                Image(systemName: "icloud.and.arrow.down")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(palette.secondaryAccentColor)
                            }
                            FormatBadge(format: doc.fileFormat)
                        }

                        // Unified Group Color Pills
                        if !groups.isEmpty {
                            HStack(spacing: 6) {
                                ForEach(groups.prefix(3)) { g in
                                    HStack(spacing: 4.5) {
                                        Circle()
                                            .fill(Color(hex: g.colorHex))
                                            .frame(width: 6.5, height: 6.5)
                                        Text(g.name)
                                            .font(.system(size: 11, weight: .medium))
                                            .lineLimit(1)
                                    }
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(Color(hex: g.colorHex).opacity(isDark ? 0.22 : 0.13), in: Capsule())
                                }
                                if groups.count > 3 {
                                    Text("+\(groups.count - 3)")
                                        .font(FoliaType.badge)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.leading, 9)
                .padding(.trailing, 13)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
            }
            .buttonStyle(FoliaCardPressButtonStyle())

            // Top-right action button (Star toggle or Put Back from Trash)
            Group {
                if isTrashView {
                    Button(action: onRestoreFromTrash) {
                        Image(systemName: "arrow.uturn.backward")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(accentColor)
                    }
                    .buttonStyle(FoliaHoverIconButtonStyle(isActive: true, accentColor: accentColor, size: 28, cornerRadius: 7))
                    .help(isEnglish ? "Put Back to Original Location" : "放回原位置")
                } else {
                    Button(action: onToggleStar) {
                        Image(systemName: doc.isStarred ? "star.fill" : "star")
                            .font(.system(size: 13.5, weight: .medium))
                            .foregroundStyle(
                                doc.isStarred
                                    ? Color(hex: "#F5A623")
                                    : Color.secondary.opacity(isStarHovered ? 0.95 : (isHovered || isSelected ? 0.65 : 0.30))
                            )
                    }
                    .buttonStyle(FoliaHoverIconButtonStyle(accentColor: Color(hex: "#F5A623"), size: 28, cornerRadius: 7))
                    .onHover { isStarHovered = $0 }
                    .help(
                        doc.isStarred
                            ? (isEnglish ? "Remove Star" : "取消星标")
                            : (isEnglish ? "Add Star" : "添加星标")
                    )
                }
            }
            .padding(.top, 7)
            .padding(.trailing, 7)
        }
        .background(
            FoliaGlassCardSurface(
                palette: palette,
                isDark: isDark,
                isSelected: isSelected,
                isHovered: isHovered,
                cornerRadius: 13,
                translucentOverSkin: skinEnabled
            )
        )
        .onHover { hovering in
            isHovered = hovering
        }
        .draggable(
            dragIDs.count > 1
                ? "folia-docs:\(dragIDs.joined(separator: ","))"
                : "folia-doc:\(doc.id)"
        ) {
            if dragIDs.count > 1 {
                HStack(spacing: 6) {
                    Image(systemName: "doc.on.doc.fill")
                        .foregroundStyle(accentColor)
                    Text(isEnglish ? "\(dragIDs.count) documents" : "已选 \(dragIDs.count) 篇文献")
                        .font(.callout.weight(.semibold))
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            } else {
                HStack(spacing: 6) {
                    FormatBadge(format: doc.fileFormat)
                    Text(doc.title)
                        .font(.callout.weight(.medium))
                        .lineLimit(1)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            }
        }
    }
}

struct FormatBadge: View {
    let format: DocumentFormat

    private var badgeColor: Color {
        switch format {
        case .pdf: return Color(hex: "#E04B40")
        case .markdown: return Color(hex: "#2D7FF9")
        case .txt: return Color(hex: "#78808F")
        case .epub: return Color(hex: "#1CA26C")
        case .mobi, .azw: return Color(hex: "#E68624")
        }
    }

    var body: some View {
        Text(format.badgeLabel)
            .font(FoliaType.badge)
            .tracking(0.3)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .foregroundStyle(badgeColor)
            .background(badgeColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(badgeColor.opacity(0.24), lineWidth: 0.6)
            )
    }
}
