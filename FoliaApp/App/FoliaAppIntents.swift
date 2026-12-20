import AppIntents
import FoliaCore
import FoliaLibrary
import Foundation

struct ImportFileToFoliaIntent: AppIntent {
    static let title: LocalizedStringResource = "导入文件到 Folia"
    static let description = IntentDescription("将 PDF、Markdown、TXT 或电子书导入 Folia 文献库。")

    @Parameter(title: "文件")
    var file: IntentFile

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let libraryURL = Self.resolveConfiguredLibraryURL()
        let paths = LibraryPaths(rootURL: libraryURL)
        try paths.ensureDirectoriesExist()

        let dest = paths.inboxURL.appendingPathComponent(file.filename)
        try file.data.write(to: dest, options: .atomic)

        let manager = try await LibraryManager(rootURL: libraryURL)
        let outcomes = await manager.consumeInbox()
        await manager.close()

        let imported = outcomes.compactMap { outcome -> String? in
            if case let .imported(doc) = outcome { return doc.title }
            return nil
        }
        if let first = imported.first {
            return .result(dialog: "已成功导入到 Folia：\(first)")
        }
        return .result(dialog: "文件已交由 Folia 收件箱处理（若库中已存在相同哈希则自动去重）。")
    }

    static func resolveConfiguredLibraryURL() -> URL {
        let sharedConfigURL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Folia/config.json")
        if let data = try? Data(contentsOf: sharedConfigURL),
           let settings = try? JSONDecoder().decode(FoliaSettings.self, from: data) {
            return settings.libraryURL
        }
        return FoliaSettings.defaultLibraryURL
    }
}

struct CreateNoteInFoliaIntent: AppIntent {
    static let title: LocalizedStringResource = "在 Folia 中新建笔记"
    static let description = IntentDescription("创建一篇原生 Markdown 笔记并自动建立全文索引。")

    @Parameter(title: "标题")
    var noteTitle: String

    @Parameter(title: "正文内容", default: "")
    var content: String

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let libraryURL = ImportFileToFoliaIntent.resolveConfiguredLibraryURL()
        let manager = try await LibraryManager(rootURL: libraryURL)
        let fullText = content.isEmpty ? "# \(noteTitle)\n\n" : "# \(noteTitle)\n\n\(content)\n"
        let note = try await manager.createMarkdownNote(title: noteTitle, initialContent: fullText)
        await manager.close()
        return .result(dialog: "已在 Folia 创建笔记：「\(note.title)」")
    }
}

struct SearchFoliaLibraryIntent: AppIntent {
    static let title: LocalizedStringResource = "搜索 Folia 文献库"
    static let description = IntentDescription("通过 SQLite FTS5 在 Folia 文献库中进行毫秒级全文检索。")

    @Parameter(title: "关键词")
    var query: String

    func perform() async throws -> some IntentResult & ReturnsValue<[String]> & ProvidesDialog {
        let libraryURL = ImportFileToFoliaIntent.resolveConfiguredLibraryURL()
        let manager = try await LibraryManager(rootURL: libraryURL)
        let results = try await manager.repository.search(query: query, limit: 10)
        await manager.close()
        let titles = results.map { "\($0.documentTitle) — \($0.snippet)" }
        return .result(value: titles, dialog: "找到 \(results.count) 条匹配结果。")
    }
}

struct FoliaShortcutsProvider: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: CreateNoteInFoliaIntent(),
            phrases: ["在 \(.applicationName) 新建笔记", "Create a note in \(.applicationName)"],
            shortTitle: "新建 Folia 笔记",
            systemImageName: "doc.text"
        )
        AppShortcut(
            intent: SearchFoliaLibraryIntent(),
            phrases: ["搜索 \(.applicationName) 文献", "Search \(.applicationName)"],
            shortTitle: "搜索 Folia 文献库",
            systemImageName: "magnifyingglass"
        )
    }
}
