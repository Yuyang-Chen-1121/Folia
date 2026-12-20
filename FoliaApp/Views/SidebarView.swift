import FoliaCore
import SwiftUI

struct SidebarView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.openWindow) private var openWindow
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var smartViewsExpanded = true
    @State private var collectionsExpanded = true
    @State private var isTrashDropTargeted = false
    @State private var isSettingsHovered = false

    var body: some View {
        @Bindable var state = appState
        let palette = appState.theme
        let isDark = appState.resolvedColorScheme == .dark

        VStack(spacing: 0) {
            List(selection: $state.sidebarSelection) {
                Section(isExpanded: $smartViewsExpanded) {
                    ForEach(appState.smartViews.filter { $0.id != "builtin.unread" }) { view in
                        let tint = L10n.smartViewTint(view, palette: palette)
                        let targetSelection = SidebarSelection.smartView(view.id)
                        Button {
                            appState.sidebarSelection = targetSelection
                            if view.id == "builtin.gallery" {
                                appState.isGalleryBrowseMode = true
                            }
                        } label: {
                            HStack(spacing: 9) {
                                Image(systemName: L10n.smartViewIcon(view))
                                    .font(.system(size: 13.5, weight: .medium))
                                    .foregroundStyle(tint)
                                    .frame(width: 18, alignment: .center)
                                Text(L10n.smartViewName(view, language: appState.settings.language))
                                    .font(FoliaType.sidebarItem)
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 6)
                            .padding(.vertical, 4)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(FoliaHoverRowButtonStyle(cornerRadius: 7, accentColor: palette.accentColor, isSelected: false))
                        .tag(targetSelection)
                        .contextMenu {
                            if !view.isBuiltin {
                                Button(appState.tr("删除智能视图", "Delete Smart View"), role: .destructive) {
                                    Task { await appState.deleteSmartView(id: view.id) }
                                }
                            }
                        }
                    }
                } header: {
                    HStack {
                        Text(appState.tr("智能视图", "Smart Views"))
                            .font(FoliaType.microHeader)
                            .tracking(0.35)
                        Spacer()
                        Button {
                            appState.isNewSmartViewPresented = true
                        } label: {
                            Image(systemName: "plus")
                                .font(.system(size: 11, weight: .semibold))
                        }
                        .buttonStyle(FoliaHoverIconButtonStyle(accentColor: palette.accentColor, size: 22, cornerRadius: 6))
                        .help(appState.tr("新建智能视图", "New Smart View"))
                    }
                }

                // Trash placed directly above Groups for effortless drag-to-trash
                Section {
                    Button {
                        appState.sidebarSelection = .trash
                    } label: {
                        HStack(spacing: 9) {
                            Image(systemName: appState.trashedCount > 0 ? "trash.fill" : "trash")
                                .font(.system(size: 13.5, weight: .medium))
                                .foregroundStyle(appState.trashedCount > 0 ? Color(hex: "#E04F44") : Color.secondary)
                                .frame(width: 18, alignment: .center)
                            Text(appState.tr("废纸篓", "Trash"))
                                .font(FoliaType.sidebarItem)
                                .foregroundStyle(.primary)
                            Spacer()
                            if appState.trashedCount > 0 {
                                Text("\(appState.trashedCount)")
                                    .font(FoliaType.badge.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 6.5)
                                    .padding(.vertical, 2)
                                    .background(Color.primary.opacity(isDark ? 0.12 : 0.07), in: Capsule())
                            }
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 4)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(FoliaHoverRowButtonStyle(cornerRadius: 7, accentColor: palette.accentColor, isSelected: false))
                    .background(
                        isTrashDropTargeted ? Color.red.opacity(0.16) : Color.clear,
                        in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(isTrashDropTargeted ? Color.red.opacity(0.75) : Color.clear, lineWidth: 1)
                    )
                    .tag(SidebarSelection.trash)
                    .dropDestination(for: String.self) { items, _ in
                        let docIDs = Self.extractDraggedDocIDs(from: items)
                        guard !docIDs.isEmpty else { return false }
                        Task { await appState.moveDocumentsToTrash(docIDs) }
                        return true
                    } isTargeted: { targeted in
                        isTrashDropTargeted = targeted
                    }
                }

                // Unified Groups & Color Tags
                Section(isExpanded: $collectionsExpanded) {
                    let tree = CollectionTreeNode.buildTree(from: appState.collections)
                    if tree.isEmpty {
                        Text(appState.tr("暂无分组", "No Groups"))
                            .font(FoliaType.meta)
                            .foregroundStyle(.tertiary)
                    } else {
                        ForEach(tree) { node in
                            CollectionTreeRow(node: node)
                        }
                    }
                } header: {
                    HStack {
                        Text(appState.tr("分组", "Groups"))
                            .font(FoliaType.microHeader)
                            .tracking(0.35)
                        Spacer()
                        Button {
                            appState.isNewCollectionPresented = true
                        } label: {
                            Image(systemName: "folder.badge.plus")
                                .font(.system(size: 11.5, weight: .medium))
                        }
                        .buttonStyle(FoliaHoverIconButtonStyle(accentColor: palette.accentColor, size: 22, cornerRadius: 6))
                        .help(appState.tr("新建分组", "New Group"))
                    }
                }
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)
            .padding(.top, 4)

            FoliaHairlineDivider(isDark: isDark)

            // Fixed bottom tactile Liquid Glass Settings button (clean, no shortcut text)
            Button {
                openWindow(id: "folia-settings")
            } label: {
                HStack(spacing: 9) {
                    Image(systemName: "gearshape.fill")
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(palette.secondaryAccentColor)
                    Text(appState.tr("设置", "Settings"))
                        .font(FoliaType.control)
                        .foregroundStyle(.primary)
                    Spacer()
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8.5)
                .background(
                    FoliaGlassPillSurface(
                        palette: palette,
                        isDark: isDark,
                        isActive: false,
                        isHovered: isSettingsHovered,
                        cornerRadius: 10
                    )
                )
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .contentShape(Rectangle())
            }
            .buttonStyle(FoliaTactileButtonStyle())
            .onHover { isSettingsHovered = $0 }
            .help(appState.tr("设置", "Settings"))
        }
        .background {
            if appState.settings.themeSkinEnabled {
                // Continuous window-aligned skin with translucent frosted Liquid Glass overlay:
                // zero vertical seam with DocumentListView while preserving true floating glass translucency!
                ZStack {
                    FoliaWindowAlignedSkinBackdrop(
                        palette: palette,
                        isDark: isDark,
                        isEnabled: true,
                        prominence: .full
                    )
                    if !reduceTransparency {
                        Rectangle()
                            .fill(.ultraThinMaterial)
                            .opacity(isDark ? 0.54 : 0.46)
                    }
                    palette.resolvedCardColor(isDark: isDark)
                        .opacity(isDark ? 0.14 : 0.22)
                    LinearGradient(
                        colors: [
                            Color.white.opacity(isDark ? 0.07 : 0.34),
                            Color.clear,
                        ],
                        startPoint: .top,
                        endPoint: .center
                    )
                }
                .ignoresSafeArea()
                .allowsHitTesting(false)
            } else if !reduceTransparency && !palette.usesCustomCanvas {
                ZStack {
                    FoliaVibrancyBackdrop(material: .sidebar, blendingMode: .behindWindow)
                    palette.resolvedSidebarColor(isDark: isDark).opacity(0.45)
                }
                .ignoresSafeArea()
                .allowsHitTesting(false)
            } else {
                palette.resolvedSidebarColor(isDark: isDark)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
            }
        }
        .onChange(of: appState.sidebarSelection) { _, newSelection in
            appState.isGalleryBrowseMode = (newSelection == .smartView("builtin.gallery"))
            Task { await appState.reloadDocumentList() }
        }
    }

    static func extractDraggedDocIDs(from items: [String]) -> [String] {
        var result: [String] = []
        for raw in items {
            if raw.hasPrefix("folia-docs:") {
                let ids = String(raw.dropFirst("folia-docs:".count))
                    .split(separator: ",")
                    .map(String.init)
                    .filter { !$0.isEmpty }
                result.append(contentsOf: ids)
            } else if raw.hasPrefix("folia-doc:") {
                let id = String(raw.dropFirst("folia-doc:".count))
                if !id.isEmpty { result.append(id) }
            }
        }
        return Array(NSOrderedSet(array: result)) as? [String] ?? result
    }
}

private struct CollectionTreeRow: View {
    @Environment(AppState.self) private var appState
    let node: CollectionTreeNode
    @State private var isExpanded = true
    @State private var addingSubCollection = false
    @State private var renamingCollection = false
    @State private var pickingColor = false
    @State private var subName = ""
    @State private var renameDraft = ""
    @State private var isDropTargeted = false

    var body: some View {
        if node.children.isEmpty {
            rowLabel
        } else {
            DisclosureGroup(isExpanded: $isExpanded) {
                ForEach(node.children) { child in
                    CollectionTreeRow(node: child)
                }
            } label: {
                rowLabel
            }
        }
    }

    private var rowLabel: some View {
        Button {
            appState.sidebarSelection = .collection(node.collection.id)
        } label: {
            HStack(spacing: 9) {
                Image(systemName: "folder.fill")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Color(hex: node.collection.colorHex))
                    .frame(width: 18, alignment: .center)
                Text(node.collection.name)
                    .font(FoliaType.sidebarItem)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(FoliaHoverRowButtonStyle(cornerRadius: 7, accentColor: appState.theme.accentColor, isSelected: false))
        .background(
            isDropTargeted ? appState.theme.accentColor.opacity(0.18) : Color.clear,
            in: RoundedRectangle(cornerRadius: 6)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .strokeBorder(isDropTargeted ? appState.theme.accentColor : Color.clear, lineWidth: 1)
        )
        .tag(SidebarSelection.collection(node.collection.id))
        .dropDestination(for: String.self) { items, _ in
            let docIDs = SidebarView.extractDraggedDocIDs(from: items)
            guard !docIDs.isEmpty else { return false }
            Task {
                for docID in docIDs {
                    await appState.addDocument(docID, toCollection: node.collection.id)
                }
                appState.showToast(
                    docIDs.count == 1
                        ? appState.tr("已加入分组「\(node.collection.name)」", "Added to \"\(node.collection.name)\"")
                        : appState.tr("已将 \(docIDs.count) 篇文献加入分组「\(node.collection.name)」", "Added \(docIDs.count) documents to \"\(node.collection.name)\"")
                )
            }
            return true
        } isTargeted: { targeted in
            isDropTargeted = targeted
        }
        .contextMenu {
            Button(appState.tr("新建子分组…", "New Subgroup…")) {
                addingSubCollection = true
            }
            Button(appState.tr("重命名分组…", "Rename Group…")) {
                renameDraft = node.collection.name
                renamingCollection = true
            }
            Button(appState.tr("标记颜色…", "Tag Color…")) {
                pickingColor = true
            }
            Divider()
            Button(appState.tr("删除分组", "Delete Group"), role: .destructive) {
                Task { await appState.deleteCollection(id: node.collection.id) }
            }
        }
        .popover(isPresented: $pickingColor, arrowEdge: .trailing) {
            HStack(spacing: 10) {
                ForEach(TagColorPalette.presets, id: \.hex) { preset in
                    let isSelected = node.collection.colorHex.caseInsensitiveCompare(preset.hex) == .orderedSame
                    Button {
                        pickingColor = false
                        Task { await appState.updateCollectionColor(node.collection, colorHex: preset.hex) }
                    } label: {
                        ZStack {
                            Circle()
                                .fill(Color(hex: preset.hex))
                                .frame(width: 22, height: 22)
                                .shadow(color: Color(hex: preset.hex).opacity(0.35), radius: 3, y: 1)
                            if isSelected {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundStyle(.white)
                            }
                        }
                        .padding(2.5)
                        .overlay(
                            Circle()
                                .strokeBorder(isSelected ? Color(hex: preset.hex) : Color.clear, lineWidth: 1.8)
                        )
                        .contentShape(Circle())
                    }
                    .buttonStyle(FoliaTactileButtonStyle(pressedScale: 0.88))
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
        }
        .popover(isPresented: $addingSubCollection) {
            VStack(alignment: .leading, spacing: 10) {
                Text(appState.tr("在「\(node.collection.name)」下新建子分组", "New subgroup in \"\(node.collection.name)\""))
                    .font(.headline)
                TextField(appState.tr("分组名称", "Group name"), text: $subName)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(commitSubCollection)
                HStack {
                    Spacer()
                    Button(appState.tr("取消", "Cancel")) { addingSubCollection = false }
                    Button(appState.tr("创建", "Create"), action: commitSubCollection)
                        .buttonStyle(.borderedProminent)
                }
            }
            .padding(14)
            .frame(width: 240)
        }
        .popover(isPresented: $renamingCollection) {
            VStack(alignment: .leading, spacing: 10) {
                Text(appState.tr("重命名分组", "Rename Group"))
                    .font(.headline)
                TextField(appState.tr("新分组名称", "New group name"), text: $renameDraft)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(commitRenameCollection)
                HStack {
                    Spacer()
                    Button(appState.tr("取消", "Cancel")) { renamingCollection = false }
                    Button(appState.tr("确定", "Save"), action: commitRenameCollection)
                        .buttonStyle(.borderedProminent)
                }
            }
            .padding(14)
            .frame(width: 240)
        }
    }

    private func commitSubCollection() {
        let name = subName
        subName = ""
        addingSubCollection = false
        Task { await appState.createCollection(name: name, parentID: node.collection.id, colorHex: node.collection.colorHex) }
    }

    private func commitRenameCollection() {
        let trimmed = renameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        renamingCollection = false
        guard !trimmed.isEmpty else { return }
        Task { await appState.renameCollection(node.collection, newName: trimmed) }
    }
}

// MARK: - Sheets for Creating Unified Groups & Custom Smart Views

struct NewCollectionSheet: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var selectedParentID: String?
    @State private var selectedColorHex = "#007AFF"

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(appState.tr("新建分组", "New Group"))
                .font(FoliaType.displayTitle)
                .tracking(-0.25)

            TextField(appState.tr("分组名称", "Group Name"), text: $name)
                .textFieldStyle(.roundedBorder)

            Picker(appState.tr("上级分组", "Parent Group"), selection: $selectedParentID) {
                Text(appState.tr("根目录", "Root")).tag(String?.none)
                ForEach(appState.collections) { col in
                    Text(col.fullPath(in: appState.collections)).tag(Optional(col.id))
                }
            }

            HStack(spacing: 8) {
                Text(appState.tr("标记颜色", "Color"))
                    .font(.callout)
                Spacer()
                ForEach(TagColorPalette.presets, id: \.hex) { preset in
                    Button {
                        selectedColorHex = preset.hex
                    } label: {
                        Circle()
                            .fill(Color(hex: preset.hex))
                            .frame(width: 16, height: 16)
                            .overlay(
                                Circle().strokeBorder(
                                    selectedColorHex == preset.hex ? Color.primary : Color.clear,
                                    lineWidth: 2
                                )
                            )
                    }
                    .buttonStyle(FoliaTactileButtonStyle(pressedScale: 0.88))
                }
            }

            HStack {
                Spacer()
                Button(appState.tr("取消", "Cancel")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(appState.tr("创建", "Create")) {
                    Task {
                        if name.contains("/") && selectedParentID == nil {
                            await appState.createNestedGroupPath(name, colorHex: selectedColorHex)
                        } else {
                            await appState.createCollection(name: name, parentID: selectedParentID, colorHex: selectedColorHex)
                        }
                        dismiss()
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 390)
    }
}

struct SmartViewEditorSheet: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var iconName = "sparkles"
    @State private var matchMode: SmartViewMatchMode = .all
    @State private var conditions: [SmartViewCondition] = [
        SmartViewCondition(field: .format, value: "pdf")
    ]

    private let iconOptions = ["sparkles", "doc.richtext", "star", "folder", "book.closed", "clock", "highlighter"]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(appState.tr("新建智能视图", "New Smart View"))
                .font(FoliaType.displayTitle)
                .tracking(-0.25)

            HStack {
                TextField(appState.tr("视图名称", "View Name"), text: $name)
                    .textFieldStyle(.roundedBorder)
                Picker(appState.tr("图标", "Icon"), selection: $iconName) {
                    ForEach(iconOptions, id: \.self) { icon in
                        Image(systemName: icon).tag(icon)
                    }
                }
                .frame(width: 90)
            }

            Picker(appState.tr("匹配规则", "Match"), selection: $matchMode) {
                Text(appState.tr("全部条件", "All")).tag(SmartViewMatchMode.all)
                Text(appState.tr("任意条件", "Any")).tag(SmartViewMatchMode.any)
            }
            .pickerStyle(.segmented)

            VStack(spacing: 8) {
                ForEach(conditions.indices, id: \.self) { idx in
                    HStack {
                        Picker("", selection: $conditions[idx].field) {
                            Text(appState.tr("格式", "Format")).tag(SmartViewField.format)
                            Text(appState.tr("星标", "Starred")).tag(SmartViewField.isStarred)
                            Text(appState.tr("含批注", "Annotated")).tag(SmartViewField.hasAnnotations)
                            Text(appState.tr("导入天数", "Within Days")).tag(SmartViewField.addedWithinDays)
                            Text(appState.tr("起始年份", "From Year")).tag(SmartViewField.yearMin)
                            Text(appState.tr("截止年份", "To Year")).tag(SmartViewField.yearMax)
                            Text(appState.tr("所属分组", "Group")).tag(SmartViewField.tagPrefix)
                            Text(appState.tr("标题包含", "Title")).tag(SmartViewField.titleContains)
                        }
                        .labelsHidden()
                        .frame(width: 140)

                        TextField(appState.tr("条件值", "Value"), text: $conditions[idx].value)
                            .textFieldStyle(.roundedBorder)

                        Button {
                            conditions.remove(at: idx)
                        } label: {
                            Image(systemName: "minus.circle")
                        }
                        .buttonStyle(FoliaHoverIconButtonStyle(accentColor: .red, size: 22))
                        .disabled(conditions.count <= 1)
                    }
                }
            }

            Button {
                conditions.append(SmartViewCondition(field: .tagPrefix, value: "AI"))
            } label: {
                Label(appState.tr("添加条件", "Add Condition"), systemImage: "plus.circle")
            }
            .buttonStyle(.borderless)

            Divider()

            HStack {
                Spacer()
                Button(appState.tr("取消", "Cancel")) { dismiss() }
                Button(appState.tr("保存视图", "Save View")) {
                    let view = SmartView(
                        name: name.trimmingCharacters(in: .whitespaces),
                        iconName: iconName,
                        isBuiltin: false,
                        rules: SmartViewRuleSet(matchMode: matchMode, conditions: conditions)
                    )
                    Task {
                        await appState.saveSmartView(view)
                        dismiss()
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 500)
    }
}

enum TagColorPalette {
    static let presets: [(zh: String, en: String, hex: String)] = [
        ("系统蓝", "Blue", "#007AFF"),
        ("翡翠绿", "Green", "#34C759"),
        ("琥珀橙", "Amber", "#FF9500"),
        ("印泥红", "Vermilion", "#D94032"),
        ("罗兰紫", "Purple", "#AF52DE"),
        ("青碧色", "Cyan", "#32ADE6"),
        ("石墨灰", "Graphite", "#8E8E93"),
    ]
}

extension Color {
    init(hex: String) {
        let cleaned = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        guard cleaned.count == 6, let val = UInt64(cleaned, radix: 16) else {
            self = .accentColor
            return
        }
        let r = Double((val >> 16) & 0xFF) / 255.0
        let g = Double((val >> 8) & 0xFF) / 255.0
        let b = Double(val & 0xFF) / 255.0
        self.init(red: r, green: g, blue: b)
    }
}
