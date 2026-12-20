@testable import FoliaCore
@testable import FoliaReader
import PDFKit
import XCTest

final class FoliaReaderTests: XCTestCase {
    func testMarkdownOutlineLinksLaTeXAndAssetArchival() throws {
        let md = """
        # Introduction
        See [[doc-42#p7]] and cite:vaswani2017attention@p3 for details.
        ## Math Formulation
        Inline formula $\\alpha + \\frac{x^2}{2} \\leq \\infty$
        ```swift
        let x = 42 // answer
        ```
        """
        let headings = MarkdownEngine.extractHeadings(from: md)
        XCTAssertEqual(headings.count, 2)
        XCTAssertEqual(headings[0].title, "Introduction")
        XCTAssertEqual(headings[1].level, 2)

        let refs = MarkdownEngine.extractReferences(from: md)
        XCTAssertEqual(refs.count, 2)
        XCTAssertEqual(refs[0].targetKey, "doc-42")
        XCTAssertEqual(refs[0].anchorPage, 7)
        XCTAssertEqual(refs[1].targetKey, "vaswani2017attention")
        XCTAssertEqual(refs[1].anchorPage, 3)

        let rendered = MarkdownEngine.renderLaTeXUnicode(#"\alpha + \frac{x^2}{2} \leq \infty"#)
        XCTAssertTrue(rendered.contains("α"))
        XCTAssertTrue(rendered.contains("≤"))
        XCTAssertTrue(rendered.contains("∞"))
        XCTAssertTrue(rendered.contains("x²"))

        let tmpRoot = FileManager.default.temporaryDirectory.appendingPathComponent("folia_assets_\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmpRoot) }
        let paths = LibraryPaths(rootURL: tmpRoot)
        let rel = try MarkdownEngine.archiveImage(data: Data([0x89, 0x50, 0x4E, 0x47]), fileExtension: "png", libraryPaths: paths)
        XCTAssertTrue(rel.hasPrefix("assets/img_"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: paths.resolveRelativePath(rel).path))
    }

    func testPlainTextGBKAndUTF8Detection() {
        let chinese = "文献管理与全文检索系统测试"
        let utf8Decoded = PlainTextEngine.decode(data: Data(chinese.utf8))
        XCTAssertEqual(utf8Decoded.encoding, .utf8)
        XCTAssertEqual(utf8Decoded.text, chinese)

        let gbkData = chinese.data(using: DetectedTextEncoding.gb18030.stringEncoding)!
        let gbkDecoded = PlainTextEngine.decode(data: gbkData)
        XCTAssertEqual(gbkDecoded.encoding, .gb18030)
        XCTAssertEqual(gbkDecoded.text, chinese)
    }

    func testPureSwiftEPUBExtractionAndParsing() throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("folia_epub_\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)

        let containerXML = """
        <?xml version="1.0"?>
        <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
          <rootfiles>
            <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
          </rootfiles>
        </container>
        """
        let opfXML = """
        <?xml version="1.0" encoding="utf-8"?>
        <package xmlns="http://www.idpf.org/2007/opf" version="2.0">
          <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
            <dc:title>Deep Systems Design</dc:title>
            <dc:creator>Grace Hopper</dc:creator>
            <dc:publisher>Folia Press</dc:publisher>
            <dc:identifier>9780262033848</dc:identifier>
          </metadata>
          <manifest>
            <item id="ch1" href="ch1.xhtml" media-type="application/xhtml+xml"/>
            <item id="ch2" href="chapters/ch2.xhtml" media-type="application/xhtml+xml"/>
          </manifest>
          <spine>
            <itemref idref="ch1"/>
            <itemref idref="ch2"/>
          </spine>
        </package>
        """
        let ch1HTML = "<html><body><h1>Chapter One</h1><p>Native macOS EPUB rendering.</p></body></html>"

        let ch2HTML = """
        <html><head><link rel="stylesheet" href="styles/book.css"/></head>
        <body><h1>Chapter Two</h1><img src="plate.png"/>Second chapter.</body></html>
        """
        let zipData = PureSwiftZIPExtractor.createStoredZIP(entries: [
            ("META-INF/container.xml", Data(containerXML.utf8)),
            ("OEBPS/content.opf", Data(opfXML.utf8)),
            ("OEBPS/ch1.xhtml", Data(ch1HTML.utf8)),
            ("OEBPS/chapters/ch2.xhtml", Data(ch2HTML.utf8)),
        ])
        let epubURL = tmpDir.appendingPathComponent("sample.epub")
        try zipData.write(to: epubURL)

        let cacheDir = tmpDir.appendingPathComponent("cache", isDirectory: true)
        let pkg = try EPUBEngine.prepareBook(epubURL: epubURL, sha256: "testsha1", cacheRoot: cacheDir)
        XCTAssertEqual(pkg.title, "Deep Systems Design")
        XCTAssertEqual(pkg.authors, ["Grace Hopper"])
        XCTAssertEqual(pkg.chapters.count, 2)

        let segments = EPUBEngine.extractPlainTextSegments(from: pkg)
        XCTAssertEqual(segments.count, 2)
        XCTAssertTrue(segments[0].text.contains("Native macOS EPUB rendering"))

        let expectedScrollFile = pkg.rootURL.appendingPathComponent("OEBPS/_folia_continuous_scroll_v1.html")
        XCTAssertFalse(FileManager.default.fileExists(atPath: expectedScrollFile.path))
        let scrollFile = try EPUBEngine.prepareContinuousScrollHTML(for: pkg)
        XCTAssertEqual(scrollFile.path, expectedScrollFile.path)
        let scrollHTML = try String(contentsOf: scrollFile, encoding: .utf8)
        XCTAssertTrue(scrollHTML.contains(#"id="folia-chapter-0""#))
        XCTAssertTrue(scrollHTML.contains(#"id="folia-chapter-1""#))
        XCTAssertTrue(scrollHTML.contains(#"href="chapters/styles/book.css""#))
        XCTAssertTrue(scrollHTML.contains(#"src="chapters/plate.png""#))
        XCTAssertEqual(try EPUBEngine.prepareContinuousScrollHTML(for: pkg), scrollFile)
    }

    func testMobiSilentTranscoder() throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("folia_mobi_\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)

        let mobiData = MobiTranscoder.makeMinimalTestMobi(
            title: "Kindle Research Book",
            htmlBody: "<html><body><h1>Part I</h1><p>Hello MOBI world.</p><mbp:pagebreak/><h1>Part II</h1><p>Second chapter content.</p></body></html>"
        )
        let mobiURL = tmpDir.appendingPathComponent("sample.mobi")
        try mobiData.write(to: mobiURL)

        let pkg = try MobiTranscoder.transcode(mobiURL: mobiURL, sha256: "mobisha1", cacheRoot: tmpDir.appendingPathComponent("cache"))
        XCTAssertEqual(pkg.title, "Kindle Research Book")
        XCTAssertEqual(pkg.chapters.count, 2)
        XCTAssertEqual(pkg.chapters[0].title, "Part I")
        XCTAssertEqual(pkg.chapters[1].title, "Part II")
    }

    func testPDFAnnotationApplyAndRemoveSync() throws {
        let pdf = PDFDocument()
        let page = PDFPage()
        pdf.insert(page, at: 0)

        let highlight = AnnotationItem(
            id: "ann-highlight-1",
            documentID: "doc-1",
            kind: .highlight,
            pageIndex: 0,
            bounds: [
                AnnotationRect(x: 40, y: 200, width: 180, height: 14),
                AnnotationRect(x: 40, y: 182, width: 120, height: 14),
            ],
            selectedText: "Multi-line highlight",
            colorHex: "#FFD60A"
        )

        let created = try PDFEngine.applyAnnotation(highlight, to: pdf, persistTo: nil)
        XCTAssertEqual(created.count, 2)
        XCTAssertEqual(page.annotations.count, 2)

        let removed = PDFEngine.removeAnnotation(highlight, from: pdf, persistTo: nil)
        XCTAssertTrue(removed)
        XCTAssertEqual(page.annotations.count, 0)
    }

    func testEditableMarkdownCitationLinkAndLivePreviewHTML() {
        let md = """
        # Reading Notes
        See [My Editable Citation Label](folia://doc/doc-99#p4) and **bold** $E = mc^2$.
        """
        let refs = MarkdownEngine.extractReferences(from: md)
        XCTAssertEqual(refs.count, 1)
        XCTAssertEqual(refs[0].targetKey, "doc-99")
        XCTAssertEqual(refs[0].anchorPage, 4)
        XCTAssertEqual(refs[0].displayText, "My Editable Citation Label")
        XCTAssertNotNil(refs[0].labelRange)

        let html = MarkdownEngine.renderPreviewHTMLBody(from: md)
        XCTAssertTrue(html.contains("<h1>Reading Notes</h1>"))
        XCTAssertTrue(html.contains("class=\"folia-ref\""))
        XCTAssertTrue(html.contains("My Editable Citation Label"))
        XCTAssertTrue(html.contains("<strong>bold</strong>"))
        XCTAssertTrue(html.contains("class=\"math-inline\""))
    }

    func testEPUBCoverSubjectsDescriptionAndOpeningBlurb() throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("folia_epub_meta_\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)

        let containerXML = """
        <?xml version="1.0"?>
        <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
          <rootfiles>
            <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
          </rootfiles>
        </container>
        """
        let opfXML = """
        <?xml version="1.0" encoding="utf-8"?>
        <package xmlns="http://www.idpf.org/2007/opf" version="3.0">
          <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
            <dc:title>Principles of Operating Systems</dc:title>
            <dc:creator>Ada Lovelace</dc:creator>
            <dc:description>A concise treatise on memory isolation, concurrency, and native kernel design.</dc:description>
            <dc:subject>Computer Science</dc:subject>
            <dc:subject>Operating Systems</dc:subject>
          </metadata>
          <manifest>
            <item id="cover-img" href="images/cover.png" media-type="image/png" properties="cover-image"/>
            <item id="ch1" href="ch1.xhtml" media-type="application/xhtml+xml"/>
          </manifest>
          <spine>
            <itemref idref="ch1"/>
          </spine>
        </package>
        """
        let ch1HTML = "<html><body><h1>Chapter 1</h1><p>Modern operating systems coordinate hardware resources cleanly and safely across processes.</p></body></html>"
        let fakePNG = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])

        let zipData = PureSwiftZIPExtractor.createStoredZIP(entries: [
            ("META-INF/container.xml", Data(containerXML.utf8)),
            ("OEBPS/content.opf", Data(opfXML.utf8)),
            ("OEBPS/images/cover.png", fakePNG),
            ("OEBPS/ch1.xhtml", Data(ch1HTML.utf8)),
        ])
        let epubURL = tmpDir.appendingPathComponent("os.epub")
        try zipData.write(to: epubURL)

        let pkg = try EPUBEngine.prepareBook(epubURL: epubURL, sha256: "testsha_meta", cacheRoot: tmpDir.appendingPathComponent("cache"))
        XCTAssertEqual(pkg.description, "A concise treatise on memory isolation, concurrency, and native kernel design.")
        XCTAssertEqual(pkg.subjects, ["Computer Science", "Operating Systems"])
        XCTAssertNotNil(pkg.coverURL)
        XCTAssertTrue(pkg.coverURL?.lastPathComponent == "cover.png")

        let blurbWithDesc = EPUBEngine.extractOpeningBlurb(from: pkg)
        XCTAssertEqual(blurbWithDesc, "A concise treatise on memory isolation, concurrency, and native kernel design.")

        let pkgWithoutDesc = EPUBPackage(
            title: pkg.title,
            authors: pkg.authors,
            publisher: pkg.publisher,
            isbn: pkg.isbn,
            description: nil,
            subjects: pkg.subjects,
            rootDirectoryPath: pkg.rootDirectoryPath,
            opfDirectoryRelativePath: pkg.opfDirectoryRelativePath,
            coverRelativePath: pkg.coverRelativePath,
            chapters: pkg.chapters
        )
        let fallbackBlurb = EPUBEngine.extractOpeningBlurb(from: pkgWithoutDesc)
        XCTAssertNotNil(fallbackBlurb)
        XCTAssertTrue(fallbackBlurb?.contains("Modern operating systems coordinate") == true)

        // Zero-unzip fast shelf extractor must extract cover bytes, subjects, description & chapter count cleanly
        let quickEPUB = EPUBEngine.extractQuickShelfMetadata(epubURL: epubURL)
        XCTAssertNotNil(quickEPUB)
        XCTAssertEqual(quickEPUB?.title, "Principles of Operating Systems")
        XCTAssertEqual(quickEPUB?.authors, ["Ada Lovelace"])
        XCTAssertEqual(quickEPUB?.subjects, ["Computer Science", "Operating Systems"])
        XCTAssertEqual(quickEPUB?.chapterCount, 1)
        XCTAssertEqual(quickEPUB?.coverImageData, fakePNG)

        // Zero-transcode fast MOBI shelf extractor must extract title & opening blurb without full transcode
        let mobiURL = tmpDir.appendingPathComponent("fast.mobi")
        let mobiBytes = MobiTranscoder.makeMinimalTestMobi(
            title: "Fast Shelf Mobi",
            htmlBody: "<html><body><p>Rapid PalmDB inspection extracts book blurb without full transcoding.</p></body></html>"
        )
        try mobiBytes.write(to: mobiURL)
        let quickMobi = MobiTranscoder.extractQuickShelfMetadata(mobiURL: mobiURL)
        XCTAssertNotNil(quickMobi)
        XCTAssertEqual(quickMobi?.title, "Fast Shelf Mobi")
        XCTAssertTrue(quickMobi?.description?.contains("Rapid PalmDB inspection") == true)
    }
}
