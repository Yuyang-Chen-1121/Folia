@testable import FoliaCore
@testable import FoliaMetadata
import XCTest

private struct MockMetadataHTTP: MetadataHTTPClient {
    let responses: [String: Data]

    func get(url: URL, headers: [String: String]) async throws -> (Data, Int) {
        for (pattern, data) in responses where url.absoluteString.contains(pattern) {
            return (data, 200)
        }
        return (Data(), 404)
    }
}

final class FoliaMetadataTests: XCTestCase {
    func testIdentifierExtraction() {
        let sample = """
        Published as a conference paper at NeurIPS 2017
        DOI: 10.48550/arXiv.1706.03762.
        Preprint arXiv:1706.03762v7 [cs.CL]
        ISBN-13: 978-0-262-03384-8
        """
        let ids = IdentifierExtractor.extract(from: sample)
        XCTAssertEqual(ids.doi, "10.48550/arXiv.1706.03762")
        XCTAssertEqual(ids.arxivID, "1706.03762v7")
        XCTAssertEqual(ids.isbn, "9780262033848")
    }

    func testInvalidISBNRejected() {
        let invalid = "ISBN: 978-0-262-03384-9"
        XCTAssertNil(IdentifierExtractor.extractISBN(from: invalid))
    }

    func testJunkEmbeddedPDFTitlesRejected() {
        XCTAssertFalse(IdentifierExtractor.isPlausibleTitle("_"))
        XCTAssertFalse(IdentifierExtractor.isPlausibleTitle("-"))
        XCTAssertFalse(IdentifierExtractor.isPlausibleTitle("Microsoft Word - CNN_BASE_Datasheet.docx"))
        XCTAssertFalse(IdentifierExtractor.isPlausibleTitle("Untitled"))
        XCTAssertTrue(IdentifierExtractor.isPlausibleTitle("Benchmarking reconstructive spectrometer with multi-resonant cavities"))
        XCTAssertTrue(IdentifierExtractor.isPlausibleTitle("SOC设计文档标准化体系说明"))
    }

    func testCrossRefAndSemanticScholarEnrichment() async throws {
        let crossrefJSON = """
        {
          "message": {
            "DOI": "10.1145/12345",
            "title": ["Folia Native Knowledge Management"],
            "container-title": ["CHI Conference"],
            "author": [{"given": "Ada", "family": "Lovelace"}],
            "published-print": {"date-parts": [[2025, 5, 1]]},
            "abstract": "<jats:p>A fast native macOS reader.</jats:p>",
            "is-referenced-by-count": 42
          }
        }
        """.data(using: .utf8)!

        let s2JSON = """
        {
          "title": "Folia Native Knowledge Management",
          "authors": [{"name": "Ada Lovelace"}],
          "year": 2025,
          "venue": "CHI",
          "citationCount": 55
        }
        """.data(using: .utf8)!

        let enricher = MetadataEnricher(http: MockMetadataHTTP(responses: [
            "api.crossref.org": crossrefJSON,
            "api.semanticscholar.org": s2JSON,
        ]))

        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("test.txt")
        try "DOI: 10.1145/12345".write(to: tmp, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let meta = await enricher.enrich(fileURL: tmp, format: .txt, textSample: "DOI: 10.1145/12345")
        XCTAssertEqual(meta?.title, "Folia Native Knowledge Management")
        XCTAssertEqual(meta?.authors, ["Ada Lovelace"])
        XCTAssertEqual(meta?.year, 2025)
        XCTAssertEqual(meta?.abstractText, "A fast native macOS reader.")
        XCTAssertEqual(meta?.citationCount, 42)
    }

    func testArXivXMLParsing() throws {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <feed xmlns="http://www.w3.org/2005/Atom">
          <entry>
            <title>Attention Is All You Need</title>
            <summary>The dominant sequence transduction models...</summary>
            <published>2017-06-12T17:57:34Z</published>
            <author><name>Ashish Vaswani</name></author>
            <author><name>Noam Shazeer</name></author>
          </entry>
        </feed>
        """.data(using: .utf8)!

        let meta = try MetadataEnricher.parseArXivAtomXML(xml, arxivID: "1706.03762")
        XCTAssertEqual(meta.title, "Attention Is All You Need")
        XCTAssertEqual(meta.authors, ["Ashish Vaswani", "Noam Shazeer"])
        XCTAssertEqual(meta.year, 2017)
        XCTAssertEqual(meta.arxivID, "1706.03762")
    }

    func testOpenLibraryAndGoogleBooksParsing() throws {
        let olJSON = """
        {
          "ISBN:9780262033848": {
            "title": "Introduction to Algorithms",
            "authors": [{"name": "Thomas H. Cormen"}],
            "publishers": [{"name": "MIT Press"}],
            "publish_date": "July 31, 2009",
            "cover": {"large": "https://covers.openlibrary.org/b/id/1-L.jpg"}
          }
        }
        """.data(using: .utf8)!

        let meta = try MetadataEnricher.parseOpenLibraryJSON(olJSON, isbn: "9780262033848")
        XCTAssertEqual(meta.title, "Introduction to Algorithms")
        XCTAssertEqual(meta.year, 2009)
        XCTAssertEqual(meta.venue, "MIT Press")
        XCTAssertNotNil(meta.coverImageURL)
    }
}
