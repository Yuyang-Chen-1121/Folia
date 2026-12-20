@testable import FoliaCore
import XCTest

final class FoliaCoreTests: XCTestCase {
    func testStreamingSHA256MatchesDataHash() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("folia_hash_\(UUID().uuidString).bin")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let sample = Data(repeating: 0xAB, count: 2_300_000)
        try sample.write(to: tmp)

        let fileHash = try FileHasher.sha256(of: tmp)
        let dataHash = FileHasher.sha256(of: sample)
        XCTAssertEqual(fileHash, dataHash)
        XCTAssertEqual(fileHash.count, 64)
    }

    func testRenameTemplateEngineChineseAndEnglishTokens() {
        let engine = RenameTemplateEngine()
        let doc = Document(
            title: "Attention Is All You Need: A Transformer Architecture",
            authors: ["Ashish Vaswani", "Noam Shazeer"],
            venue: "NeurIPS",
            year: 2017,
            fileRelPath: "Papers/orig.pdf",
            fileFormat: .pdf,
            sha256: "abc123"
        )

        let renderedCN = engine.renderFilename(for: doc, template: "[年份]_[第一作者]_[短标题]")
        XCTAssertEqual(renderedCN, "2017_Vaswani_Attention_Is_All_You_Need_A.pdf")

        let renderedEN = engine.renderFilename(for: doc, template: "[Year]-[FirstAuthor]-[Venue]")
        XCTAssertEqual(renderedEN, "2017-Vaswani-NeurIPS.pdf")
    }

    func testCitationFormats() {
        let formatter = CitationFormatter()
        let doc = Document(
            citeKey: "vaswani2017attention",
            title: "Attention Is All You Need",
            authors: ["Ashish Vaswani", "Noam Shazeer", "Niki Parmar", "Jakob Uszkoreit"],
            venue: "NeurIPS",
            year: 2017,
            doi: "10.48550/arXiv.1706.03762",
            fileRelPath: "Papers/a.pdf",
            fileFormat: .pdf,
            sha256: "hash1"
        )

        let bib = formatter.format(doc, style: .bibtex)
        XCTAssertTrue(bib.contains("@article{vaswani2017attention,"))
        XCTAssertTrue(bib.contains("doi = {10.48550/arXiv.1706.03762}"))

        let apa = formatter.format(doc, style: .apa)
        XCTAssertTrue(apa.contains("Vaswani, A."))
        XCTAssertTrue(apa.contains("(2017)"))

        let ieee = formatter.format(doc, style: .ieee)
        XCTAssertTrue(ieee.contains("A. Vaswani"))
        XCTAssertTrue(ieee.contains("\"Attention Is All You Need,\""))

        let gbt = formatter.format(doc, style: .gbt7714)
        XCTAssertTrue(gbt.contains("VASWANI A"))
        XCTAssertTrue(gbt.contains("et al"))
        XCTAssertTrue(gbt.contains("[J]"))
    }

    func testNestedTagTreeBuilder() {
        let tags = [
            TagItem(fullPath: "#AI/LLM/RAG", colorHex: "#FF9500"),
            TagItem(fullPath: "AI/LLM/Agents", colorHex: "#34C759"),
            TagItem(fullPath: "Systems/SQLite", colorHex: "#007AFF"),
        ]
        let tree = TagTreeNode.buildTree(from: tags)
        XCTAssertEqual(tree.count, 2)
        let aiNode = tree.first { $0.name == "AI" }
        XCTAssertEqual(aiNode?.children.first?.name, "LLM")
        XCTAssertEqual(aiNode?.children.first?.children.count, 2)
    }

    func testCJKTokenizerQueryGeneration() {
        let indexed = CJKTokenizer.indexableText("深度学习与LLM检索增强")
        XCTAssertTrue(indexed.contains("深 度 学 习 与 LLM 检 索 增 强"))

        let query = CJKTokenizer.buildFTSQuery(from: "深度学习 RAG")
        XCTAssertEqual(query, "\"深 度 学 习\" AND RAG*")
    }

    func testSpectrumColorModesAndThemeSkinDefault() throws {
        XCTAssertEqual(AppThemeMode.allCases.count, 13)
        XCTAssertEqual(AppThemeMode.allCases.first, .multicolor)
        XCTAssertEqual(AppThemeMode.allCases.last, .ink)

        let defaults = FoliaSettings()
        XCTAssertEqual(defaults.themeMode, .multicolor)
        XCTAssertFalse(defaults.themeSkinEnabled)

        // Legacy saved theme values migrate cleanly
        let legacyInk = try JSONDecoder().decode(AppThemeMode.self, from: Data("\"eink\"".utf8))
        XCTAssertEqual(legacyInk, .ink)
        let legacyParchment = try JSONDecoder().decode(AppThemeMode.self, from: Data("\"parchment\"".utf8))
        XCTAssertEqual(legacyParchment, .ochre)
        let legacyAmbient = try JSONDecoder().decode(AppThemeMode.self, from: Data("\"ambient\"".utf8))
        XCTAssertEqual(legacyAmbient, .multicolor)
    }
}
