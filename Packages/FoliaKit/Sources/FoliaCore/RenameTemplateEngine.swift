import Foundation

public struct RenameTemplateEngine: Sendable {
    public static let defaultTemplate = "[年份]_[第一作者]_[短标题]"
    public static let defaultEnglishTemplate = "[Year]_[FirstAuthor]_[ShortTitle]"

    public static func localizedDefaultTemplate(english: Bool) -> String {
        english ? defaultEnglishTemplate : defaultTemplate
    }

    public init() {}

    public func renderFilename(
        for document: Document,
        template: String = RenameTemplateEngine.defaultTemplate
    ) -> String {
        let effectiveTemplate = template.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? Self.defaultTemplate
            : template

        let yearStr = document.year.map(String.init) ?? "NoYear"
        let firstAuthor = document.firstAuthorLastName
        let authorsStr = document.authors.isEmpty ? "Unknown" : document.authors.prefix(3).joined(separator: "_")
        let shortTitle = document.shortTitle
        let fullTitle = document.title.isEmpty ? "Untitled" : document.title
        let venueStr = document.venue?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty ?? "NoVenue"
        let doiStr = document.doi ?? ""
        let citeKey = document.citeKey

        let replacements: [(String, String)] = [
            ("[年份]", yearStr),
            ("[Year]", yearStr),
            ("[第一作者]", firstAuthor),
            ("[FirstAuthor]", firstAuthor),
            ("[作者]", authorsStr),
            ("[Authors]", authorsStr),
            ("[短标题]", shortTitle),
            ("[ShortTitle]", shortTitle),
            ("[标题]", fullTitle),
            ("[Title]", fullTitle),
            ("[期刊]", venueStr),
            ("[Venue]", venueStr),
            ("[DOI]", doiStr),
            ("[CiteKey]", citeKey),
        ]

        var stem = effectiveTemplate
        for (token, value) in replacements {
            stem = stem.replacingOccurrences(of: token, with: value)
        }

        // Remove trailing extension if user included it in the template
        let ext = (document.fileRelPath as NSString).pathExtension.nilIfEmpty ?? document.fileFormat.defaultExtension
        if stem.lowercased().hasSuffix(".\(ext.lowercased())") {
            stem = String(stem.dropLast(ext.count + 1))
        }

        let sanitized = sanitizeComponent(stem)
        let bounded = String(sanitized.prefix(160)).trimmingCharacters(in: CharacterSet(charactersIn: "._- "))
        let finalStem = bounded.isEmpty ? "Untitled" : bounded
        return "\(finalStem).\(ext)"
    }

    public func sanitizeComponent(_ raw: String) -> String {
        let forbidden = CharacterSet(charactersIn: "/:\\*?\"<>|\n\r\t")
        let replaced = raw.unicodeScalars.map { scalar -> String in
            if forbidden.contains(scalar) || CharacterSet.controlCharacters.contains(scalar) {
                return "_"
            }
            return String(scalar)
        }.joined()

        let collapsedSpaces = replaced.replacingOccurrences(
            of: #"\s+"#,
            with: "_",
            options: .regularExpression
        )
        let collapsedUnderscores = collapsedSpaces.replacingOccurrences(
            of: #"_{2,}"#,
            with: "_",
            options: .regularExpression
        )
        return collapsedUnderscores.trimmingCharacters(in: CharacterSet(charactersIn: "._ "))
    }

    public func uniqueURL(for filename: String, in directory: URL, excluding existingURL: URL? = nil) -> URL {
        let fm = FileManager.default
        let baseName = (filename as NSString).deletingPathExtension
        let ext = (filename as NSString).pathExtension
        var candidate = directory.appendingPathComponent(filename)

        if let existingURL, existingURL.standardizedFileURL == candidate.standardizedFileURL {
            return candidate
        }

        var counter = 2
        while fm.fileExists(atPath: candidate.path) {
            if let existingURL, existingURL.standardizedFileURL == candidate.standardizedFileURL {
                return candidate
            }
            let nextName = ext.isEmpty ? "\(baseName)_\(counter)" : "\(baseName)_\(counter).\(ext)"
            candidate = directory.appendingPathComponent(nextName)
            counter += 1
        }
        return candidate
    }
}

private extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}
