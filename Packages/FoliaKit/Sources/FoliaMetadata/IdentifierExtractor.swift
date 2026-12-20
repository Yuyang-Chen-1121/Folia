import AppKit
import FoliaCore
import Foundation
import PDFKit

public struct ExtractedIdentifiers: Hashable, Sendable {
    public var doi: String?
    public var arxivID: String?
    public var isbn: String?

    public init(doi: String? = nil, arxivID: String? = nil, isbn: String? = nil) {
        self.doi = doi
        self.arxivID = arxivID
        self.isbn = isbn
    }

    public var isEmpty: Bool {
        doi == nil && arxivID == nil && isbn == nil
    }
}

public struct EnrichedMetadata: Hashable, Sendable {
    public var title: String?
    public var authors: [String]
    public var venue: String?
    public var year: Int?
    public var abstractText: String?
    public var doi: String?
    public var arxivID: String?
    public var isbn: String?
    public var citationCount: Int?
    public var coverImageURL: URL?
    public var source: String

    public init(
        title: String? = nil,
        authors: [String] = [],
        venue: String? = nil,
        year: Int? = nil,
        abstractText: String? = nil,
        doi: String? = nil,
        arxivID: String? = nil,
        isbn: String? = nil,
        citationCount: Int? = nil,
        coverImageURL: URL? = nil,
        source: String = "local"
    ) {
        self.title = title
        self.authors = authors
        self.venue = venue
        self.year = year
        self.abstractText = abstractText
        self.doi = doi
        self.arxivID = arxivID
        self.isbn = isbn
        self.citationCount = citationCount
        self.coverImageURL = coverImageURL
        self.source = source
    }

    public func merged(with fallback: EnrichedMetadata) -> EnrichedMetadata {
        EnrichedMetadata(
            title: title?.nilIfEmpty ?? fallback.title,
            authors: authors.isEmpty ? fallback.authors : authors,
            venue: venue?.nilIfEmpty ?? fallback.venue,
            year: year ?? fallback.year,
            abstractText: abstractText?.nilIfEmpty ?? fallback.abstractText,
            doi: doi?.nilIfEmpty ?? fallback.doi,
            arxivID: arxivID?.nilIfEmpty ?? fallback.arxivID,
            isbn: isbn?.nilIfEmpty ?? fallback.isbn,
            citationCount: citationCount ?? fallback.citationCount,
            coverImageURL: coverImageURL ?? fallback.coverImageURL,
            source: "\(source)+\(fallback.source)"
        )
    }
}

public enum IdentifierExtractor {
    public static func extract(from text: String) -> ExtractedIdentifiers {
        let doi = extractDOI(from: text)
        let arxivID = extractArXivID(from: text)
        let isbn = extractISBN(from: text)
        return ExtractedIdentifiers(doi: doi, arxivID: arxivID, isbn: isbn)
    }

    public static func extractDOI(from text: String) -> String? {
        let pattern = #"10\.\d{4,9}/[-._;()/:A-Za-z0-9]+"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, range: range),
              let matchRange = Range(match.range, in: text)
        else { return nil }

        var candidate = String(text[matchRange])
        while let last = candidate.last, ".,;:)】]".contains(last) {
            if last == ")" && candidate.filter({ $0 == "(" }).count >= candidate.filter({ $0 == ")" }).count {
                break
            }
            candidate.removeLast()
        }
        return candidate.isEmpty ? nil : candidate
    }

    public static func extractArXivID(from text: String) -> String? {
        let pattern = #"(?:arXiv\s*:\s*|arxiv\.org/(?:abs|pdf)/)(\d{4}\.\d{4,5}(?:v\d+)?|[a-z\-]+(?:\.[A-Z]{2})?/\d{7}(?:v\d+)?)"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, range: range),
              match.numberOfRanges > 1,
              let captureRange = Range(match.range(at: 1), in: text)
        else { return nil }
        return String(text[captureRange])
    }

    public static func extractISBN(from text: String) -> String? {
        // Prefer explicit ISBN-labeled matches first, then validate ISBN-13 / ISBN-10 checksums.
        let labeledPattern = #"ISBN(?:-1[03])?\s*[:：]?\s*([0-9Xx][- 0-9Xx]{8,16}[0-9Xx])"#
        if let regex = try? NSRegularExpression(pattern: labeledPattern, options: [.caseInsensitive]) {
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            for match in regex.matches(in: text, range: range) where match.numberOfRanges > 1 {
                if let r = Range(match.range(at: 1), in: text) {
                    let cleaned = normalizeISBN(String(text[r]))
                    if isValidISBN13(cleaned) || isValidISBN10(cleaned) {
                        return cleaned
                    }
                }
            }
        }

        // Unlabeled ISBN-13 fallback (978-/979- prefix)
        let isbn13Pattern = #"\b(97[89][- ]?(?:\d[- ]?){9}\d)\b"#
        if let regex = try? NSRegularExpression(pattern: isbn13Pattern) {
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            for match in regex.matches(in: text, range: range) where match.numberOfRanges > 1 {
                if let r = Range(match.range(at: 1), in: text) {
                    let cleaned = normalizeISBN(String(text[r]))
                    if isValidISBN13(cleaned) {
                        return cleaned
                    }
                }
            }
        }
        return nil
    }

    public static func normalizeISBN(_ raw: String) -> String {
        raw.uppercased().filter { $0.isNumber || $0 == "X" }
    }

    public static func isValidISBN13(_ isbn: String) -> Bool {
        let chars = Array(isbn)
        guard chars.count == 13, chars.allSatisfy(\.isNumber) else { return false }
        var sum = 0
        for (index, ch) in chars.enumerated() {
            guard let digit = ch.wholeNumberValue else { return false }
            sum += (index % 2 == 0) ? digit : digit * 3
        }
        return sum % 10 == 0
    }

    public static func isValidISBN10(_ isbn: String) -> Bool {
        let chars = Array(isbn)
        guard chars.count == 10 else { return false }
        var sum = 0
        for (index, ch) in chars.enumerated() {
            let value: Int
            if index == 9 && (ch == "X" || ch == "x") {
                value = 10
            } else if let digit = ch.wholeNumberValue {
                value = digit
            } else {
                return false
            }
            sum += value * (10 - index)
        }
        return sum % 11 == 0
    }

    /// Rejects garbage PDF embedded titles such as "_", "-", "Untitled", or "Microsoft Word - foo.docx".
    public static func isPlausibleTitle(_ raw: String?) -> Bool {
        guard let raw else { return false }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 3 else { return false }

        // Must contain at least 3 letters or CJK characters
        let meaningfulCount = trimmed.unicodeScalars.filter {
            CharacterSet.letters.contains($0) || (0x4E00...0x9FFF).contains($0.value)
        }.count
        guard meaningfulCount >= 3 else { return false }

        let lower = trimmed.lowercased()
        let junkPrefixes = [
            "microsoft word",
            "microsoft powerpoint",
            "untitled",
            "latex",
            "tex ",
            "slide ",
            "document",
            "arxiv:",
            "doi:",
            "http://",
            "https://",
        ]
        if junkPrefixes.contains(where: { lower.hasPrefix($0) }) {
            return false
        }
        let junkSuffixes = [".doc", ".docx", ".pdf", ".tex", ".ppt", ".pptx", ".dvi"]
        if junkSuffixes.contains(where: { lower.hasSuffix($0) }) {
            return false
        }
        return true
    }

    /// Extracts the likely paper title from Page 1 by finding the largest font-size contiguous text block.
    public static func extractVisualTitleFromFirstPage(_ page: PDFPage) -> String? {
        guard let attrStr = page.attributedString, attrStr.length > 0 else { return nil }
        var runs: [(text: String, fontSize: CGFloat)] = []
        let fullRange = NSRange(location: 0, length: min(attrStr.length, 2500))

        attrStr.enumerateAttribute(.font, in: fullRange, options: []) { value, range, _ in
            let piece = (attrStr.string as NSString).substring(with: range)
            let fontSize: CGFloat
            if let font = value as? NSFont {
                fontSize = font.pointSize
            } else {
                fontSize = 10
            }
            let cleaned = piece.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleaned.isEmpty {
                runs.append((cleaned, fontSize))
            }
        }

        // Ignore tiny headers/journal banners; find max font size among plausible title runs
        let candidates = runs.filter { run in
            run.fontSize >= 12.5 && run.text.count >= 3 && !run.text.lowercased().hasPrefix("arxiv")
        }
        guard let maxSize = candidates.map(\.fontSize).max() else { return nil }

        // Merge consecutive runs within 1.5pt of the largest title font size
        var titleParts: [String] = []
        var started = false
        for run in runs {
            if abs(run.fontSize - maxSize) <= 1.5 {
                started = true
                titleParts.append(run.text)
            } else if started {
                if titleParts.joined(separator: " ").count >= 12 {
                    break
                }
            }
        }

        let joined = titleParts.joined(separator: " ")
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard joined.count >= 6, joined.count <= 260, isPlausibleTitle(joined) else { return nil }
        return joined
    }

    public static func inspectPDF(at url: URL) -> (identifiers: ExtractedIdentifiers, embedded: EnrichedMetadata?) {
        guard let pdf = PDFDocument(url: url) else {
            return (ExtractedIdentifiers(), nil)
        }

        var sampleText = ""
        let pageLimit = min(pdf.pageCount, 3)
        for idx in 0..<pageLimit {
            if let pageText = pdf.page(at: idx)?.string {
                sampleText += "\n" + pageText
            }
        }

        var identifiers = extract(from: sampleText)

        let attrs = pdf.documentAttributes ?? [:]
        let rawTitle = (attrs[PDFDocumentAttribute.titleAttribute] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawAuthor = (attrs[PDFDocumentAttribute.authorAttribute] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawSubject = (attrs[PDFDocumentAttribute.subjectAttribute] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let creationDate = attrs[PDFDocumentAttribute.creationDateAttribute] as? Date

        if identifiers.doi == nil, let subj = rawSubject {
            identifiers.doi = extractDOI(from: subj)
        }

        // Prefer plausible embedded title; otherwise extract visual title from Page 1's largest font;
        // finally fall back cleanly to the filename stem (never "_" or "Microsoft Word - ...").
        let cleanTitle: String?
        if isPlausibleTitle(rawTitle) {
            cleanTitle = rawTitle
        } else if let firstPage = pdf.page(at: 0), let visualTitle = extractVisualTitleFromFirstPage(firstPage) {
            cleanTitle = visualTitle
        } else {
            let fileStem = url.deletingPathExtension().lastPathComponent
            cleanTitle = fileStem.nilIfEmpty
        }

        let authors: [String]
        if let rawAuthor, !rawAuthor.isEmpty, isPlausibleTitle(rawAuthor) {
            authors = rawAuthor
                .components(separatedBy: CharacterSet(charactersIn: ";,"))
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        } else {
            authors = []
        }

        let year = creationDate.map { Calendar.current.component(.year, from: $0) }
        let embedded = EnrichedMetadata(
            title: cleanTitle,
            authors: authors,
            venue: nil,
            year: year,
            abstractText: isPlausibleTitle(rawSubject) ? rawSubject : nil,
            doi: identifiers.doi,
            arxivID: identifiers.arxivID,
            isbn: identifiers.isbn,
            source: "pdf-embedded"
        )
        return (identifiers, embedded)
    }
}

private extension String {
    var nilIfEmpty: String? {
        let t = trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }
}
