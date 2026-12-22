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

        let start = CFAbsoluteTimeGetCurrent()
        let html = MarkdownEngine.renderPreviewHTMLBody(from: md)
        let elapsed = CFAbsoluteTimeGetCurrent() - start
        XCTAssertLessThan(elapsed, 0.1, "Markdown HTML rendering should be linear-time (<100ms), got \(elapsed)s")
        XCTAssertTrue(html.contains("<h1 id=\"reading-notes\">Reading Notes</h1>"))
        XCTAssertTrue(html.contains("class=\"folia-ref\""))
        XCTAssertTrue(html.contains("My Editable Citation Label"))
        XCTAssertTrue(html.contains("<strong>bold</strong>"))
        XCTAssertTrue(html.contains("class=\"math-inline\""))
    }

    func testEmbeddedHTMLGFMAlertsAndSanitizationInMarkdownPreview() {
        let md = """
        <div align="center">
          <picture>
            <source media="(prefers-color-scheme: dark)" srcset="assets/brand_dark.png">
            <img src="assets/brand.png" width="92" height="92" alt="Folia">
          </picture>

          <h1>Folia</h1>

          <p><strong>macOS 原生文献、电子书与笔记工作台</strong></p>

          <p>
            <a href="https://github.com/Yuyang-Chen-1121/Folia/releases"><img src="https://img.shields.io/badge/Release-v1.0.1-1f6feb?style=flat-square&logo=apple" alt="v1.0.1"></a>
            <a href="LICENSE"><img src="https://img.shields.io/badge/License-Apache--2.0-2ea44f?style=flat-square" alt="Apache-2.0"></a>
          </p>

          <p>
            <strong><a href="#下载与安装">下载安装</a></strong> ·
            <a href="#快捷键与源码构建">快捷键与源码</a>
          </p>
        </div>

        <p align="center">
          <img src="assets/readme/workspace.webp" width="1120" loading="lazy" alt="Workspace">
        </p>

        <!-- hidden build comment -->

        ## 下载与安装

        - 按 <kbd>⇧</kbd><kbd>⌘</kbd><kbd>N</kbd> 新建笔记，保留 `<div>` 代码字面量与 Array<String> 泛型，以及 <sub>下标</sub> &nbsp;。

        > [!NOTE]
        > 首次打开若遇拦截，前往「**系统设置**」允许即可。

        ## 快捷键与源码构建

        <details>
        <summary>⌨️ 常用快捷键</summary>
        <br>

        | 快捷键 | 功能 |
        | :---: | ---: |
        | <kbd>⌘</kbd><kbd>\\\\</kbd> | 切换侧边栏 |
        | <kbd>⌘</kbd><kbd>\\</kbd> | 单反斜杠键帽 |

        ```bash
        bash Scripts/test.sh
        ```

        </details>

        <div align="center">
          <a href="https://example.com/releases">Releases</a> ·
          <a href="LICENSE">Apache-2.0 License</a>
        </div>

        <script>alert('xss')</script>
        <iframe src="https://evil.example"></iframe>
        <img src="ok.png" onerror="alert(1)" alt="safe">
        <a href="javascript:alert(1)">bad-link</a>
        <span style="color: #007aff">good-span</span>
        <span style="background: url(https://evil.example)">stripped-style</span>
        """

        // Outline extracts both HTML <h1> and Markdown ## headings
        let headings = MarkdownEngine.extractHeadings(from: md)
        XCTAssertEqual(headings.map(\.title), ["Folia", "下载与安装", "快捷键与源码构建"])
        XCTAssertEqual(headings[0].level, 1)

        let start = CFAbsoluteTimeGetCurrent()
        let html = MarkdownEngine.renderPreviewHTMLBody(from: md)
        let elapsed = CFAbsoluteTimeGetCurrent() - start
        XCTAssertLessThan(elapsed, 0.1, "Markdown HTML rendering should be linear-time (<100ms), got \(elapsed)s")

        // Hero HTML container, <picture>, <source>, <img>, headings with anchor IDs
        XCTAssertTrue(html.contains(#"<div align="center">"#))
        XCTAssertTrue(html.contains("<picture>"))
        XCTAssertTrue(html.contains(#"<source media="(prefers-color-scheme: dark)" srcset="assets/brand_dark.png" />"#))
        XCTAssertTrue(html.contains(#"<img src="assets/brand.png" width="92" height="92" alt="Folia" />"#))
        XCTAssertTrue(html.contains(#"<h1 id="folia">Folia</h1>"#))
        XCTAssertTrue(html.contains(#"<h2 id="下载与安装">下载与安装</h2>"#))
        XCTAssertTrue(html.contains(#"<h2 id="快捷键与源码构建">快捷键与源码构建</h2>"#))
        XCTAssertTrue(html.contains(#"<p align="center">"#))
        XCTAssertTrue(html.contains(#"src="assets/readme/workspace.webp""#))
        XCTAssertTrue(html.contains(#"loading="lazy""#))

        // Multi-line HTML <p> and inline HTML cluster inside <div> must NOT inject <br /> between horizontal items
        XCTAssertFalse(html.contains("下载安装</a></strong> ·<br />"))
        XCTAssertFalse(html.contains("Releases</a> ·<br />"))

        // Inline HTML elements & Markdown backslash escapes
        XCTAssertTrue(html.contains("<kbd>⇧</kbd><kbd>⌘</kbd><kbd>N</kbd>"))
        XCTAssertTrue(html.contains("<kbd>\\</kbd>"))
        XCTAssertTrue(html.contains("<sub>下标</sub>"))
        XCTAssertTrue(html.contains("&nbsp;"))

        // Code spans and non-HTML generics remain safely escaped
        XCTAssertTrue(html.contains("<code>&lt;div&gt;</code>"))
        XCTAssertTrue(html.contains("Array&lt;String&gt;"))

        // HTML comments are stripped
        XCTAssertFalse(html.contains("hidden build comment"))

        // GitHub Alert callout renders cleanly
        XCTAssertTrue(html.contains(#"class="gh-alert gh-alert-note""#))
        XCTAssertTrue(html.contains("<strong>系统设置</strong>"))

        // <details> recursively renders Markdown GFM table (with alignments) and fenced bash code block
        XCTAssertTrue(html.contains("<details>"))
        XCTAssertTrue(html.contains("<summary>⌨️ 常用快捷键</summary>"))
        XCTAssertTrue(html.contains(#"<th style="text-align:center">快捷键</th>"#))
        XCTAssertTrue(html.contains(#"<td style="text-align:right">切换侧边栏</td>"#))
        XCTAssertTrue(html.contains(#"<div class="code-lang">bash</div>"#))
        XCTAssertTrue(html.contains("bash Scripts/test.sh"))

        // Security / XSS sanitization
        XCTAssertFalse(html.contains("<script"))
        XCTAssertFalse(html.contains("alert('xss')"))
        XCTAssertFalse(html.contains("<iframe"))
        XCTAssertFalse(html.contains("onerror"))
        XCTAssertFalse(html.contains("javascript:"))
        XCTAssertTrue(html.contains(#"<img src="ok.png" alt="safe" />"#))
        XCTAssertTrue(html.contains(#"<span style="color: #007aff">good-span</span>"#))
        XCTAssertFalse(html.contains("evil.example"))

        // Zero raw HTML tags accidentally escaped
        for forbidden in ["&lt;div ", "&lt;picture", "&lt;source", "&lt;img ", "&lt;kbd&gt;", "&lt;details&gt;", "&lt;summary&gt;", "&lt;sub&gt;", "&lt;p "] {
            XCTAssertFalse(html.contains(forbidden), "Found unexpectedly escaped HTML token: \(forbidden)")
        }

        // Also validate the repository's actual README.md end-to-end when present on disk
        let repoREADME = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // FoliaReaderTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // FoliaKit
            .deletingLastPathComponent() // Packages
            .deletingLastPathComponent() // Repo root
            .appendingPathComponent("README.md")
        if let readmeText = try? String(contentsOf: repoREADME, encoding: .utf8) {
            let readmeStart = CFAbsoluteTimeGetCurrent()
            let readmeHTML = MarkdownEngine.renderPreviewHTMLBody(from: readmeText)
            XCTAssertLessThan(CFAbsoluteTimeGetCurrent() - readmeStart, 0.1)
            XCTAssertTrue(readmeHTML.contains(#"<div align="center">"#))
            XCTAssertTrue(readmeHTML.contains("<picture>"))
            XCTAssertTrue(readmeHTML.contains(#"<h1 id="folia">Folia</h1>"#))
            XCTAssertTrue(readmeHTML.contains(#"<h2 id="下载与安装">下载与安装</h2>"#))
            XCTAssertTrue(readmeHTML.contains(#"class="gh-alert gh-alert-note""#))
            XCTAssertTrue(readmeHTML.contains("<details>"))
            XCTAssertTrue(readmeHTML.contains("<kbd>\\</kbd>"))
            XCTAssertFalse(readmeHTML.contains("&lt;div"))
            XCTAssertFalse(readmeHTML.contains("&lt;picture"))
            XCTAssertFalse(readmeHTML.contains("&lt;img"))
            XCTAssertFalse(readmeHTML.contains("&lt;kbd"))
            XCTAssertFalse(readmeHTML.contains("&lt;details"))
            XCTAssertFalse(readmeHTML.contains("&lt;summary"))
            XCTAssertFalse(readmeHTML.contains("&lt;p "))
        }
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

    func testEPUBHTMLCharsetInjectionAndGBKTranscodingPreventsMojibake() throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("folia_epub_enc_\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)

        let containerXML = """
        <?xml version="1.0" encoding="UTF-8"?>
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
            <dc:title>龙族全套测试</dc:title>
            <dc:creator>江南</dc:creator>
          </metadata>
          <manifest>
            <item id="ch1" href="text00000.html" media-type="application/xhtml+xml"/>
            <item id="ch2" href="text00001.html" media-type="application/xhtml+xml"/>
            <item id="ch3" href="text00002.html" media-type="application/xhtml+xml"/>
            <item id="ch4" href="chapter4.xhtml" media-type="application/xhtml+xml"/>
          </manifest>
          <spine>
            <itemref idref="ch1"/>
            <itemref idref="ch2"/>
            <itemref idref="ch3"/>
            <itemref idref="ch4"/>
          </spine>
        </package>
        """

        // 1. Exact Longzu / Epubor pattern: .html UTF-8 with empty <head><title></title></head>, no BOM, no <meta charset>
        let ch1UTF8NoMeta = """
        <!DOCTYPE html PUBLIC "-//W3C//DTD XHTML 1.0 Strict//EN" "http://www.w3.org/TR/xhtml1/DTD/xhtml1-strict.dtd"><html xmlns="http://www.w3.org/1999/xhtml">
        <head><title></title>
        </head>
        <body><p><b>丛　书　目　录</b> 龙族Ⅰ·火之晨曦，这是一段用于测试中文编码完整性、无 meta charset 声明的旧版 EPUB 章节正文内容，确保书架简介与正文均无乱码。</p></body>
        </html>
        """

        // 2. .html with XML declaration only (ignored by HTML5 parser in WKWebView!)
        let ch2XMLDeclOnly = """
        <?xml version="1.0" encoding="utf-8"?>
        <html><head><title>三国志</title></head><body><p>统一与分裂——中国历史的启示。</p></body></html>
        """

        // 3. GB18030 / GB2312 encoded .html chapter
        let ch3GBKString = """
        <html><head><meta http-equiv="Content-Type" content="text/html; charset=gb2312" /><title>旧版章节</title></head><body><p>卡塞尔学院与青铜与火之王。</p></body></html>
        """
        let ch3GBKData = try XCTUnwrap(ch3GBKString.data(using: DetectedTextEncoding.gb18030.stringEncoding))

        // 4. Standard UTF-8 .xhtml chapter (should remain untouched)
        let ch4XHTML = """
        <?xml version="1.0" encoding="utf-8"?>
        <html xmlns="http://www.w3.org/1999/xhtml"><head><title>XHTML</title></head><body><p>标准 XHTML 章节内容。</p></body></html>
        """

        let zipData = PureSwiftZIPExtractor.createStoredZIP(entries: [
            ("META-INF/container.xml", Data(containerXML.utf8)),
            ("OEBPS/content.opf", Data(opfXML.utf8)),
            ("OEBPS/text00000.html", Data(ch1UTF8NoMeta.utf8)),
            ("OEBPS/text00001.html", Data(ch2XMLDeclOnly.utf8)),
            ("OEBPS/text00002.html", ch3GBKData),
            ("OEBPS/chapter4.xhtml", Data(ch4XHTML.utf8)),
        ])
        let epubURL = tmpDir.appendingPathComponent("longzu_encoding_test.epub")
        try zipData.write(to: epubURL)

        // Pre-seed a stale v2 cache manifest to verify v3 cache upgrade automatically normalizes existing cached books
        let cacheRoot = tmpDir.appendingPathComponent("cache", isDirectory: true)
        let staleDir = cacheRoot.appendingPathComponent("sha_longzu_test", isDirectory: true)
        try FileManager.default.createDirectory(at: staleDir, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: staleDir.appendingPathComponent(".folia_epub_package_v2.json"))

        let pkg = try EPUBEngine.prepareBook(epubURL: epubURL, sha256: "sha_longzu_test", cacheRoot: cacheRoot)
        XCTAssertEqual(pkg.chapters.count, 4)
        XCTAssertTrue(FileManager.default.fileExists(atPath: staleDir.appendingPathComponent(".folia_epub_package_v3.json").path))

        // Verify chapter 1 (.html without meta charset) now declares <meta charset="utf-8" /> within first 1024 bytes
        let cachedCh1 = try String(contentsOf: pkg.chapterURL(for: pkg.chapters[0]), encoding: .utf8)
        XCTAssertTrue(cachedCh1.contains(#"<head><meta charset="utf-8" /><title></title>"#))
        XCTAssertTrue(cachedCh1.contains("龙族Ⅰ·火之晨曦"))
        let ch1HeadBytes = Data(cachedCh1.utf8).prefix(1024)
        XCTAssertTrue(String(decoding: ch1HeadBytes, as: UTF8.self).contains(#"charset="utf-8""#))

        // Verify chapter 2 (.html with only <?xml?>) also received <meta charset="utf-8" />
        let cachedCh2 = try String(contentsOf: pkg.chapterURL(for: pkg.chapters[1]), encoding: .utf8)
        XCTAssertTrue(cachedCh2.contains(#"<meta charset="utf-8" />"#))
        XCTAssertTrue(cachedCh2.contains("统一与分裂"))

        // Verify chapter 3 (GB2312 bytes) was transcoded to UTF-8 and charset header rewritten from gb2312 -> utf-8
        let cachedCh3 = try String(contentsOf: pkg.chapterURL(for: pkg.chapters[2]), encoding: .utf8)
        XCTAssertTrue(cachedCh3.contains("卡塞尔学院与青铜与火之王"))
        XCTAssertTrue(cachedCh3.lowercased().contains("charset=utf-8"))
        XCTAssertFalse(cachedCh3.lowercased().contains("gb2312"))

        // Verify chapter 4 (already UTF-8 .xhtml) stayed untouched
        let cachedCh4 = try String(contentsOf: pkg.chapterURL(for: pkg.chapters[3]), encoding: .utf8)
        XCTAssertEqual(cachedCh4, ch4XHTML)

        // Verify FTS5 plain-text extraction, quick shelf metadata, and continuous scroll HTML all preserve Chinese cleanly
        let segments = EPUBEngine.extractPlainTextSegments(from: pkg)
        XCTAssertTrue(segments.contains { $0.text.contains("龙族Ⅰ·火之晨曦") })
        XCTAssertTrue(segments.contains { $0.text.contains("卡塞尔学院与青铜与火之王") })

        let scrollURL = try EPUBEngine.prepareContinuousScrollHTML(for: pkg)
        let scrollHTML = try String(contentsOf: scrollURL, encoding: .utf8)
        XCTAssertTrue(scrollHTML.contains("龙族Ⅰ·火之晨曦"))
        XCTAssertTrue(scrollHTML.contains("卡塞尔学院与青铜与火之王"))

        let quickMeta = EPUBEngine.extractQuickShelfMetadata(epubURL: epubURL)
        XCTAssertEqual(quickMeta?.title, "龙族全套测试")
        XCTAssertTrue(quickMeta?.description?.contains("龙族Ⅰ·火之晨曦") == true)
    }
}
