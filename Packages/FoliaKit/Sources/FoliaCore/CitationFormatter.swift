import Foundation

public enum CitationStyle: String, CaseIterable, Identifiable, Codable, Sendable {
    case bibtex = "BibTeX"
    case apa = "APA"
    case ieee = "IEEE"
    case gbt7714 = "GB/T 7714"

    public var id: String { rawValue }
}

public struct CitationFormatter: Sendable {
    public init() {}

    public func format(_ document: Document, style: CitationStyle) -> String {
        switch style {
        case .bibtex:
            return formatBibTeX(document)
        case .apa:
            return formatAPA(document)
        case .ieee:
            return formatIEEE(document)
        case .gbt7714:
            return formatGBT7714(document)
        }
    }

    private func formatBibTeX(_ doc: Document) -> String {
        let entryType: String
        if doc.isbn != nil || doc.fileFormat.isEbook {
            entryType = "book"
        } else if doc.venue != nil || doc.doi != nil {
            entryType = "article"
        } else {
            entryType = "misc"
        }

        var lines: [String] = ["@\(entryType){\(doc.citeKey),"]
        lines.append("  title = {\(escapeBibTeX(doc.title))},")
        if !doc.authors.isEmpty {
            let authorList = doc.authors.joined(separator: " and ")
            lines.append("  author = {\(escapeBibTeX(authorList))},")
        }
        if let venue = doc.venue, !venue.isEmpty {
            let field = entryType == "book" ? "publisher" : "journal"
            lines.append("  \(field) = {\(escapeBibTeX(venue))},")
        }
        if let year = doc.year {
            lines.append("  year = {\(year)},")
        }
        if let doi = doc.doi, !doi.isEmpty {
            lines.append("  doi = {\(doi)},")
        }
        if let arxiv = doc.arxivID, !arxiv.isEmpty {
            lines.append("  eprint = {\(arxiv)},")
            lines.append("  archivePrefix = {arXiv},")
        }
        if let isbn = doc.isbn, !isbn.isEmpty {
            lines.append("  isbn = {\(isbn)},")
        }
        lines.append("}")
        return lines.joined(separator: "\n")
    }

    private func formatAPA(_ doc: Document) -> String {
        let authorsPart: String
        if doc.authors.isEmpty {
            authorsPart = "Unknown Author"
        } else {
            let formatted = doc.authors.map(formatAuthorAPA)
            if formatted.count == 1 {
                authorsPart = formatted[0]
            } else if formatted.count <= 20 {
                authorsPart = formatted.dropLast().joined(separator: ", ") + ", & " + formatted.last!
            } else {
                authorsPart = formatted.prefix(19).joined(separator: ", ") + ", ... " + formatted.last!
            }
        }
        let yearPart = doc.year.map { "(\($0))" } ?? "(n.d.)"
        var result = "\(authorsPart) \(yearPart). \(doc.title)."
        if let venue = doc.venue, !venue.isEmpty {
            result += " \(venue)."
        }
        if let doi = doc.doi, !doi.isEmpty {
            result += " https://doi.org/\(doi)"
        } else if let arxiv = doc.arxivID, !arxiv.isEmpty {
            result += " https://arxiv.org/abs/\(arxiv)"
        }
        return result
    }

    private func formatIEEE(_ doc: Document) -> String {
        let authorsPart: String
        if doc.authors.isEmpty {
            authorsPart = "Unknown Author"
        } else {
            let formatted = doc.authors.map(formatAuthorIEEE)
            if formatted.count == 1 {
                authorsPart = formatted[0]
            } else if formatted.count == 2 {
                authorsPart = "\(formatted[0]) and \(formatted[1])"
            } else {
                authorsPart = formatted.dropLast().joined(separator: ", ") + ", and " + formatted.last!
            }
        }
        var parts: [String] = ["\(authorsPart), \"\(doc.title),\""]
        if let venue = doc.venue, !venue.isEmpty {
            parts.append("\(venue),")
        }
        if let year = doc.year {
            parts.append("\(year).")
        }
        if let doi = doc.doi, !doi.isEmpty {
            parts.append("doi: \(doi).")
        } else if let arxiv = doc.arxivID, !arxiv.isEmpty {
            parts.append("arXiv:\(arxiv).")
        }
        return parts.joined(separator: " ")
    }

    private func formatGBT7714(_ doc: Document) -> String {
        let authorsPart: String
        if doc.authors.isEmpty {
            authorsPart = "佚名"
        } else {
            let isCJK = doc.authors.first.map(containsCJK) ?? false
            let formatted = doc.authors.prefix(3).map { formatAuthorGBT($0) }
            if doc.authors.count > 3 {
                authorsPart = formatted.joined(separator: ", ") + (isCJK ? ", 等" : ", et al")
            } else {
                authorsPart = formatted.joined(separator: ", ")
            }
        }

        let typeCode: String
        if doc.isbn != nil || doc.fileFormat.isEbook {
            typeCode = "[M]"
        } else if doc.arxivID != nil && doc.venue == nil {
            typeCode = "[EB/OL]"
        } else {
            typeCode = "[J]"
        }

        var result = "\(authorsPart). \(doc.title)\(typeCode)."
        if let venue = doc.venue, !venue.isEmpty {
            result += " \(venue),"
        }
        if let year = doc.year {
            result += " \(year)."
        }
        if let doi = doc.doi, !doi.isEmpty {
            result += " DOI:\(doi)."
        }
        return result
    }

    private func formatAuthorAPA(_ raw: String) -> String {
        if containsCJK(raw) { return raw.trimmingCharacters(in: .whitespaces) }
        let (last, given) = splitWesternName(raw)
        let initials = given.split(separator: " ").compactMap { $0.first.map { "\($0)." } }.joined(separator: " ")
        return initials.isEmpty ? last : "\(last), \(initials)"
    }

    private func formatAuthorIEEE(_ raw: String) -> String {
        if containsCJK(raw) { return raw.trimmingCharacters(in: .whitespaces) }
        let (last, given) = splitWesternName(raw)
        let initials = given.split(separator: " ").compactMap { $0.first.map { "\($0)." } }.joined(separator: " ")
        return initials.isEmpty ? last : "\(initials) \(last)"
    }

    private func formatAuthorGBT(_ raw: String) -> String {
        if containsCJK(raw) { return raw.trimmingCharacters(in: .whitespaces) }
        let (last, given) = splitWesternName(raw)
        let initials = given.split(separator: " ").compactMap { $0.first.map { String($0).uppercased() } }.joined(separator: " ")
        return initials.isEmpty ? last.uppercased() : "\(last.uppercased()) \(initials)"
    }

    private func splitWesternName(_ raw: String) -> (last: String, given: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.contains(",") {
            let parts = trimmed.split(separator: ",", maxSplits: 1).map { String($0).trimmingCharacters(in: .whitespaces) }
            return (parts.first ?? trimmed, parts.count > 1 ? parts[1] : "")
        }
        let words = trimmed.split(separator: " ").map(String.init)
        guard words.count > 1 else { return (trimmed, "") }
        return (words.last!, words.dropLast().joined(separator: " "))
    }

    private func containsCJK(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            (0x4E00...0x9FFF).contains(scalar.value)
                || (0x3400...0x4DBF).contains(scalar.value)
                || (0x3040...0x30FF).contains(scalar.value)
        }
    }

    private func escapeBibTeX(_ text: String) -> String {
        text.replacingOccurrences(of: "{", with: "\\{")
            .replacingOccurrences(of: "}", with: "\\}")
    }
}
