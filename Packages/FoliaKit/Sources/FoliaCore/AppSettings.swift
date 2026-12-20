import Foundation

public enum AppLanguage: String, Codable, CaseIterable, Identifiable, Sendable {
    case zhHans
    case en

    public var id: String { rawValue }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = (try? container.decode(String.self)) ?? "zhHans"
        switch raw {
        case "en":
            self = .en
        case "zhHans":
            self = .zhHans
        default:
            let preferred = Locale.preferredLanguages.first?.lowercased() ?? "zh"
            self = preferred.hasPrefix("zh") ? .zhHans : .en
        }
    }

    public var prefersEnglish: Bool {
        self == .en
    }

    public var nativeDisplayName: String {
        switch self {
        case .zhHans: return "简体中文"
        case .en: return "English"
        }
    }
}

public enum AppThemeMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case multicolor
    case crimson
    case coral
    case amber
    case ochre
    case olive
    case celadon
    case teal
    case sky
    case cobalt
    case indigo
    case violet
    case ink

    public var id: String { rawValue }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = (try? container.decode(String.self)) ?? "multicolor"
        if let direct = AppThemeMode(rawValue: raw) {
            self = direct
            return
        }
        // Migrate legacy saved theme modes gracefully
        switch raw {
        case "ambient", "alabaster", "跟随系统", "system", "浅色", "light":
            self = .multicolor
        case "parchment":
            self = .ochre
        case "eink":
            self = .ink
        case "midnight", "深色", "dark":
            self = .indigo
        case "obsidian":
            self = .amber
        default:
            self = .multicolor
        }
    }

    public var skinAssetName: String {
        "skin_\(rawValue)"
    }

    /// Primary jewel swatch color for the circular spectrum dot picker.
    public var dotHex: String {
        switch self {
        case .multicolor: return "#007AFF"
        case .crimson: return "#E53935"
        case .coral: return "#F06292"
        case .amber: return "#F58220"
        case .ochre: return "#E8B916"
        case .olive: return "#84AE3B"
        case .celadon: return "#2FA85A"
        case .teal: return "#12A8B4"
        case .sky: return "#38BDF8"
        case .cobalt: return "#007AFF"
        case .indigo: return "#5856D6"
        case .violet: return "#AF52DE"
        case .ink: return "#8C8F94"
        }
    }

    public func localizedName(english: Bool) -> String {
        switch self {
        case .multicolor: return english ? "Multicolor" : "多彩"
        case .crimson: return english ? "Crimson" : "朱砂"
        case .coral: return english ? "Coral" : "绯云"
        case .amber: return english ? "Amber" : "琥珀"
        case .ochre: return english ? "Ochre" : "缃黄"
        case .olive: return english ? "Olive" : "烟柳"
        case .celadon: return english ? "Celadon" : "青瓷"
        case .teal: return english ? "Teal" : "丹青"
        case .sky: return english ? "Sky" : "晴空"
        case .cobalt: return english ? "Cobalt" : "青花"
        case .indigo: return english ? "Indigo" : "靛蓝"
        case .violet: return english ? "Violet" : "紫藤"
        case .ink: return english ? "Ink" : "水墨"
        }
    }
}

public enum DocumentListMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case compact = "compact"
    case card = "card"

    public var id: String { rawValue }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = (try? container.decode(String.self)) ?? "compact"
        switch raw {
        case "card", "信息卡片": self = .card
        default: self = .compact
        }
    }
}

public enum EPUBTheme: String, Codable, CaseIterable, Identifiable, Sendable {
    case followApp
    case alabaster
    case parchment
    case celadon
    case amber
    case eink
    case midnight
    case obsidian

    public var id: String { rawValue }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = (try? container.decode(String.self)) ?? "followApp"
        if let direct = EPUBTheme(rawValue: raw) {
            self = direct
            return
        }
        switch raw {
        case "纯白", "light": self = .alabaster
        case "护眼纸", "sepia": self = .parchment
        case "深邃黑", "dark": self = .midnight
        default: self = .followApp
        }
    }

    public func localizedName(english: Bool) -> String {
        switch self {
        case .followApp: return english ? "Follow Theme" : "跟随主题"
        case .alabaster: return english ? "Alabaster" : "素雪"
        case .parchment: return english ? "Parchment" : "宣纸"
        case .celadon: return english ? "Celadon" : "青瓷"
        case .amber: return english ? "Amber" : "琥珀"
        case .eink: return english ? "E-Ink" : "水墨"
        case .midnight: return english ? "Midnight" : "墨夜"
        case .obsidian: return english ? "Obsidian" : "松烟"
        }
    }
}

public struct FoliaSettings: Codable, Hashable, Sendable {
    public var libraryPath: String
    public var renameTemplate: String
    public var autoRenameOnMetadataUpdate: Bool
    public var autoSaveEdits: Bool
    public var language: AppLanguage
    public var themeMode: AppThemeMode
    public var themeSkinEnabled: Bool
    public var listDisplayMode: DocumentListMode
    public var epubFontFamily: String
    public var epubFontSize: Double
    public var epubLineHeight: Double
    public var epubTheme: EPUBTheme
    public var googleClientID: String
    public var googleClientSecret: String
    public var googleRedirectURI: String
    public var cloudBackupFolderPath: String
    public var cloudBackupLabel: String
    public var autoBackupEnabled: Bool
    public var autoBackupIntervalMinutes: Int

    public init(
        libraryPath: String = FoliaSettings.defaultLibraryURL.path,
        renameTemplate: String = RenameTemplateEngine.defaultTemplate,
        autoRenameOnMetadataUpdate: Bool = true,
        autoSaveEdits: Bool = true,
        language: AppLanguage = .zhHans,
        themeMode: AppThemeMode = .multicolor,
        themeSkinEnabled: Bool = false,
        listDisplayMode: DocumentListMode = .compact,
        epubFontFamily: String = "-apple-system, BlinkMacSystemFont, 'PingFang SC', 'New York', Georgia, serif",
        epubFontSize: Double = 17,
        epubLineHeight: Double = 1.75,
        epubTheme: EPUBTheme = .followApp,
        googleClientID: String = "",
        googleClientSecret: String = "",
        googleRedirectURI: String = "http://127.0.0.1",
        cloudBackupFolderPath: String = "",
        cloudBackupLabel: String = "",
        autoBackupEnabled: Bool = false,
        autoBackupIntervalMinutes: Int = 60
    ) {
        self.libraryPath = libraryPath
        self.renameTemplate = renameTemplate
        self.autoRenameOnMetadataUpdate = autoRenameOnMetadataUpdate
        self.autoSaveEdits = autoSaveEdits
        self.language = language
        self.themeMode = themeMode
        self.themeSkinEnabled = themeSkinEnabled
        self.listDisplayMode = listDisplayMode
        self.epubFontFamily = epubFontFamily
        self.epubFontSize = epubFontSize
        self.epubLineHeight = epubLineHeight
        self.epubTheme = epubTheme
        self.googleClientID = googleClientID
        self.googleClientSecret = googleClientSecret
        self.googleRedirectURI = googleRedirectURI
        self.cloudBackupFolderPath = cloudBackupFolderPath
        self.cloudBackupLabel = cloudBackupLabel
        self.autoBackupEnabled = autoBackupEnabled
        self.autoBackupIntervalMinutes = autoBackupIntervalMinutes
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = FoliaSettings()
        self.libraryPath = (try? c.decode(String.self, forKey: .libraryPath)) ?? defaults.libraryPath
        self.renameTemplate = (try? c.decode(String.self, forKey: .renameTemplate)) ?? defaults.renameTemplate
        self.autoRenameOnMetadataUpdate = (try? c.decode(Bool.self, forKey: .autoRenameOnMetadataUpdate)) ?? defaults.autoRenameOnMetadataUpdate
        self.autoSaveEdits = (try? c.decode(Bool.self, forKey: .autoSaveEdits)) ?? defaults.autoSaveEdits
        self.language = (try? c.decode(AppLanguage.self, forKey: .language)) ?? defaults.language
        self.themeMode = (try? c.decode(AppThemeMode.self, forKey: .themeMode)) ?? defaults.themeMode
        self.themeSkinEnabled = (try? c.decode(Bool.self, forKey: .themeSkinEnabled)) ?? defaults.themeSkinEnabled
        self.listDisplayMode = (try? c.decode(DocumentListMode.self, forKey: .listDisplayMode)) ?? defaults.listDisplayMode
        self.epubFontFamily = (try? c.decode(String.self, forKey: .epubFontFamily)) ?? defaults.epubFontFamily
        self.epubFontSize = (try? c.decode(Double.self, forKey: .epubFontSize)) ?? defaults.epubFontSize
        self.epubLineHeight = (try? c.decode(Double.self, forKey: .epubLineHeight)) ?? defaults.epubLineHeight
        self.epubTheme = (try? c.decode(EPUBTheme.self, forKey: .epubTheme)) ?? defaults.epubTheme
        self.googleClientID = (try? c.decode(String.self, forKey: .googleClientID)) ?? defaults.googleClientID
        self.googleClientSecret = (try? c.decode(String.self, forKey: .googleClientSecret)) ?? defaults.googleClientSecret
        self.googleRedirectURI = (try? c.decode(String.self, forKey: .googleRedirectURI)) ?? defaults.googleRedirectURI
        self.cloudBackupFolderPath = (try? c.decode(String.self, forKey: .cloudBackupFolderPath)) ?? defaults.cloudBackupFolderPath
        self.cloudBackupLabel = (try? c.decode(String.self, forKey: .cloudBackupLabel)) ?? defaults.cloudBackupLabel
        self.autoBackupEnabled = (try? c.decode(Bool.self, forKey: .autoBackupEnabled)) ?? defaults.autoBackupEnabled
        self.autoBackupIntervalMinutes = (try? c.decode(Int.self, forKey: .autoBackupIntervalMinutes)) ?? defaults.autoBackupIntervalMinutes
    }

    public static var defaultLibraryURL: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Documents")
        return docs.appendingPathComponent("FoliaLibrary", isDirectory: true)
    }

    public var libraryURL: URL {
        URL(fileURLWithPath: libraryPath, isDirectory: true)
    }
}

public struct LibraryPaths: Sendable {
    public let rootURL: URL

    public init(rootURL: URL) {
        self.rootURL = rootURL.standardizedFileURL
    }

    public var papersURL: URL { rootURL.appendingPathComponent("Papers", isDirectory: true) }
    public var booksURL: URL { rootURL.appendingPathComponent("Books", isDirectory: true) }
    public var documentsURL: URL { rootURL.appendingPathComponent("Documents", isDirectory: true) }
    public var notesURL: URL { rootURL.appendingPathComponent("Notes", isDirectory: true) }
    public var assetsURL: URL { rootURL.appendingPathComponent("assets", isDirectory: true) }
    public var metadataDirURL: URL { rootURL.appendingPathComponent(".folia", isDirectory: true) }
    public var databaseURL: URL { metadataDirURL.appendingPathComponent("folia.sqlite") }
    public var manifestURL: URL { metadataDirURL.appendingPathComponent("manifest.json") }
    public var epubCacheURL: URL { metadataDirURL.appendingPathComponent("cache/epub", isDirectory: true) }
    public var mobiCacheURL: URL { metadataDirURL.appendingPathComponent("cache/mobi", isDirectory: true) }
    public var inboxURL: URL { metadataDirURL.appendingPathComponent("inbox", isDirectory: true) }
    public var trashURL: URL { metadataDirURL.appendingPathComponent("trash", isDirectory: true) }

    public func ensureDirectoriesExist() throws {
        let fm = FileManager.default
        let dirs = [
            rootURL, papersURL, booksURL, documentsURL, notesURL, assetsURL,
            metadataDirURL, epubCacheURL, mobiCacheURL, inboxURL, trashURL,
        ]
        for dir in dirs {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }

    public func resolveRelativePath(_ relPath: String) -> URL {
        rootURL.appendingPathComponent(relPath)
    }

    public func relativePath(for fileURL: URL) -> String {
        let rootPath = rootURL.standardizedFileURL.path
        let targetPath = fileURL.standardizedFileURL.path
        if targetPath.hasPrefix(rootPath + "/") {
            return String(targetPath.dropFirst(rootPath.count + 1))
        }
        return fileURL.lastPathComponent
    }

    public func directory(for format: DocumentFormat) -> URL {
        rootURL.appendingPathComponent(format.defaultSubdirectory, isDirectory: true)
    }
}
