import FoliaCore
import Foundation

public protocol MetadataHTTPClient: Sendable {
    func get(url: URL, headers: [String: String]) async throws -> (Data, Int)
}

public struct URLSessionMetadataClient: MetadataHTTPClient {
    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    public func get(url: URL, headers: [String: String] = [:]) async throws -> (Data, Int) {
        var req = URLRequest(url: url)
        req.timeoutInterval = 15
        req.setValue("Folia/1.0 (macOS Literature Manager; mailto:folia@local)", forHTTPHeaderField: "User-Agent")
        for (k, v) in headers {
            req.setValue(v, forHTTPHeaderField: k)
        }
        let (data, response) = try await session.data(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        return (data, status)
    }
}

public actor MetadataEnricher {
    private let http: any MetadataHTTPClient

    public init(http: any MetadataHTTPClient = URLSessionMetadataClient()) {
        self.http = http
    }

    public func enrich(
        fileURL: URL,
        format: DocumentFormat,
        explicitHints: ExtractedIdentifiers? = nil,
        textSample: String? = nil
    ) async -> EnrichedMetadata? {
        var identifiers = explicitHints ?? ExtractedIdentifiers()
        var embedded: EnrichedMetadata?

        if format == .pdf {
            let inspection = IdentifierExtractor.inspectPDF(at: fileURL)
            embedded = inspection.embedded
            if identifiers.doi == nil { identifiers.doi = inspection.identifiers.doi }
            if identifiers.arxivID == nil { identifiers.arxivID = inspection.identifiers.arxivID }
            if identifiers.isbn == nil { identifiers.isbn = inspection.identifiers.isbn }
        } else if let textSample {
            let found = IdentifierExtractor.extract(from: textSample)
            if identifiers.doi == nil { identifiers.doi = found.doi }
            if identifiers.arxivID == nil { identifiers.arxivID = found.arxivID }
            if identifiers.isbn == nil { identifiers.isbn = found.isbn }
        }

        // Also try filename for arXiv ID (e.g., 2305.10601v2.pdf)
        if identifiers.arxivID == nil {
            let stem = fileURL.deletingPathExtension().lastPathComponent
            if stem.range(of: #"^\d{4}\.\d{4,5}(?:v\d+)?$"#, options: .regularExpression) != nil {
                identifiers.arxivID = stem
            }
        }

        var remote: EnrichedMetadata?

        // 1. Academic paper lookup: CrossRef + Semantic Scholar / arXiv
        if let doi = identifiers.doi {
            if let crossref = try? await fetchCrossRef(doi: doi) {
                remote = crossref
            }
            if let s2 = try? await fetchSemanticScholar(paperID: "DOI:\(doi)") {
                remote = remote?.merged(with: s2) ?? s2
            }
        }

        if let arxivID = identifiers.arxivID {
            if let arxiv = try? await fetchArXiv(id: arxivID) {
                remote = remote?.merged(with: arxiv) ?? arxiv
            }
            if remote?.citationCount == nil, let s2 = try? await fetchSemanticScholar(paperID: "ARXIV:\(arxivID)") {
                remote = remote?.merged(with: s2) ?? s2
            }
        }

        // 2. Book lookup: OpenLibrary + Google Books
        if let isbn = identifiers.isbn {
            if let ol = try? await fetchOpenLibrary(isbn: isbn) {
                remote = remote?.merged(with: ol) ?? ol
            }
            if remote == nil || remote?.abstractText == nil || remote?.coverImageURL == nil {
                if let gb = try? await fetchGoogleBooks(isbn: isbn) {
                    remote = remote?.merged(with: gb) ?? gb
                }
            }
        }

        // 3. Title-based CrossRef lookup for papers missing DOI/arXiv/ISBN (strict similarity verification)
        if remote == nil,
           let candidateTitle = embedded?.title,
           IdentifierExtractor.isPlausibleTitle(candidateTitle),
           candidateTitle.count >= 16 {
            if let matched = try? await searchCrossRef(byTitle: candidateTitle) {
                remote = matched
            }
        }

        // 4. Merge with embedded / local filesystem metadata fallback
        let localFallback = embedded ?? filesystemFallback(url: fileURL)
        if let remote {
            return remote.merged(with: localFallback)
        }
        return localFallback
    }

    public func searchCrossRef(byTitle title: String) async throws -> EnrichedMetadata {
        let encoded = title.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? title
        guard let url = URL(string: "https://api.crossref.org/works?query.title=\(encoded)&rows=3") else {
            throw FoliaError.metadataFetchFailed("Invalid CrossRef search URL")
        }
        let (data, status) = try await http.get(url: url, headers: ["Accept": "application/json"])
        guard (200..<300).contains(status) else {
            throw FoliaError.metadataFetchFailed("CrossRef search HTTP \(status)")
        }
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let message = root["message"] as? [String: Any],
              let items = message["items"] as? [[String: Any]]
        else {
            throw FoliaError.metadataFetchFailed("Malformed CrossRef search JSON")
        }

        let targetTokens = Self.normalizedTitleTokens(title)
        guard targetTokens.count >= 3 else {
            throw FoliaError.metadataFetchFailed("Title too short for reliable search")
        }

        for item in items {
            guard let itemTitle = (item["title"] as? [String])?.first else { continue }
            let candidateTokens = Self.normalizedTitleTokens(itemTitle)
            guard !candidateTokens.isEmpty else { continue }
            let intersection = targetTokens.intersection(candidateTokens).count
            let union = targetTokens.union(candidateTokens).count
            let jaccard = Double(intersection) / Double(max(union, 1))
            let recall = Double(intersection) / Double(max(targetTokens.count, 1))
            if jaccard >= 0.78 || (recall >= 0.90 && Double(intersection) / Double(max(candidateTokens.count, 1)) >= 0.80) {
                let wrapped: [String: Any] = ["message": item]
                let wrappedData = try JSONSerialization.data(withJSONObject: wrapped)
                return try Self.parseCrossRefJSON(wrappedData, doi: (item["DOI"] as? String) ?? "")
            }
        }
        throw FoliaError.metadataFetchFailed("No high-confidence CrossRef title match")
    }

    private static func normalizedTitleTokens(_ text: String) -> Set<String> {
        let lowered = text.lowercased()
        let cleaned = lowered.replacingOccurrences(of: #"[^\p{L}\p{N}]+"#, with: " ", options: .regularExpression)
        let stopWords: Set<String> = ["a", "an", "the", "of", "for", "in", "on", "with", "to", "and", "by", "from"]
        return Set(cleaned.split(separator: " ").map(String.init).filter { $0.count >= 2 && !stopWords.contains($0) })
    }

    // MARK: - CrossRef API

    public func fetchCrossRef(doi: String) async throws -> EnrichedMetadata {
        let encoded = doi.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? doi
        guard let url = URL(string: "https://api.crossref.org/works/\(encoded)") else {
            throw FoliaError.metadataFetchFailed("Invalid DOI URL")
        }
        let (data, status) = try await http.get(url: url, headers: ["Accept": "application/json"])
        guard (200..<300).contains(status) else {
            throw FoliaError.metadataFetchFailed("CrossRef HTTP \(status)")
        }
        return try Self.parseCrossRefJSON(data, doi: doi)
    }

    public static func parseCrossRefJSON(_ data: Data, doi: String) throws -> EnrichedMetadata {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let message = root["message"] as? [String: Any]
        else {
            throw FoliaError.metadataFetchFailed("Malformed CrossRef JSON")
        }

        let title = (message["title"] as? [String])?.first
        let venue = (message["container-title"] as? [String])?.first

        var authors: [String] = []
        if let rawAuthors = message["author"] as? [[String: Any]] {
            for a in rawAuthors {
                let given = (a["given"] as? String) ?? ""
                let family = (a["family"] as? String) ?? ""
                let full = [given, family].filter { !$0.isEmpty }.joined(separator: " ")
                if !full.isEmpty { authors.append(full) }
            }
        }

        let year = extractCrossRefYear(from: message)
        let rawAbstract = message["abstract"] as? String
        let cleanAbstract = rawAbstract.map(stripXMLTags)
        let citationCount = message["is-referenced-by-count"] as? Int

        return EnrichedMetadata(
            title: title,
            authors: authors,
            venue: venue,
            year: year,
            abstractText: cleanAbstract,
            doi: (message["DOI"] as? String) ?? doi,
            citationCount: citationCount,
            source: "crossref"
        )
    }

    private static func extractCrossRefYear(from message: [String: Any]) -> Int? {
        for key in ["published-print", "published-online", "issued", "created"] {
            if let obj = message[key] as? [String: Any],
               let parts = obj["date-parts"] as? [[Int]],
               let year = parts.first?.first {
                return year
            }
        }
        return nil
    }

    // MARK: - arXiv Atom API

    public func fetchArXiv(id: String) async throws -> EnrichedMetadata {
        let cleanID = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: "https://export.arxiv.org/api/query?id_list=\(cleanID)") else {
            throw FoliaError.metadataFetchFailed("Invalid arXiv URL")
        }
        let (data, status) = try await http.get(url: url, headers: [:])
        guard (200..<300).contains(status) else {
            throw FoliaError.metadataFetchFailed("arXiv HTTP \(status)")
        }
        return try Self.parseArXivAtomXML(data, arxivID: cleanID)
    }

    public static func parseArXivAtomXML(_ data: Data, arxivID: String) throws -> EnrichedMetadata {
        let parserDelegate = ArXivAtomParser()
        let xmlParser = XMLParser(data: data)
        xmlParser.delegate = parserDelegate
        guard xmlParser.parse(), parserDelegate.foundEntry else {
            throw FoliaError.metadataFetchFailed("Failed to parse arXiv XML")
        }

        let year = parserDelegate.published.flatMap { Int($0.prefix(4)) }
        let title = parserDelegate.title?
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let abstract = parserDelegate.summary?
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        return EnrichedMetadata(
            title: title,
            authors: parserDelegate.authors,
            venue: parserDelegate.journalRef ?? "arXiv",
            year: year,
            abstractText: abstract,
            doi: parserDelegate.doi,
            arxivID: arxivID,
            source: "arxiv"
        )
    }

    // MARK: - Semantic Scholar API

    public func fetchSemanticScholar(paperID: String) async throws -> EnrichedMetadata {
        let encoded = paperID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? paperID
        let fields = "title,authors,year,venue,abstract,citationCount"
        guard let url = URL(string: "https://api.semanticscholar.org/graph/v1/paper/\(encoded)?fields=\(fields)") else {
            throw FoliaError.metadataFetchFailed("Invalid Semantic Scholar URL")
        }
        let (data, status) = try await http.get(url: url, headers: ["Accept": "application/json"])
        guard (200..<300).contains(status) else {
            throw FoliaError.metadataFetchFailed("Semantic Scholar HTTP \(status)")
        }
        return try Self.parseSemanticScholarJSON(data)
    }

    public static func parseSemanticScholarJSON(_ data: Data) throws -> EnrichedMetadata {
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw FoliaError.metadataFetchFailed("Malformed Semantic Scholar JSON")
        }
        let authors = (obj["authors"] as? [[String: Any]])?.compactMap { $0["name"] as? String } ?? []
        return EnrichedMetadata(
            title: obj["title"] as? String,
            authors: authors,
            venue: obj["venue"] as? String,
            year: obj["year"] as? Int,
            abstractText: obj["abstract"] as? String,
            citationCount: obj["citationCount"] as? Int,
            source: "semantic-scholar"
        )
    }

    // MARK: - OpenLibrary API

    public func fetchOpenLibrary(isbn: String) async throws -> EnrichedMetadata {
        let clean = IdentifierExtractor.normalizeISBN(isbn)
        guard let url = URL(string: "https://openlibrary.org/api/books?bibkeys=ISBN:\(clean)&format=json&jscmd=data") else {
            throw FoliaError.metadataFetchFailed("Invalid OpenLibrary URL")
        }
        let (data, status) = try await http.get(url: url, headers: ["Accept": "application/json"])
        guard (200..<300).contains(status) else {
            throw FoliaError.metadataFetchFailed("OpenLibrary HTTP \(status)")
        }
        return try Self.parseOpenLibraryJSON(data, isbn: clean)
    }

    public static func parseOpenLibraryJSON(_ data: Data, isbn: String) throws -> EnrichedMetadata {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let book = root["ISBN:\(isbn)"] as? [String: Any]
        else {
            throw FoliaError.metadataFetchFailed("ISBN not found on OpenLibrary")
        }

        let title = book["title"] as? String
        let authors = (book["authors"] as? [[String: Any]])?.compactMap { $0["name"] as? String } ?? []
        let publisher = (book["publishers"] as? [[String: Any]])?.first?["name"] as? String
        let publishDate = book["publish_date"] as? String
        let year = publishDate.flatMap(extractFirstYear)
        let coverStr = ((book["cover"] as? [String: Any])?["large"] as? String)
            ?? ((book["cover"] as? [String: Any])?["medium"] as? String)

        return EnrichedMetadata(
            title: title,
            authors: authors,
            venue: publisher,
            year: year,
            isbn: isbn,
            coverImageURL: coverStr.flatMap(URL.init(string:)),
            source: "openlibrary"
        )
    }

    // MARK: - Google Books API

    public func fetchGoogleBooks(isbn: String) async throws -> EnrichedMetadata {
        let clean = IdentifierExtractor.normalizeISBN(isbn)
        guard let url = URL(string: "https://www.googleapis.com/books/v1/volumes?q=isbn:\(clean)") else {
            throw FoliaError.metadataFetchFailed("Invalid Google Books URL")
        }
        let (data, status) = try await http.get(url: url, headers: ["Accept": "application/json"])
        guard (200..<300).contains(status) else {
            throw FoliaError.metadataFetchFailed("Google Books HTTP \(status)")
        }
        return try Self.parseGoogleBooksJSON(data, isbn: clean)
    }

    public static func parseGoogleBooksJSON(_ data: Data, isbn: String) throws -> EnrichedMetadata {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = root["items"] as? [[String: Any]],
              let volumeInfo = items.first?["volumeInfo"] as? [String: Any]
        else {
            throw FoliaError.metadataFetchFailed("ISBN not found on Google Books")
        }

        let title = volumeInfo["title"] as? String
        let authors = (volumeInfo["authors"] as? [String]) ?? []
        let publisher = volumeInfo["publisher"] as? String
        let year = (volumeInfo["publishedDate"] as? String).flatMap(extractFirstYear)
        let desc = volumeInfo["description"] as? String
        let imageLinks = volumeInfo["imageLinks"] as? [String: Any]
        let thumb = (imageLinks?["thumbnail"] as? String)?.replacingOccurrences(of: "http://", with: "https://")

        return EnrichedMetadata(
            title: title,
            authors: authors,
            venue: publisher,
            year: year,
            abstractText: desc,
            isbn: isbn,
            coverImageURL: thumb.flatMap(URL.init(string:)),
            source: "google-books"
        )
    }

    // MARK: - Local Fallback & Helpers

    private func filesystemFallback(url: URL) -> EnrichedMetadata {
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let created = attrs?[.creationDate] as? Date
        let year = created.map { Calendar.current.component(.year, from: $0) }
        return EnrichedMetadata(
            title: url.deletingPathExtension().lastPathComponent,
            authors: [],
            year: year,
            source: "filesystem"
        )
    }

    private static func stripXMLTags(_ html: String) -> String {
        html.replacingOccurrences(of: #"<[^>]+>"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func extractFirstYear(_ text: String) -> Int? {
        guard let regex = try? NSRegularExpression(pattern: #"\b(1[89]\d{2}|20\d{2})\b"#),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..<text.endIndex, in: text)),
              let range = Range(match.range(at: 1), in: text)
        else { return nil }
        return Int(text[range])
    }
}

private final class ArXivAtomParser: NSObject, XMLParserDelegate {
    var foundEntry = false
    var title: String?
    var summary: String?
    var published: String?
    var doi: String?
    var journalRef: String?
    var authors: [String] = []

    private var inEntry = false
    private var inAuthor = false
    private var currentElement = ""
    private var currentText = ""

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        currentElement = elementName
        currentText = ""
        if elementName == "entry" {
            inEntry = true
            foundEntry = true
        } else if inEntry && elementName == "author" {
            inAuthor = true
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        currentText += string
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        let text = currentText.trimmingCharacters(in: .whitespacesAndNewlines)
        if elementName == "entry" {
            inEntry = false
        } else if elementName == "author" {
            inAuthor = false
        } else if inEntry {
            if inAuthor && elementName == "name", !text.isEmpty {
                authors.append(text)
            } else if !inAuthor {
                switch elementName {
                case "title":
                    if !text.isEmpty { title = text }
                case "summary":
                    if !text.isEmpty { summary = text }
                case "published":
                    if !text.isEmpty { published = text }
                case "arxiv:doi", "doi":
                    if !text.isEmpty { doi = text }
                case "arxiv:journal_ref", "journal_ref":
                    if !text.isEmpty { journalRef = text }
                default:
                    break
                }
            }
        }
        currentText = ""
    }
}
