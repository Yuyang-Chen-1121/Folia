import AppKit
import FoliaCore
import Foundation

public struct MarkdownHeading: Identifiable, Hashable, Sendable {
    public let id: String
    public let level: Int
    public let title: String
    public let lineNumber: Int
    public let characterOffset: Int

    public init(level: Int, title: String, lineNumber: Int, characterOffset: Int) {
        self.id = "\(lineNumber):\(characterOffset):\(title)"
        self.level = level
        self.title = title
        self.lineNumber = lineNumber
        self.characterOffset = characterOffset
    }
}

public struct ParsedDocumentReference: Hashable, Sendable {
    public let rawSyntax: String
    public let displayText: String?
    public let targetKey: String
    public let anchorPage: Int?
    public let range: NSRange
    public let labelRange: NSRange?

    public init(
        rawSyntax: String,
        displayText: String? = nil,
        targetKey: String,
        anchorPage: Int?,
        range: NSRange,
        labelRange: NSRange? = nil
    ) {
        self.rawSyntax = rawSyntax
        self.displayText = displayText
        self.targetKey = targetKey
        self.anchorPage = anchorPage
        self.range = range
        self.labelRange = labelRange
    }
}

public enum CodeTokenKind: Sendable {
    case keyword
    case string
    case comment
    case number
    case typeName
}

public enum MarkdownEngine {
    // MARK: - Outline Extraction

    public static func extractHeadings(from text: String) -> [MarkdownHeading] {
        var headings: [MarkdownHeading] = []
        var lineNumber = 1
        var offset = 0
        var insideFence = false
        let htmlHeadingRegex = try? NSRegularExpression(pattern: #"(?i)^<h([1-6])(?:\s+[^>]*)?>(.*?)</h\1>\s*$"#)
        let stripTagsRegex = try? NSRegularExpression(pattern: #"<[^>]+>"#)

        let lines = text.components(separatedBy: "\n")
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                insideFence.toggle()
            } else if !insideFence, trimmed.hasPrefix("#") {
                let hashes = trimmed.prefix { $0 == "#" }
                let level = hashes.count
                if (1...6).contains(level) {
                    let afterHashes = trimmed.dropFirst(level)
                    if afterHashes.first == " " {
                        let title = afterHashes.trimmingCharacters(in: .whitespaces)
                        if !title.isEmpty {
                            headings.append(MarkdownHeading(
                                level: level,
                                title: title,
                                lineNumber: lineNumber,
                                characterOffset: offset
                            ))
                        }
                    }
                }
            } else if !insideFence, trimmed.hasPrefix("<"), let regex = htmlHeadingRegex {
                let ns = trimmed as NSString
                if let match = regex.firstMatch(in: trimmed, range: NSRange(location: 0, length: ns.length)),
                   let level = Int(ns.substring(with: match.range(at: 1))) {
                    var inner = ns.substring(with: match.range(at: 2))
                    if let strip = stripTagsRegex {
                        inner = strip.stringByReplacingMatches(
                            in: inner,
                            range: NSRange(location: 0, length: (inner as NSString).length),
                            withTemplate: ""
                        )
                    }
                    let title = inner.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !title.isEmpty {
                        headings.append(MarkdownHeading(
                            level: level,
                            title: title,
                            lineNumber: lineNumber,
                            characterOffset: offset
                        ))
                    }
                }
            }
            offset += (line as NSString).length + 1
            lineNumber += 1
        }
        return headings
    }

    // MARK: - Bidirectional Link Syntax Parsing
    // Supports:
    // 1. Editable Markdown links: [Any Editable Label](folia://doc/targetKey#p12)
    // 2. Wiki-style links: [[target]], [[target#p12]], [[target#p12|Editable Label]]
    // 3. Cite syntax: cite:key, cite:key@p12

    public static func extractReferences(from text: String) -> [ParsedDocumentReference] {
        var refs: [ParsedDocumentReference] = []
        let nsText = text as NSString
        let fullRange = NSRange(location: 0, length: nsText.length)

        // 1. Editable Markdown Folia reference links: [Editable Label](folia://doc/key#p12)
        if let mdLinkRegex = try? NSRegularExpression(pattern: #"\[([^\[\]\n]+)\]\(folia://doc/([^\)#\s]+?)(?:#p?(\d+))?\)"#) {
            for match in mdLinkRegex.matches(in: text, range: fullRange) {
                let raw = nsText.substring(with: match.range)
                let labelRange = match.range(at: 1)
                let label = nsText.substring(with: labelRange)
                let target = nsText.substring(with: match.range(at: 2)).trimmingCharacters(in: .whitespaces)
                var page: Int?
                if match.range(at: 3).location != NSNotFound {
                    page = Int(nsText.substring(with: match.range(at: 3)))
                }
                if !target.isEmpty {
                    refs.append(ParsedDocumentReference(
                        rawSyntax: raw,
                        displayText: label,
                        targetKey: target,
                        anchorPage: page,
                        range: match.range,
                        labelRange: labelRange
                    ))
                }
            }
        }

        // 2. Wiki-style links: [[target]] or [[target#p12]] or [[target#p12|Custom Label]]
        if let wikiRegex = try? NSRegularExpression(pattern: #"\[\[([^\[\]#\|]+?)(?:#p?(\d+))?(?:\|([^\[\]]+))?\]\]"#) {
            for match in wikiRegex.matches(in: text, range: fullRange) {
                let raw = nsText.substring(with: match.range)
                let target = nsText.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespaces)
                var page: Int?
                if match.range(at: 2).location != NSNotFound {
                    page = Int(nsText.substring(with: match.range(at: 2)))
                }
                var label: String?
                var labelRange: NSRange?
                if match.range(at: 3).location != NSNotFound {
                    labelRange = match.range(at: 3)
                    label = nsText.substring(with: match.range(at: 3))
                }
                if !target.isEmpty {
                    refs.append(ParsedDocumentReference(
                        rawSyntax: raw,
                        displayText: label,
                        targetKey: target,
                        anchorPage: page,
                        range: match.range,
                        labelRange: labelRange
                    ))
                }
            }
        }

        // 3. Cite syntax: cite:key or cite:key@p12
        if let citeRegex = try? NSRegularExpression(pattern: #"\bcite:([A-Za-z0-9_\-\.]+)(?:@p?(\d+))?"#) {
            for match in citeRegex.matches(in: text, range: fullRange) {
                let raw = nsText.substring(with: match.range)
                let key = nsText.substring(with: match.range(at: 1))
                var page: Int?
                if match.range(at: 2).location != NSNotFound {
                    page = Int(nsText.substring(with: match.range(at: 2)))
                }
                refs.append(ParsedDocumentReference(
                    rawSyntax: raw,
                    displayText: nil,
                    targetKey: key,
                    anchorPage: page,
                    range: match.range,
                    labelRange: nil
                ))
            }
        }

        return refs.sorted { $0.range.location < $1.range.location }
    }

    // MARK: - Local Asset Archival for Drag/Paste Images

    public static func archiveImage(
        data: Data,
        fileExtension: String = "png",
        libraryPaths: LibraryPaths
    ) throws -> String {
        try libraryPaths.ensureDirectoriesExist()
        let ext = fileExtension.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        let safeExt = ext.isEmpty ? "png" : ext
        let df = DateFormatter()
        df.dateFormat = "yyyyMMdd_HHmmss"
        let baseName = "img_\(df.string(from: Date()))"
        var candidate = libraryPaths.assetsURL.appendingPathComponent("\(baseName).\(safeExt)")
        var suffix = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = libraryPaths.assetsURL.appendingPathComponent("\(baseName)_\(suffix).\(safeExt)")
            suffix += 1
        }
        try data.write(to: candidate, options: .atomic)
        return "assets/\(candidate.lastPathComponent)"
    }

    public static func archiveImage(from sourceURL: URL, libraryPaths: LibraryPaths) throws -> String {
        let data = try Data(contentsOf: sourceURL)
        return try archiveImage(data: data, fileExtension: sourceURL.pathExtension, libraryPaths: libraryPaths)
    }

    // MARK: - Native Lightweight LaTeX Math Renderer

    private static let latexSymbols: [(String, String)] = [
        ("\\alpha", "α"), ("\\beta", "β"), ("\\gamma", "γ"), ("\\delta", "δ"),
        ("\\epsilon", "ε"), ("\\varepsilon", "ε"), ("\\zeta", "ζ"), ("\\eta", "η"),
        ("\\theta", "θ"), ("\\iota", "ι"), ("\\kappa", "κ"), ("\\lambda", "λ"),
        ("\\mu", "μ"), ("\\nu", "ν"), ("\\xi", "ξ"), ("\\pi", "π"),
        ("\\rho", "ρ"), ("\\sigma", "σ"), ("\\tau", "τ"), ("\\upsilon", "υ"),
        ("\\phi", "φ"), ("\\varphi", "φ"), ("\\chi", "χ"), ("\\psi", "ψ"), ("\\omega", "ω"),
        ("\\Gamma", "Γ"), ("\\Delta", "Δ"), ("\\Theta", "Θ"), ("\\Lambda", "Λ"),
        ("\\Xi", "Ξ"), ("\\Pi", "Π"), ("\\Sigma", "Σ"), ("\\Phi", "Φ"),
        ("\\Psi", "Ψ"), ("\\Omega", "Ω"),
        ("\\sum", "∑"), ("\\prod", "∏"), ("\\int", "∫"), ("\\oint", "∮"),
        ("\\partial", "∂"), ("\\nabla", "∇"), ("\\infty", "∞"), ("\\pm", "±"),
        ("\\mp", "∓"), ("\\times", "×"), ("\\cdot", "·"), ("\\div", "÷"),
        ("\\neq", "≠"), ("\\ne", "≠"), ("\\leq", "≤"), ("\\le", "≤"),
        ("\\geq", "≥"), ("\\ge", "≥"), ("\\approx", "≈"), ("\\equiv", "≡"),
        ("\\sim", "∼"), ("\\propto", "∝"), ("\\in", "∈"), ("\\notin", "∉"),
        ("\\subset", "⊂"), ("\\subseteq", "⊆"), ("\\cup", "∪"), ("\\cap", "∩"),
        ("\\emptyset", "∅"), ("\\forall", "∀"), ("\\exists", "∃"),
        ("\\rightarrow", "→"), ("\\to", "→"), ("\\leftarrow", "←"), ("\\leftrightarrow", "↔"),
        ("\\Rightarrow", "⇒"), ("\\Leftarrow", "⇐"), ("\\Leftrightarrow", "⇔"), ("\\iff", "⇔"),
        ("\\ldots", "…"), ("\\cdots", "⋯"), ("\\dots", "…"),
        ("\\mathbb{R}", "ℝ"), ("\\mathbb{N}", "ℕ"), ("\\mathbb{Z}", "ℤ"), ("\\mathbb{E}", "𝔼"),
        ("\\mathbb{C}", "ℂ"), ("\\mathbb{P}", "ℙ"),
    ]

    private static let superscripts: [Character: Character] = [
        "0": "⁰", "1": "¹", "2": "²", "3": "³", "4": "⁴",
        "5": "⁵", "6": "⁶", "7": "⁷", "8": "⁸", "9": "⁹",
        "+": "⁺", "-": "⁻", "=": "⁼", "(": "⁽", ")": "⁾",
        "n": "ⁿ", "i": "ⁱ", "T": "ᵀ", "k": "ᵏ",
    ]

    private static let subscripts: [Character: Character] = [
        "0": "₀", "1": "₁", "2": "₂", "3": "₃", "4": "₄",
        "5": "₅", "6": "₆", "7": "₇", "8": "₈", "9": "₉",
        "+": "₊", "-": "₋", "=": "₌", "(": "₍", ")": "₎",
        "a": "ₐ", "e": "ₑ", "i": "ᵢ", "j": "ⱼ", "k": "ₖ",
        "m": "ₘ", "n": "ₙ", "o": "ₒ", "p": "ₚ", "t": "ₜ", "x": "ₓ",
    ]

    public static func renderLaTeXUnicode(_ rawExpr: String) -> String {
        var expr = rawExpr.trimmingCharacters(in: .whitespacesAndNewlines)

        // Transform \frac{a}{b} -> (a)/(b)
        if let fracRegex = try? NSRegularExpression(pattern: #"\\frac\{([^{}]+)\}\{([^{}]+)\}"#) {
            for _ in 0..<4 {
                let ns = expr as NSString
                let range = NSRange(location: 0, length: ns.length)
                let matches = fracRegex.matches(in: expr, range: range)
                if matches.isEmpty { break }
                var mutable = expr
                for m in matches.reversed() {
                    let num = ns.substring(with: m.range(at: 1))
                    let den = ns.substring(with: m.range(at: 2))
                    if let r = Range(m.range, in: mutable) {
                        mutable.replaceSubrange(r, with: "(\(num))/(\(den))")
                    }
                }
                expr = mutable
            }
        }

        // Transform \sqrt{x} -> √(x)
        if let sqrtRegex = try? NSRegularExpression(pattern: #"\\sqrt\{([^{}]+)\}"#) {
            expr = sqrtRegex.stringByReplacingMatches(
                in: expr,
                range: NSRange(expr.startIndex..<expr.endIndex, in: expr),
                withTemplate: "√($1)"
            )
        }

        // Replace named symbols
        for (command, symbol) in latexSymbols {
            expr = expr.replacingOccurrences(of: command, with: symbol)
        }

        // Convert ^{...} and ^x superscripts
        expr = convertScript(expr, marker: "^", table: superscripts)
        expr = convertScript(expr, marker: "_", table: subscripts)

        // Remove leftover formatting wrappers like \text{...}, \mathrm{...}, \mathbf{...}
        if let wrapRegex = try? NSRegularExpression(pattern: #"\\(?:text|mathrm|mathbf|mathit|mathcal|operatorname)\{([^{}]*)\}"#) {
            expr = wrapRegex.stringByReplacingMatches(
                in: expr,
                range: NSRange(expr.startIndex..<expr.endIndex, in: expr),
                withTemplate: "$1"
            )
        }

        return expr.replacingOccurrences(of: "\\left", with: "")
            .replacingOccurrences(of: "\\right", with: "")
            .replacingOccurrences(of: "\\,", with: " ")
            .replacingOccurrences(of: "\\;", with: " ")
    }

    private static func convertScript(_ input: String, marker: String, table: [Character: Character]) -> String {
        let escaped = NSRegularExpression.escapedPattern(for: marker)
        let pattern = "\(escaped)(?:\\{([^{}]+)\\}|([A-Za-z0-9]))"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return input }
        var output = input
        let ns = output as NSString
        let matches = regex.matches(in: output, range: NSRange(location: 0, length: ns.length))
        for match in matches.reversed() {
            let groupRange = match.range(at: 1).location != NSNotFound ? match.range(at: 1) : match.range(at: 2)
            let content = ns.substring(with: groupRange)
            let mapped = String(content.map { table[$0] ?? $0 })
            if mapped != content, let r = Range(match.range, in: output) {
                output.replaceSubrange(r, with: mapped)
            }
        }
        return output
    }

    // MARK: - Code Block Syntax Highlighting

    public static func syntaxHighlight(code: String, language: String?) -> [(NSRange, CodeTokenKind)] {
        let nsCode = code as NSString
        let fullRange = NSRange(location: 0, length: nsCode.length)
        var tokens: [(NSRange, CodeTokenKind)] = []

        let keywords = #"\b(?:func|let|var|struct|class|enum|actor|protocol|import|return|if|else|guard|for|while|switch|case|default|try|catch|throw|throws|async|await|public|private|internal|static|def|from|as|with|yield|lambda|None|True|False|const|function|export|interface|type|SELECT|FROM|WHERE|INSERT|UPDATE|DELETE|CREATE|TABLE|JOIN|ORDER|BY|LIMIT)\b"#
        let types = #"\b[A-Z][A-Za-z0-9_]*\b"#
        let numbers = #"\b\d+(?:\.\d+)?\b"#
        let strings = #""(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'"#
        let comments = #"//[^\n]*|#[^\n]*|/\*[\s\S]*?\*/"#

        let rules: [(String, CodeTokenKind)] = [
            (types, .typeName),
            (numbers, .number),
            (keywords, .keyword),
            (strings, .string),
            (comments, .comment),
        ]

        for (pattern, kind) in rules {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            for match in regex.matches(in: code, range: fullRange) {
                tokens.append((match.range, kind))
            }
        }
        return tokens
    }

    // MARK: - Pure-Swift Live Preview HTML Renderer (Zero Third-Party Dependencies)

    private static let allowedHTMLTags: Set<String> = [
        "a", "abbr", "address", "article", "aside", "audio",
        "b", "bdi", "bdo", "blockquote", "br",
        "caption", "center", "cite", "code", "col", "colgroup",
        "data", "dd", "del", "details", "dfn", "div", "dl", "dt",
        "em", "figcaption", "figure", "font", "footer",
        "h1", "h2", "h3", "h4", "h5", "h6", "header", "hr",
        "i", "img", "ins", "kbd", "li",
        "main", "mark", "nav", "ol", "p", "picture", "pre",
        "q", "rp", "rt", "ruby",
        "s", "samp", "section", "small", "source", "span", "strike", "strong", "sub", "summary", "sup",
        "table", "tbody", "td", "tfoot", "th", "thead", "time", "tr", "tt",
        "u", "ul", "var", "video", "wbr",
    ]

    private static let dangerousHTMLTags: Set<String> = [
        "script", "style", "iframe", "object", "embed", "applet", "noscript",
        "form", "input", "button", "textarea", "select", "option", "meta", "link", "base",
    ]

    private static let dangerousBlockHTMLTags: Set<String> = [
        "script", "style", "iframe", "object", "applet", "noscript", "form",
    ]

    private static let voidHTMLTags: Set<String> = [
        "br", "hr", "img", "source", "wbr", "col",
    ]

    private static let containerHTMLTags: Set<String> = [
        "div", "details", "section", "article", "aside", "header", "footer", "main", "nav", "figure", "center",
    ]

    private static let rawBlockHTMLTags: Set<String> = [
        "picture", "p", "table", "thead", "tbody", "tfoot", "tr", "th", "td",
        "h1", "h2", "h3", "h4", "h5", "h6",
        "ul", "ol", "li", "dl", "dt", "dd",
        "blockquote", "pre", "summary", "figcaption", "address",
    ]

    private static let globalSafeAttributes: Set<String> = [
        "id", "class", "title", "dir", "lang", "align", "valign",
        "width", "height", "style", "role", "tabindex", "hidden",
    ]

    private static let tagSpecificSafeAttributes: [String: Set<String>] = [
        "a": ["href", "target", "rel", "name"],
        "img": ["src", "srcset", "sizes", "alt", "loading", "decoding", "border", "hspace", "vspace"],
        "source": ["src", "srcset", "media", "type", "sizes"],
        "details": ["open"],
        "td": ["colspan", "rowspan", "headers", "scope", "bgcolor", "nowrap"],
        "th": ["colspan", "rowspan", "headers", "scope", "bgcolor", "nowrap"],
        "col": ["span"],
        "colgroup": ["span"],
        "ol": ["start", "type", "reversed"],
        "li": ["value"],
        "blockquote": ["cite"],
        "q": ["cite"],
        "del": ["cite", "datetime"],
        "ins": ["cite", "datetime"],
        "time": ["datetime"],
        "font": ["color", "face", "size"],
        "table": ["border", "cellpadding", "cellspacing", "bgcolor"],
        "video": ["src", "controls", "poster", "preload", "loop", "muted", "playsinline"],
        "audio": ["src", "controls", "preload", "loop", "muted"],
    ]

    private static let urlAttributes: Set<String> = ["href", "src", "poster", "cite"]

    public static func headingSlug(from rawTitle: String) -> String {
        var seen: [String: Int] = [:]
        return makeHeadingSlug(from: rawTitle, seen: &seen)
    }

    public static func renderPreviewHTMLBody(from markdown: String) -> String {
        var seenHeadingSlugs: [String: Int] = [:]
        return renderPreviewHTMLBodyInternal(from: markdown, seenHeadingSlugs: &seenHeadingSlugs)
    }

    private static func renderPreviewHTMLBodyInternal(
        from markdown: String,
        seenHeadingSlugs: inout [String: Int]
    ) -> String {
        let lines = markdown.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var html: [String] = []
        var i = 0

        while i < lines.count {
            let line = lines[i]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            // Blank line
            if trimmed.isEmpty {
                i += 1
                continue
            }

            // HTML Comment block <!-- ... -->
            if trimmed.hasPrefix("<!--") {
                if trimmed.contains("-->") {
                    i += 1
                } else {
                    i += 1
                    while i < lines.count {
                        let hasEnd = lines[i].contains("-->")
                        i += 1
                        if hasEnd { break }
                    }
                }
                continue
            }

            // Block-level HTML elements (containers, raw HTML blocks, void tags, and stripped dangerous blocks)
            if trimmed.hasPrefix("<"), let htmlBlock = consumeHTMLBlock(lines: lines, startIndex: i, seenHeadingSlugs: &seenHeadingSlugs) {
                if !htmlBlock.html.isEmpty {
                    html.append(htmlBlock.html)
                }
                i = htmlBlock.nextIndex
                continue
            }

            // Fenced code block
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                let fence = String(trimmed.prefix(3))
                let lang = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                i += 1
                var codeLines: [String] = []
                while i < lines.count && !lines[i].trimmingCharacters(in: .whitespaces).hasPrefix(fence) {
                    codeLines.append(lines[i])
                    i += 1
                }
                if i < lines.count { i += 1 }
                let codeBody = codeLines.joined(separator: "\n")
                let langBadge = lang.isEmpty ? "" : "<div class=\"code-lang\">\(escapeHTML(lang))</div>"
                html.append("<div class=\"code-block\">\(langBadge)<pre><code>\(highlightCodeHTML(codeBody, language: lang))</code></pre></div>")
                continue
            }

            // Display LaTeX math block $$...$$
            if trimmed == "$$" {
                i += 1
                var mathLines: [String] = []
                while i < lines.count && lines[i].trimmingCharacters(in: .whitespaces) != "$$" {
                    mathLines.append(lines[i])
                    i += 1
                }
                if i < lines.count { i += 1 }
                let rendered = renderLaTeXUnicode(mathLines.joined(separator: " "))
                html.append("<div class=\"math-block\">\(escapeHTML(rendered))</div>")
                continue
            }
            if trimmed.hasPrefix("$$") && trimmed.hasSuffix("$$") && trimmed.count > 4 {
                let inner = String(trimmed.dropFirst(2).dropLast(2))
                let rendered = renderLaTeXUnicode(inner)
                html.append("<div class=\"math-block\">\(escapeHTML(rendered))</div>")
                i += 1
                continue
            }

            // Horizontal rule
            if isHorizontalRule(trimmed) {
                html.append("<hr />")
                i += 1
                continue
            }

            // ATX Heading (# ... ######)
            if trimmed.hasPrefix("#") {
                let hashes = trimmed.prefix { $0 == "#" }
                let level = hashes.count
                if (1...6).contains(level), trimmed.dropFirst(level).first == " " {
                    let content = String(trimmed.dropFirst(level + 1))
                    let slug = makeHeadingSlug(from: content, seen: &seenHeadingSlugs)
                    let idAttr = slug.isEmpty ? "" : " id=\"\(escapeHTML(slug))\""
                    html.append("<h\(level)\(idAttr)>\(renderInlineHTML(content))</h\(level)>")
                    i += 1
                    continue
                }
            }

            // GFM Table
            if trimmed.contains("|"), i + 1 < lines.count, isTableSeparator(lines[i + 1]) {
                let headers = splitTableRow(line)
                let alignments = parseTableAlignments(lines[i + 1])
                i += 2
                var bodyRows: [[String]] = []
                while i < lines.count {
                    let rowTrim = lines[i].trimmingCharacters(in: .whitespaces)
                    if rowTrim.isEmpty || !rowTrim.contains("|") { break }
                    bodyRows.append(splitTableRow(lines[i]))
                    i += 1
                }
                var t = "<div class=\"table-wrap\"><table><thead><tr>"
                for (colIdx, h) in headers.enumerated() {
                    let alignStyle = colIdx < alignments.count ? alignments[colIdx] : ""
                    t += "<th\(alignStyle)>\(renderInlineHTML(h))</th>"
                }
                t += "</tr></thead><tbody>"
                for row in bodyRows {
                    t += "<tr>"
                    for (colIdx, cell) in row.enumerated() {
                        let alignStyle = colIdx < alignments.count ? alignments[colIdx] : ""
                        t += "<td\(alignStyle)>\(renderInlineHTML(cell))</td>"
                    }
                    t += "</tr>"
                }
                t += "</tbody></table></div>"
                html.append(t)
                continue
            }

            // Blockquote & GitHub Alerts (> [!NOTE], > [!TIP], > [!IMPORTANT], > [!WARNING], > [!CAUTION])
            if trimmed.hasPrefix(">") {
                var quoteLines: [String] = []
                while i < lines.count, lines[i].trimmingCharacters(in: .whitespaces).hasPrefix(">") {
                    var q = lines[i].trimmingCharacters(in: .whitespaces)
                    q.removeFirst()
                    if q.hasPrefix(" ") { q.removeFirst() }
                    quoteLines.append(q)
                    i += 1
                }
                if let firstLine = quoteLines.first?.trimmingCharacters(in: .whitespaces),
                   let alert = parseGitHubAlert(marker: firstLine) {
                    let bodyContent = quoteLines.dropFirst().joined(separator: "\n")
                    let renderedBody = renderPreviewHTMLBodyInternal(from: bodyContent, seenHeadingSlugs: &seenHeadingSlugs)
                    html.append("""
                    <div class="gh-alert gh-alert-\(alert.cssKind)"><div class="gh-alert-title">\(alert.iconSVG)<span>\(alert.title)</span></div><div class="gh-alert-body">\(renderedBody)</div></div>
                    """)
                } else {
                    let inner = renderPreviewHTMLBodyInternal(from: quoteLines.joined(separator: "\n"), seenHeadingSlugs: &seenHeadingSlugs)
                    html.append("<blockquote>\(inner)</blockquote>")
                }
                continue
            }

            // Unordered / Task list
            if isUnorderedListItem(trimmed) {
                var items: [String] = []
                while i < lines.count, isUnorderedListItem(lines[i].trimmingCharacters(in: .whitespaces)) {
                    let itemText = String(lines[i].trimmingCharacters(in: .whitespaces).dropFirst(2))
                    if itemText.hasPrefix("[x] ") || itemText.hasPrefix("[X] ") {
                        items.append("<li class=\"task\"><input type=\"checkbox\" checked disabled /> \(renderInlineHTML(String(itemText.dropFirst(4))))</li>")
                    } else if itemText.hasPrefix("[ ] ") {
                        items.append("<li class=\"task\"><input type=\"checkbox\" disabled /> \(renderInlineHTML(String(itemText.dropFirst(4))))</li>")
                    } else {
                        items.append("<li>\(renderInlineHTML(itemText))</li>")
                    }
                    i += 1
                }
                html.append("<ul>\(items.joined())</ul>")
                continue
            }

            // Ordered list
            if isOrderedListItem(trimmed) {
                var items: [String] = []
                while i < lines.count, let stripped = stripOrderedPrefix(lines[i].trimmingCharacters(in: .whitespaces)) {
                    items.append("<li>\(renderInlineHTML(stripped))</li>")
                    i += 1
                }
                html.append("<ol>\(items.joined())</ol>")
                continue
            }

            // Regular paragraph (merge consecutive plain lines)
            var paraLines: [String] = [line]
            i += 1
            while i < lines.count {
                let nextTrim = lines[i].trimmingCharacters(in: .whitespaces)
                if nextTrim.isEmpty || nextTrim.hasPrefix("#") || nextTrim.hasPrefix("```") || nextTrim.hasPrefix("~~~")
                    || nextTrim.hasPrefix(">") || isHorizontalRule(nextTrim) || nextTrim == "$$"
                    || isUnorderedListItem(nextTrim) || isOrderedListItem(nextTrim)
                    || startsBlockHTML(nextTrim)
                    || (nextTrim.contains("|") && i + 1 < lines.count && isTableSeparator(lines[i + 1])) {
                    break
                }
                paraLines.append(lines[i])
                i += 1
            }
            html.append("<p>\(renderInlineHTML(paraLines.joined(separator: "\n")).replacingOccurrences(of: "\n", with: "<br />"))</p>")
        }

        return html.joined(separator: "\n")
    }

    private struct ParsedLeadingTag {
        let tagName: String
        let rawTag: String
        let isSelfClosing: Bool
        let isClosing: Bool
        let rangeInTrimmed: NSRange
    }

    /// Linear-time O(n) HTML tag boundary scanner over UTF-16 code units (zero regex backtracking).
    private static func scanHTMLTag(
        in units: [UInt16],
        startingAt start: Int
    ) -> (end: Int, tagName: String, isClosing: Bool, isSelfClosing: Bool, attrStart: Int, attrEnd: Int)? {
        let count = units.count
        guard start < count, units[start] == 0x3C else { return nil } // '<'
        var p = start + 1
        var isClosing = false
        if p < count, units[p] == 0x2F { // '/'
            isClosing = true
            p += 1
        }
        guard p < count, isASCIIAlpha(units[p]) else { return nil }
        let nameStart = p
        p += 1
        while p < count, isASCIIAlnum(units[p]) {
            p += 1
        }
        let nameEnd = p
        guard p < count else { return nil }
        let next = units[p]
        guard next == 0x3E || next == 0x2F || isASCIIWhitespace(next) else { return nil }

        let attrStart = p
        var quote: UInt16 = 0
        while p < count {
            let c = units[p]
            if quote != 0 {
                if c == quote { quote = 0 }
            } else {
                if c == 0x22 || c == 0x27 { // '"' or '\''
                    quote = c
                } else if c == 0x3E { // '>'
                    var attrEnd = p
                    while attrEnd > attrStart && isASCIIWhitespace(units[attrEnd - 1]) {
                        attrEnd -= 1
                    }
                    var isSelfClosing = false
                    if !isClosing && attrEnd > attrStart && units[attrEnd - 1] == 0x2F {
                        isSelfClosing = true
                        attrEnd -= 1
                    }
                    let name = String(decoding: units[nameStart..<nameEnd], as: UTF16.self).lowercased()
                    return (p + 1, name, isClosing, isSelfClosing, attrStart, attrEnd)
                } else if c == 0x3C { // '<' inside unquoted tag means previous '<' wasn't a tag
                    return nil
                }
            }
            p += 1
        }
        return nil
    }

    @inline(__always)
    private static func isASCIIAlpha(_ u: UInt16) -> Bool {
        (u >= 0x41 && u <= 0x5A) || (u >= 0x61 && u <= 0x7A)
    }

    @inline(__always)
    private static func isASCIIAlnum(_ u: UInt16) -> Bool {
        isASCIIAlpha(u) || (u >= 0x30 && u <= 0x39)
    }

    @inline(__always)
    private static func isASCIIWhitespace(_ u: UInt16) -> Bool {
        u == 0x20 || u == 0x09 || u == 0x0A || u == 0x0D
    }

    private static func parseLeadingHTMLTag(_ trimmed: String) -> ParsedLeadingTag? {
        guard trimmed.hasPrefix("<") else { return nil }
        let units = Array(trimmed.utf16)
        guard let scanned = scanHTMLTag(in: units, startingAt: 0) else { return nil }
        let range = NSRange(location: 0, length: scanned.end)
        let rawTag = (trimmed as NSString).substring(with: range)
        return ParsedLeadingTag(
            tagName: scanned.tagName,
            rawTag: rawTag,
            isSelfClosing: scanned.isSelfClosing,
            isClosing: scanned.isClosing,
            rangeInTrimmed: range
        )
    }

    private static func startsBlockHTML(_ trimmed: String) -> Bool {
        if trimmed.hasPrefix("<!--") { return true }
        guard let lead = parseLeadingHTMLTag(trimmed), !lead.isClosing else { return false }
        if dangerousBlockHTMLTags.contains(lead.tagName)
            || containerHTMLTags.contains(lead.tagName)
            || rawBlockHTMLTags.contains(lead.tagName) {
            return true
        }
        if voidHTMLTags.contains(lead.tagName) {
            let remainder = (trimmed as NSString).substring(from: NSMaxRange(lead.rangeInTrimmed))
                .trimmingCharacters(in: .whitespaces)
            return remainder.isEmpty
        }
        return false
    }

    private static func consumeHTMLBlock(
        lines: [String],
        startIndex: Int,
        seenHeadingSlugs: inout [String: Int]
    ) -> (html: String, nextIndex: Int)? {
        let trimmed = lines[startIndex].trimmingCharacters(in: .whitespaces)
        guard let lead = parseLeadingHTMLTag(trimmed) else { return nil }

        // Orphan closing tag on its own line (e.g., stray </div>) -> skip safely if recognized block tag
        if lead.isClosing {
            if containerHTMLTags.contains(lead.tagName) || rawBlockHTMLTags.contains(lead.tagName) || dangerousBlockHTMLTags.contains(lead.tagName) {
                let remainder = (trimmed as NSString).substring(from: NSMaxRange(lead.rangeInTrimmed))
                    .trimmingCharacters(in: .whitespaces)
                if remainder.isEmpty {
                    return ("", startIndex + 1)
                }
            }
            return nil
        }

        // 1. Dangerous block tags (<script>, <style>, <iframe>, <object>, <form>, ...) -> drop completely
        if dangerousBlockHTMLTags.contains(lead.tagName) {
            if lead.isSelfClosing {
                return ("", startIndex + 1)
            }
            if let end = findClosingBlockTag(lines: lines, startIndex: startIndex, tagName: lead.tagName) {
                return ("", end.lineIndex + 1)
            }
            return ("", startIndex + 1)
        }

        // 2. Standalone void HTML tag on its own line (<br>, <hr>, <img ...>, <source ...>)
        if voidHTMLTags.contains(lead.tagName) {
            let remainder = (trimmed as NSString).substring(from: NSMaxRange(lead.rangeInTrimmed))
                .trimmingCharacters(in: .whitespaces)
            guard remainder.isEmpty else { return nil }
            let sanitized = sanitizeHTMLTag(lead.rawTag) ?? ""
            return (sanitized, startIndex + 1)
        }

        // 3. Container HTML blocks (<div>, <details>, <section>, <figure>, <center>, ...)
        if containerHTMLTags.contains(lead.tagName) {
            let sanitizedOpen = sanitizeHTMLTag(lead.rawTag) ?? ""
            if lead.isSelfClosing {
                return (sanitizedOpen, startIndex + 1)
            }
            guard let end = findClosingBlockTag(lines: lines, startIndex: startIndex, tagName: lead.tagName) else {
                // Unclosed container while user is typing live -> emit sanitized opening tag without swallowing rest of doc
                let remainder = (trimmed as NSString).substring(from: NSMaxRange(lead.rangeInTrimmed))
                    .trimmingCharacters(in: .whitespaces)
                let tail = remainder.isEmpty ? "" : renderInlineHTML(remainder)
                return ("\(sanitizedOpen)\(tail)", startIndex + 1)
            }

            if end.lineIndex == startIndex {
                let nsLine = lines[startIndex] as NSString
                let openEnd = end.openTagRange.location + end.openTagRange.length
                let innerRange = NSRange(location: openEnd, length: max(0, end.closingTagRange.location - openEnd))
                let inner = nsLine.substring(with: innerRange)
                let afterClose = nsLine.substring(from: NSMaxRange(end.closingTagRange))
                    .trimmingCharacters(in: .whitespaces)
                let renderedInner = renderInlineHTML(inner)
                let trailing = afterClose.isEmpty ? "" : renderInlineHTML(afterClose)
                return ("\(sanitizedOpen)\(renderedInner)</\(lead.tagName)>\(trailing)", startIndex + 1)
            }

            // Multi-line container block: collect inner lines cleanly
            var innerLines: [String] = []
            let firstNS = lines[startIndex] as NSString
            let firstRemainder = firstNS.substring(from: NSMaxRange(end.openTagRange))
            if !firstRemainder.trimmingCharacters(in: .whitespaces).isEmpty {
                innerLines.append(firstRemainder)
            }
            if end.lineIndex > startIndex + 1 {
                innerLines.append(contentsOf: lines[(startIndex + 1)..<end.lineIndex])
            }
            let lastNS = lines[end.lineIndex] as NSString
            let beforeClose = lastNS.substring(to: end.closingTagRange.location)
            if !beforeClose.trimmingCharacters(in: .whitespaces).isEmpty {
                innerLines.append(beforeClose)
            }

            let dedented = dedentLines(innerLines)
            let renderedInner: String
            if isPureInlineHTMLCluster(dedented) {
                renderedInner = renderInlineHTML(dedented.joined(separator: "\n"))
            } else {
                renderedInner = renderPreviewHTMLBodyInternal(
                    from: dedented.joined(separator: "\n"),
                    seenHeadingSlugs: &seenHeadingSlugs
                )
            }

            let afterClose = lastNS.substring(from: NSMaxRange(end.closingTagRange))
                .trimmingCharacters(in: .whitespaces)
            let trailing = afterClose.isEmpty ? "" : "\n\(renderInlineHTML(afterClose))"
            return ("\(sanitizedOpen)\n\(renderedInner)\n</\(lead.tagName)>\(trailing)", end.lineIndex + 1)
        }

        // 4. Raw / leaf HTML blocks (<picture>, <p>, <table>, <h1>..<h6>, <ul>, <ol>, <summary>, <pre>, ...)
        if rawBlockHTMLTags.contains(lead.tagName) {
            let sanitizedOpen = sanitizeHTMLTag(lead.rawTag) ?? ""
            if lead.isSelfClosing {
                return (sanitizedOpen, startIndex + 1)
            }
            guard let end = findClosingBlockTag(lines: lines, startIndex: startIndex, tagName: lead.tagName) else {
                return nil
            }

            let rawBlock = lines[startIndex...end.lineIndex].joined(separator: "\n")

            // Raw <pre> block: keep literal whitespace/characters inside without Markdown emphasis
            if lead.tagName == "pre" {
                let sanitized = sanitizeRawPreBlock(rawBlock)
                return (sanitized, end.lineIndex + 1)
            }

            // Raw HTML heading <h1>..<h6>: inject automatic anchor slug id if missing
            if ["h1", "h2", "h3", "h4", "h5", "h6"].contains(lead.tagName) {
                let rendered = renderInlineHTML(rawBlock)
                let withID = injectHeadingIDIfMissing(rendered, tagName: lead.tagName, seenHeadingSlugs: &seenHeadingSlugs)
                return (withID, end.lineIndex + 1)
            }

            let rendered = renderInlineHTML(rawBlock)
            if lead.tagName == "table" {
                return ("<div class=\"table-wrap\">\(rendered)</div>", end.lineIndex + 1)
            }
            return (rendered, end.lineIndex + 1)
        }

        return nil
    }

    private struct ClosingBlockMatch {
        let lineIndex: Int
        let openTagRange: NSRange
        let closingTagRange: NSRange
    }

    private static func findClosingBlockTag(
        lines: [String],
        startIndex: Int,
        tagName: String
    ) -> ClosingBlockMatch? {
        let targetName = tagName.lowercased()
        var depth = 0
        var inFence = false
        var firstOpenRange = NSRange(location: 0, length: 0)

        for idx in startIndex..<lines.count {
            let line = lines[idx]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if idx > startIndex && (trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~")) {
                inFence.toggle()
                continue
            }
            if inFence { continue }

            let units = Array(line.utf16)
            var p = 0
            while p < units.count {
                if units[p] == 0x3C, let scanned = scanHTMLTag(in: units, startingAt: p) {
                    if scanned.tagName == targetName && !scanned.isSelfClosing {
                        let range = NSRange(location: p, length: scanned.end - p)
                        if scanned.isClosing {
                            depth -= 1
                            if depth == 0 {
                                return ClosingBlockMatch(lineIndex: idx, openTagRange: firstOpenRange, closingTagRange: range)
                            }
                        } else {
                            if depth == 0 && idx == startIndex {
                                firstOpenRange = range
                            }
                            depth += 1
                        }
                    }
                    p = scanned.end
                } else {
                    p += 1
                }
            }
        }
        return nil
    }

    private static func dedentLines(_ lines: [String]) -> [String] {
        let nonEmptyIndents = lines.compactMap { line -> Int? in
            if line.trimmingCharacters(in: .whitespaces).isEmpty { return nil }
            return line.prefix { $0 == " " || $0 == "\t" }.count
        }
        guard let minIndent = nonEmptyIndents.min(), minIndent > 0 else { return lines }
        return lines.map { line in
            if line.trimmingCharacters(in: .whitespaces).isEmpty { return "" }
            return String(line.dropFirst(min(minIndent, line.count)))
        }
    }

    private static func isPureInlineHTMLCluster(_ lines: [String]) -> Bool {
        guard !lines.isEmpty else { return false }
        var sawHTMLTag = false
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { return false }
            if trimmed.hasPrefix("#") || trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~")
                || trimmed.hasPrefix(">") || isHorizontalRule(trimmed)
                || isUnorderedListItem(trimmed) || isOrderedListItem(trimmed) {
                return false
            }
            if startsBlockHTML(trimmed) {
                return false
            }
            if trimmed.hasPrefix("<") || trimmed.contains("</") || trimmed.contains("/>") {
                sawHTMLTag = true
            } else {
                return false
            }
        }
        return sawHTMLTag
    }

    private static func sanitizeRawPreBlock(_ raw: String) -> String {
        let cleaned = stripDangerousHTML(raw)
        return rewriteHTMLTagsLinear(in: cleaned, skipBackslashEscaped: false) { fullTag in
            sanitizeHTMLTag(fullTag) ?? escapeHTML(fullTag)
        }
    }

    private static func rewriteHTMLTagsLinear(
        in text: String,
        skipBackslashEscaped: Bool,
        transform: (String) -> String
    ) -> String {
        let units = Array(text.utf16)
        let count = units.count
        guard units.contains(0x3C) else { return text }

        let ns = text as NSString
        var out = ""
        out.reserveCapacity(text.count)
        var cursor = 0
        var p = 0

        while p < count {
            if units[p] == 0x3C {
                if skipBackslashEscaped && p > 0 && units[p - 1] == 0x5C {
                    p += 1
                    continue
                }
                if let scanned = scanHTMLTag(in: units, startingAt: p) {
                    if p > cursor {
                        out += ns.substring(with: NSRange(location: cursor, length: p - cursor))
                    }
                    let fullTag = ns.substring(with: NSRange(location: p, length: scanned.end - p))
                    out += transform(fullTag)
                    p = scanned.end
                    cursor = p
                    continue
                }
            }
            p += 1
        }
        if cursor < count {
            out += ns.substring(with: NSRange(location: cursor, length: count - cursor))
        }
        return out
    }

    private static func injectHeadingIDIfMissing(
        _ html: String,
        tagName: String,
        seenHeadingSlugs: inout [String: Int]
    ) -> String {
        guard let openRegex = try? NSRegularExpression(pattern: "(?i)^<\(tagName)(\\s[^>]*)?>") else { return html }
        let ns = html as NSString
        guard let openMatch = openRegex.firstMatch(in: html, range: NSRange(location: 0, length: ns.length)) else { return html }
        let openTag = ns.substring(with: openMatch.range)
        if openTag.range(of: #"\bid\s*="#, options: [.regularExpression, .caseInsensitive]) != nil {
            return html
        }
        let plainText = html.replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
        let slug = makeHeadingSlug(from: plainText, seen: &seenHeadingSlugs)
        guard !slug.isEmpty else { return html }
        let insertionPoint = openMatch.range.location + openMatch.range.length - 1
        var mutable = html
        if let idx = Range(NSRange(location: insertionPoint, length: 0), in: mutable) {
            mutable.replaceSubrange(idx, with: " id=\"\(escapeHTML(slug))\"")
        }
        return mutable
    }

    private static func makeHeadingSlug(from rawTitle: String, seen: inout [String: Int]) -> String {
        // Strip inline Markdown / HTML markup to produce GitHub-compatible anchor IDs
        var text = rawTitle
        text = text.replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: #"\[([^\[\]]+)\]\([^\)]+\)"#, with: "$1", options: .regularExpression)
        text = text.replacingOccurrences(of: #"[`*_~]"#, with: "", options: .regularExpression)
        text = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        var base = ""
        for scalar in text.unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) || scalar == "-" || scalar == "_" {
                base.unicodeScalars.append(scalar)
            } else if scalar == " " || scalar == "\t" {
                base.append("-")
            }
        }
        base = base.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        guard !base.isEmpty else { return "" }

        let count = seen[base, default: 0]
        seen[base] = count + 1
        return count == 0 ? base : "\(base)-\(count)"
    }

    private struct GitHubAlertSpec {
        let cssKind: String
        let title: String
        let iconSVG: String
    }

    private static func parseGitHubAlert(marker: String) -> GitHubAlertSpec? {
        switch marker.uppercased() {
        case "[!NOTE]":
            return GitHubAlertSpec(
                cssKind: "note",
                title: "Note",
                iconSVG: #"<svg viewBox="0 0 16 16" aria-hidden="true"><path d="M0 8a8 8 0 1 1 16 0A8 8 0 0 1 0 8Zm8-6.5a6.5 6.5 0 1 0 0 13 6.5 6.5 0 0 0 0-13ZM6.5 7.75A.75.75 0 0 1 7.25 7h1a.75.75 0 0 1 .75.75v2.75h.25a.75.75 0 0 1 0 1.5h-2a.75.75 0 0 1 0-1.5h.25v-2h-.25a.75.75 0 0 1-.75-.75ZM8 6a1 1 0 1 1 0-2 1 1 0 0 1 0 2Z"></path></svg>"#
            )
        case "[!TIP]":
            return GitHubAlertSpec(
                cssKind: "tip",
                title: "Tip",
                iconSVG: #"<svg viewBox="0 0 16 16" aria-hidden="true"><path d="M8 1.5c-2.363 0-4 1.69-4 3.75 0 .984.424 1.625.984 2.304l.214.253c.223.264.47.556.673.848.284.411.537.896.621 1.49a.75.75 0 0 1-1.484.211c-.04-.282-.163-.547-.37-.847a8.456 8.456 0 0 0-.542-.68c-.084-.1-.173-.205-.268-.32C3.201 7.75 2.5 6.766 2.5 5.25 2.5 2.31 4.863 0 8 0s5.5 2.31 5.5 5.25c0 1.516-.701 2.5-1.328 3.259-.095.115-.184.22-.268.319-.207.245-.383.453-.541.681-.208.3-.33.565-.37.847a.751.751 0 0 1-1.485-.212c.084-.593.337-1.078.621-1.489.203-.292.45-.584.673-.848.075-.088.147-.173.213-.253.561-.679.985-1.32.985-2.304 0-2.06-1.637-3.75-4-3.75ZM5.75 12h4.5a.75.75 0 0 1 0 1.5h-4.5a.75.75 0 0 1 0-1.5ZM6 15.25a.75.75 0 0 1 .75-.75h2.5a.75.75 0 0 1 0 1.5h-2.5a.75.75 0 0 1-.75-.75Z"></path></svg>"#
            )
        case "[!IMPORTANT]":
            return GitHubAlertSpec(
                cssKind: "important",
                title: "Important",
                iconSVG: #"<svg viewBox="0 0 16 16" aria-hidden="true"><path d="M0 1.75C0 .784.784 0 1.75 0h12.5C15.216 0 16 .784 16 1.75v9.5A1.75 1.75 0 0 1 14.25 13H8.06l-2.573 2.573A1.458 1.458 0 0 1 3 14.543V13H1.75A1.75 1.75 0 0 1 0 11.25Zm1.75-.25a.25.25 0 0 0-.25.25v9.5c0 .138.112.25.25.25h2a.75.75 0 0 1 .75.75v2.19l2.72-2.72a.749.749 0 0 1 .53-.22h6.5a.25.25 0 0 0 .25-.25v-9.5a.25.25 0 0 0-.25-.25Zm7 2.25v2.5a.75.75 0 0 1-1.5 0v-2.5a.75.75 0 0 1 1.5 0ZM9 9a1 1 0 1 1-2 0 1 1 0 0 1 2 0Z"></path></svg>"#
            )
        case "[!WARNING]":
            return GitHubAlertSpec(
                cssKind: "warning",
                title: "Warning",
                iconSVG: #"<svg viewBox="0 0 16 16" aria-hidden="true"><path d="M6.457 1.047c.659-1.234 2.427-1.234 3.086 0l6.082 11.378A1.75 1.75 0 0 1 14.082 15H1.918a1.75 1.75 0 0 1-1.543-2.575Zm1.763.707a.25.25 0 0 0-.44 0L1.698 13.132a.25.25 0 0 0 .22.368h12.164a.25.25 0 0 0 .22-.368Zm.53 3.996v2.5a.75.75 0 0 1-1.5 0v-2.5a.75.75 0 0 1 1.5 0ZM9 11a1 1 0 1 1-2 0 1 1 0 0 1 2 0Z"></path></svg>"#
            )
        case "[!CAUTION]":
            return GitHubAlertSpec(
                cssKind: "caution",
                title: "Caution",
                iconSVG: #"<svg viewBox="0 0 16 16" aria-hidden="true"><path d="M4.47.22A.749.749 0 0 1 5 0h6c.199 0 .389.079.53.22l4.25 4.25c.141.14.22.331.22.53v6a.749.749 0 0 1-.22.53l-4.25 4.25A.749.749 0 0 1 11 16H5a.749.749 0 0 1-.53-.22L.22 11.53A.749.749 0 0 1 0 11V5c0-.199.079-.389.22-.53Zm.84 1.28L1.5 5.31v5.38l3.81 3.81h5.38l3.81-3.81V5.31L10.69 1.5ZM8 4a.75.75 0 0 1 .75.75v3.5a.75.75 0 0 1-1.5 0v-3.5A.75.75 0 0 1 8 4Zm0 8a1 1 0 1 1 0-2 1 1 0 0 1 0 2Z"></path></svg>"#
            )
        default:
            return nil
        }
    }

    private static func isHorizontalRule(_ trimmed: String) -> Bool {
        guard trimmed.count >= 3 else { return false }
        let noSpaces = trimmed.replacingOccurrences(of: " ", with: "")
        guard noSpaces.count >= 3 else { return false }
        return noSpaces.allSatisfy { $0 == "-" }
            || noSpaces.allSatisfy { $0 == "*" }
            || noSpaces.allSatisfy { $0 == "_" }
    }

    private static func isUnorderedListItem(_ trimmed: String) -> Bool {
        trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") || trimmed.hasPrefix("+ ")
    }

    private static func isOrderedListItem(_ trimmed: String) -> Bool {
        stripOrderedPrefix(trimmed) != nil
    }

    private static func stripOrderedPrefix(_ trimmed: String) -> String? {
        guard let dotIdx = trimmed.firstIndex(of: ".") else { return nil }
        let prefix = trimmed[..<dotIdx]
        guard !prefix.isEmpty, prefix.allSatisfy(\.isNumber) else { return nil }
        let afterDot = trimmed.index(after: dotIdx)
        guard afterDot < trimmed.endIndex, trimmed[afterDot] == " " else { return nil }
        return String(trimmed[trimmed.index(after: afterDot)...])
    }

    private static func isTableSeparator(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.contains("-") && trimmed.contains("|") else { return false }
        let allowed = CharacterSet(charactersIn: "|-: ")
        return trimmed.unicodeScalars.allSatisfy { allowed.contains($0) }
    }

    private static func parseTableAlignments(_ separatorLine: String) -> [String] {
        splitTableRow(separatorLine).map { cell in
            let t = cell.trimmingCharacters(in: .whitespaces)
            let left = t.hasPrefix(":")
            let right = t.hasSuffix(":")
            if left && right { return " style=\"text-align:center\"" }
            if right { return " style=\"text-align:right\"" }
            return ""
        }
    }

    private static func splitTableRow(_ line: String) -> [String] {
        var s = line.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("|") { s.removeFirst() }
        if s.hasSuffix("|") && !s.hasSuffix("\\|") { s.removeLast() }
        var cells: [String] = []
        var current = ""
        var escaped = false
        for ch in s {
            if escaped {
                if ch == "|" {
                    current.append("|")
                } else {
                    current.append("\\")
                    current.append(ch)
                }
                escaped = false
            } else if ch == "\\" {
                escaped = true
            } else if ch == "|" {
                cells.append(current.trimmingCharacters(in: .whitespaces))
                current = ""
            } else {
                current.append(ch)
            }
        }
        if escaped { current.append("\\") }
        cells.append(current.trimmingCharacters(in: .whitespaces))
        return cells
    }

    private static func renderInlineHTML(_ raw: String) -> String {
        var placeholders: [(token: String, fragment: String)] = []
        var idx = 0

        func stash(_ htmlFragment: String) -> String {
            let token = "\u{E000}PH\(idx)\u{E001}"
            idx += 1
            placeholders.append((token, htmlFragment))
            return token
        }

        var working = raw

        // 1. Inline code `...` (must run FIRST so HTML inside backticks stays escaped!)
        working = replaceMatches(in: working, pattern: #"`([^`\n]+)`"#) { ns, m in
            let code = ns.substring(with: m.range(at: 1))
            return stash("<code>\(escapeHTML(code))</code>")
        }

        // 2. Inline LaTeX $...$
        working = replaceMatches(in: working, pattern: #"\$([^\$\n]+?)\$"#) { ns, m in
            let expr = ns.substring(with: m.range(at: 1))
            return stash("<span class=\"math-inline\">\(escapeHTML(renderLaTeXUnicode(expr)))</span>")
        }

        // 3. Double backslash escape \\ -> literal \ (must run before HTML tag scan so <kbd>\\</kbd> and <kbd>\</kbd> both work cleanly)
        working = working.replacingOccurrences(of: "\\\\", with: stash("\\"))

        // 4. Strip inline dangerous HTML blocks & comments (<script>...</script>, <!-- ... -->)
        working = stripDangerousHTML(working)
        working = replaceMatches(in: working, pattern: #"(?s)<!--.*?-->"#) { _, _ in "" }

        // 5. Linear-time O(n) recognition, sanitization, and stashing of safe inline/embedded HTML tags
        working = rewriteHTMLTagsLinear(in: working, skipBackslashEscaped: true) { fullTag in
            if let sanitized = sanitizeHTMLTag(fullTag) {
                return sanitized.isEmpty ? "" : stash(sanitized)
            }
            // Unrecognized non-HTML token (e.g. Array<String>) -> leave untouched for escapeHTML
            return fullTag
        }

        // 6. Remaining Markdown backslash escapes (e.g. \< -> <, \* -> *, \| -> |) outside code, math & HTML tags
        working = replaceMatches(in: working, pattern: #"\\([`*_{}\[\]()#+\-.!|<>~])"#) { ns, m in
            let ch = ns.substring(with: m.range(at: 1))
            return stash(escapeHTML(ch))
        }

        // 6. Images ![alt](src)
        working = replaceMatches(in: working, pattern: #"!\[([^\[\]]*)\]\(([^\)\s]+)\)"#) { ns, m in
            let alt = escapeHTML(ns.substring(with: m.range(at: 1)))
            let rawSrc = ns.substring(with: m.range(at: 2))
            guard isSafeURL(rawSrc) else { return "" }
            let src = escapeHTMLAttribute(rawSrc)
            return stash("<img src=\"\(src)\" alt=\"\(alt)\" />")
        }

        // 7. Editable Folia document reference links: [Editable Label](folia://doc/key#pN)
        working = replaceMatches(in: working, pattern: #"\[([^\[\]\n]+)\]\(folia://doc/([^\)#\s]+?)(?:#p?(\d+))?\)"#) { ns, m in
            let label = escapeHTML(ns.substring(with: m.range(at: 1)))
            let key = ns.substring(with: m.range(at: 2))
            let page = m.range(at: 3).location != NSNotFound ? ns.substring(with: m.range(at: 3)) : nil
            let href = foliaRefHref(key: key, page: page)
            return stash("<a class=\"folia-ref\" href=\"\(href)\">\(label)</a>")
        }

        // 8. Wiki links [[key#pN|Label]] or [[key#pN]]
        working = replaceMatches(in: working, pattern: #"\[\[([^\[\]#\|]+?)(?:#p?(\d+))?(?:\|([^\[\]]+))?\]\]"#) { ns, m in
            let key = ns.substring(with: m.range(at: 1)).trimmingCharacters(in: .whitespaces)
            let page = m.range(at: 2).location != NSNotFound ? ns.substring(with: m.range(at: 2)) : nil
            let label: String
            if m.range(at: 3).location != NSNotFound {
                label = ns.substring(with: m.range(at: 3))
            } else {
                label = page.map { "\(key) (p.\($0))" } ?? key
            }
            let href = foliaRefHref(key: key, page: page)
            return stash("<a class=\"folia-ref\" href=\"\(href)\">\(escapeHTML(label))</a>")
        }

        // 9. Standard Markdown links [label](url)
        working = replaceMatches(in: working, pattern: #"\[([^\[\]\n]+)\]\(([^\)\s]+)\)"#) { ns, m in
            let rawLabel = ns.substring(with: m.range(at: 1))
            let rawURL = ns.substring(with: m.range(at: 2))
            let formattedLabel = applyBasicEmphasis(escapeHTML(rawLabel))
            guard isSafeURL(rawURL) else { return formattedLabel }
            let url = escapeHTMLAttribute(rawURL)
            return stash("<a href=\"\(url)\">\(formattedLabel)</a>")
        }

        // 10. cite:key@pN
        working = replaceMatches(in: working, pattern: #"\bcite:([A-Za-z0-9_\-\.]+)(?:@p?(\d+))?"#) { ns, m in
            let key = ns.substring(with: m.range(at: 1))
            let page = m.range(at: 2).location != NSNotFound ? ns.substring(with: m.range(at: 2)) : nil
            let href = foliaRefHref(key: key, page: page)
            let label = page.map { "\(key) p.\($0)" } ?? key
            return stash("<a class=\"folia-ref\" href=\"\(href)\">\(escapeHTML(label))</a>")
        }

        // 11. Preserve valid HTML entities (&nbsp;, &mdash;, &#123;, &#x1F4A1;, ...) while escaping bare '&'
        working = replaceMatches(in: working, pattern: #"&(?:#\d+|#x[0-9A-Fa-f]+|[A-Za-z][A-Za-z0-9]{1,31});"#) { ns, m in
            stash(ns.substring(with: m.range))
        }

        // Escape remaining raw HTML characters
        var result = escapeHTML(working)

        // 12. Bold, italic, strikethrough
        result = applyBasicEmphasis(result)

        // Restore stashed HTML fragments in reverse order so nested placeholders unwrap cleanly
        for (token, fragment) in placeholders.reversed() {
            result = result.replacingOccurrences(of: token, with: fragment)
        }
        return result
    }

    private static func applyBasicEmphasis(_ input: String) -> String {
        var result = input
        result = replaceMatches(in: result, pattern: #"\*\*(.+?)\*\*"#) { ns, m in
            "<strong>\(ns.substring(with: m.range(at: 1)))</strong>"
        }
        result = replaceMatches(in: result, pattern: #"(?<!\*)\*(?!\*)(.+?)(?<!\*)\*(?!\*)"#) { ns, m in
            "<em>\(ns.substring(with: m.range(at: 1)))</em>"
        }
        result = replaceMatches(in: result, pattern: #"~~(.+?)~~"#) { ns, m in
            "<del>\(ns.substring(with: m.range(at: 1)))</del>"
        }
        return result
    }

    private static func stripDangerousHTML(_ text: String) -> String {
        guard text.contains("<") else { return text }
        var out = replaceMatches(
            in: text,
            pattern: #"(?is)<(script|style|iframe|object|applet|noscript)\b[^>]*>.*?</\1\s*>"#
        ) { _, _ in "" }
        out = rewriteHTMLTagsLinear(in: out, skipBackslashEscaped: false) { fullTag in
            let units = Array(fullTag.utf16)
            if let scanned = scanHTMLTag(in: units, startingAt: 0),
               dangerousHTMLTags.contains(scanned.tagName) {
                return ""
            }
            return fullTag
        }
        return out
    }

    /// Returns sanitized HTML tag string for allowed tags, `""` for blocked dangerous tags, or `nil` for non-HTML tokens (e.g. `Array<String>`).
    private static func sanitizeHTMLTag(_ rawTag: String) -> String? {
        let units = Array(rawTag.utf16)
        guard let scanned = scanHTMLTag(in: units, startingAt: 0), scanned.end == units.count else { return nil }

        let tagName = scanned.tagName
        if dangerousHTMLTags.contains(tagName) {
            return ""
        }
        guard allowedHTMLTags.contains(tagName) else {
            return nil
        }
        if scanned.isClosing {
            return "</\(tagName)>"
        }

        let attrSection: String
        if scanned.attrEnd > scanned.attrStart {
            attrSection = String(decoding: units[scanned.attrStart..<scanned.attrEnd], as: UTF16.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            attrSection = ""
        }
        let isSelfClosing = scanned.isSelfClosing

        var cleanAttrs: [String] = []
        if !attrSection.isEmpty,
           let attrRegex = try? NSRegularExpression(
               pattern: #"([A-Za-z][A-Za-z0-9:_-]*)(?:\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'=<>`]+)))?"#
           ) {
            let attrNS = attrSection as NSString
            for am in attrRegex.matches(in: attrSection, range: NSRange(location: 0, length: attrNS.length)) {
                let name = attrNS.substring(with: am.range(at: 1)).lowercased()
                if name.hasPrefix("on") { continue }
                guard isAllowedAttribute(name, forTag: tagName) else { continue }

                let value: String?
                if am.range(at: 2).location != NSNotFound {
                    value = attrNS.substring(with: am.range(at: 2))
                } else if am.range(at: 3).location != NSNotFound {
                    value = attrNS.substring(with: am.range(at: 3))
                } else if am.range(at: 4).location != NSNotFound {
                    value = attrNS.substring(with: am.range(at: 4))
                } else {
                    value = nil
                }

                if let value {
                    if urlAttributes.contains(name) {
                        guard isSafeURL(value) else { continue }
                    } else if name == "srcset" {
                        guard isSafeSrcset(value) else { continue }
                    } else if name == "style" {
                        guard isSafeInlineStyle(value) else { continue }
                    }
                    cleanAttrs.append("\(name)=\"\(escapeHTMLAttribute(value))\"")
                } else {
                    cleanAttrs.append(name)
                }
            }
        }

        let attrJoined = cleanAttrs.isEmpty ? "" : " " + cleanAttrs.joined(separator: " ")
        let selfCloseSuffix = (isSelfClosing || voidHTMLTags.contains(tagName)) ? " /" : ""
        return "<\(tagName)\(attrJoined)\(selfCloseSuffix)>"
    }

    private static func isAllowedAttribute(_ name: String, forTag tagName: String) -> Bool {
        if globalSafeAttributes.contains(name) { return true }
        if name.hasPrefix("aria-") || name.hasPrefix("data-") { return true }
        return tagSpecificSafeAttributes[tagName]?.contains(name) ?? false
    }

    private static func isSafeURL(_ raw: String) -> Bool {
        let stripped = raw
            .unicodeScalars
            .filter { $0.value >= 0x20 && $0.value != 0x7F }
            .map(String.init)
            .joined()
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        if stripped.isEmpty { return true }
        if stripped.hasPrefix("javascript:") || stripped.hasPrefix("vbscript:") || stripped.hasPrefix("file:") {
            return false
        }
        if stripped.hasPrefix("data:") {
            return stripped.hasPrefix("data:image/png")
                || stripped.hasPrefix("data:image/jpeg")
                || stripped.hasPrefix("data:image/jpg")
                || stripped.hasPrefix("data:image/gif")
                || stripped.hasPrefix("data:image/webp")
                || stripped.hasPrefix("data:image/avif")
        }
        return true
    }

    private static func isSafeSrcset(_ raw: String) -> Bool {
        let candidates = raw.split(separator: ",")
        guard !candidates.isEmpty else { return false }
        for candidate in candidates {
            let urlPart = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
                .split(maxSplits: 1, whereSeparator: { $0.isWhitespace })
                .first
                .map(String.init) ?? ""
            if !isSafeURL(urlPart) {
                return false
            }
        }
        return true
    }

    private static func isSafeInlineStyle(_ style: String) -> Bool {
        let lower = style.lowercased()
        let forbidden = ["expression(", "javascript:", "vbscript:", "url(", "@import", "behavior:", "-moz-binding"]
        return !forbidden.contains { lower.contains($0) }
    }

    private static func escapeHTMLAttribute(_ raw: String) -> String {
        // Escape raw quotes and angle brackets, and escape bare '&' without double-escaping valid entities
        var out = raw
        out = replaceMatches(in: out, pattern: #"&(?!(?:#\d+|#x[0-9A-Fa-f]+|[A-Za-z][A-Za-z0-9]{1,31});)"#) { _, _ in
            "&amp;"
        }
        return out
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    private static func foliaRefHref(key: String, page: String?) -> String {
        var comps = URLComponents()
        comps.scheme = "folia-ref"
        comps.host = "open"
        var items = [URLQueryItem(name: "key", value: key)]
        if let page { items.append(URLQueryItem(name: "page", value: page)) }
        comps.queryItems = items
        return escapeHTML(comps.url?.absoluteString ?? "folia-ref://open")
    }

    private static func replaceMatches(
        in text: String,
        pattern: String,
        replacement: (NSString, NSTextCheckingResult) -> String
    ) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return text }
        let ns = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return text }
        var mutable = text
        for m in matches.reversed() {
            if let r = Range(m.range, in: mutable) {
                mutable.replaceSubrange(r, with: replacement(ns, m))
            }
        }
        return mutable
    }

    private static func highlightCodeHTML(_ code: String, language: String?) -> String {
        let escaped = escapeHTML(code)
        guard !escaped.isEmpty else { return "" }
        return escaped
    }

    private static func escapeHTML(_ raw: String) -> String {
        raw.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }
}
