import FoliaCore
import SwiftUI

struct GlobalSearchView: View {
    @Environment(AppState.self) private var appState
    @State private var query = ""
    @State private var results: [SearchResult] = []
    @State private var latencyMs: Double?
    @FocusState private var isFocused: Bool

    private var searchQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .font(.title3)
                    .foregroundStyle(.secondary)
                TextField(
                    appState.tr("全文检索…", "Search library…"),
                    text: $query
                )
                .textFieldStyle(.plain)
                .font(.system(size: 16, weight: .regular))
                .focused($isFocused)

                if let ms = latencyMs, !query.isEmpty {
                    Text(appState.tr(String(format: "%.1f ms · %d 条", ms, results.count),
                                     String(format: "%.1f ms · %d hits", ms, results.count)))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                Button {
                    appState.isGlobalSearchPresented = false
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

            if searchQuery.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "text.magnifyingglass")
                        .font(.system(size: 30, weight: .ultraLight))
                        .foregroundStyle(.tertiary)
                    Text(appState.tr("全文检索", "Full-Text Search"))
                        .font(FoliaType.control)
                        .foregroundStyle(.secondary)
                }
                .frame(height: 180)
            } else if results.isEmpty {
                Text(appState.tr("无匹配结果", "No Results"))
                    .font(FoliaType.control)
                    .foregroundStyle(.secondary)
                    .frame(height: 160)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        ForEach(results) { hit in
                            Button {
                                let q = query
                                appState.isGlobalSearchPresented = false
                                Task { await appState.openSearchResult(hit, query: q) }
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack(spacing: 6) {
                                        FormatBadge(format: hit.fileFormat)
                                        Text(hit.documentTitle)
                                            .font(.callout.weight(.semibold))
                                            .lineLimit(1)
                                        Spacer()
                                        sourceBadge(for: hit)
                                    }
                                    Text(hit.snippet)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(2)
                                        .multilineTextAlignment(.leading)
                                }
                                .padding(10)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                            }
                            .buttonStyle(FoliaHoverRowButtonStyle(cornerRadius: 9, accentColor: appState.theme.accentColor))
                        }
                    }
                    .padding(12)
                }
                .frame(maxHeight: 420)
            }
        }
        .frame(width: 660)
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
        .onAppear { isFocused = true }
        .task(id: searchQuery) {
            await runSearch(searchQuery)
        }
    }

    private func runSearch(_ text: String) async {
        guard !text.isEmpty else {
            results = []
            latencyMs = nil
            return
        }
        try? await Task.sleep(for: .milliseconds(60))
        guard !Task.isCancelled else { return }
        let start = CFAbsoluteTimeGetCurrent()
        let hits = await appState.performGlobalSearch(query: text)
        let elapsed = (CFAbsoluteTimeGetCurrent() - start) * 1000
        guard !Task.isCancelled else { return }
        results = hits
        latencyMs = elapsed
    }

    private func sourceBadge(for hit: SearchResult) -> some View {
        let label: String
        switch hit.sourceType {
        case .metadata:
            label = appState.tr("元数据", "Metadata")
        case .annotation:
            label = hit.location.map { appState.tr("批注 · 第 \($0) 页", "Annotation · p.\($0)") } ?? appState.tr("批注", "Annotation")
        case .note:
            label = hit.location.map { appState.tr("笔记 · 第 \($0) 行", "Note · L\($0)") } ?? appState.tr("笔记", "Note")
        case .body:
            if hit.fileFormat == .pdf {
                label = hit.location.map { appState.tr("正文 · 第 \($0) 页", "Body · p.\($0)") } ?? appState.tr("正文", "Body")
            } else if hit.fileFormat.isEbook {
                label = hit.location.map { appState.tr("第 \($0) 章", "Ch. \($0)") } ?? appState.tr("章节", "Chapter")
            } else {
                label = hit.location.map { appState.tr("第 \($0) 行", "Line \($0)") } ?? appState.tr("正文", "Body")
            }
        }
        return Text(label)
            .font(.caption2)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(.quaternary, in: Capsule())
    }
}
