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

    public static func renderPreviewHTMLBody(from markdown: String) -> String {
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
            if trimmed == "---" || trimmed == "***" || trimmed == "___" {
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
                    html.append("<h\(level)>\(renderInlineHTML(content))</h\(level)>")
                    i += 1
                    continue
                }
            }

            // GFM Table
            if trimmed.contains("|"), i + 1 < lines.count, isTableSeparator(lines[i + 1]) {
                let headers = splitTableRow(line)
                i += 2
                var bodyRows: [[String]] = []
                while i < lines.count {
                    let rowTrim = lines[i].trimmingCharacters(in: .whitespaces)
                    if rowTrim.isEmpty || !rowTrim.contains("|") { break }
                    bodyRows.append(splitTableRow(lines[i]))
                    i += 1
                }
                var t = "<table><thead><tr>"
                for h in headers { t += "<th>\(renderInlineHTML(h))</th>" }
                t += "</tr></thead><tbody>"
                for row in bodyRows {
                    t += "<tr>"
                    for cell in row { t += "<td>\(renderInlineHTML(cell))</td>" }
                    t += "</tr>"
                }
                t += "</tbody></table>"
                html.append(t)
                continue
            }

            // Blockquote
            if trimmed.hasPrefix(">") {
                var quoteLines: [String] = []
                while i < lines.count, lines[i].trimmingCharacters(in: .whitespaces).hasPrefix(">") {
                    var q = lines[i].trimmingCharacters(in: .whitespaces)
                    q.removeFirst()
                    if q.hasPrefix(" ") { q.removeFirst() }
                    quoteLines.append(q)
                    i += 1
                }
                html.append("<blockquote>\(renderPreviewHTMLBody(from: quoteLines.joined(separator: "\n")))</blockquote>")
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
                if nextTrim.isEmpty || nextTrim.hasPrefix("#") || nextTrim.hasPrefix("```") || nextTrim.hasPrefix(">")
                    || nextTrim == "---" || nextTrim == "$$" || isUnorderedListItem(nextTrim) || isOrderedListItem(nextTrim) {
                    break
                }
                paraLines.append(lines[i])
                i += 1
            }
            html.append("<p>\(renderInlineHTML(paraLines.joined(separator: "\n")).replacingOccurrences(of: "\n", with: "<br />"))</p>")
        }

        return html.joined(separator: "\n")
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

    private static func splitTableRow(_ line: String) -> [String] {
        var s = line.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("|") { s.removeFirst() }
        if s.hasSuffix("|") { s.removeLast() }
        return s.components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
    }

    private static func renderInlineHTML(_ raw: String) -> String {
        var result = ""
        var placeholders: [String: String] = [:]
        var idx = 0

        func stash(_ htmlFragment: String) -> String {
            let token = "\u{E000}PH\(idx)\u{E001}"
            idx += 1
            placeholders[token] = htmlFragment
            return token
        }

        var working = raw

        // 1. Inline code `...`
        working = replaceMatches(in: working, pattern: #"`([^`\n]+)`"#) { ns, m in
            let code = ns.substring(with: m.range(at: 1))
            return stash("<code>\(escapeHTML(code))</code>")
        }

        // 2. Inline LaTeX $...$
        working = replaceMatches(in: working, pattern: #"\$([^\$\n]+?)\$"#) { ns, m in
            let expr = ns.substring(with: m.range(at: 1))
            return stash("<span class=\"math-inline\">\(escapeHTML(renderLaTeXUnicode(expr)))</span>")
        }

        // 3. Images ![alt](src)
        working = replaceMatches(in: working, pattern: #"!\[([^\[\]]*)\]\(([^\)\s]+)\)"#) { ns, m in
            let alt = escapeHTML(ns.substring(with: m.range(at: 1)))
            let src = escapeHTML(ns.substring(with: m.range(at: 2)))
            return stash("<img src=\"\(src)\" alt=\"\(alt)\" />")
        }

        // 4. Editable Folia document reference links: [Editable Label](folia://doc/key#pN)
        working = replaceMatches(in: working, pattern: #"\[([^\[\]\n]+)\]\(folia://doc/([^\)#\s]+?)(?:#p?(\d+))?\)"#) { ns, m in
            let label = escapeHTML(ns.substring(with: m.range(at: 1)))
            let key = ns.substring(with: m.range(at: 2))
            let page = m.range(at: 3).location != NSNotFound ? ns.substring(with: m.range(at: 3)) : nil
            let href = foliaRefHref(key: key, page: page)
            return stash("<a class=\"folia-ref\" href=\"\(href)\">\(label)</a>")
        }

        // 5. Wiki links [[key#pN|Label]] or [[key#pN]]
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

        // 6. Standard Markdown links [label](url)
        working = replaceMatches(in: working, pattern: #"\[([^\[\]\n]+)\]\(([^\)\s]+)\)"#) { ns, m in
            let label = escapeHTML(ns.substring(with: m.range(at: 1)))
            let url = escapeHTML(ns.substring(with: m.range(at: 2)))
            return stash("<a href=\"\(url)\">\(label)</a>")
        }

        // 7. cite:key@pN
        working = replaceMatches(in: working, pattern: #"\bcite:([A-Za-z0-9_\-\.]+)(?:@p?(\d+))?"#) { ns, m in
            let key = ns.substring(with: m.range(at: 1))
            let page = m.range(at: 2).location != NSNotFound ? ns.substring(with: m.range(at: 2)) : nil
            let href = foliaRefHref(key: key, page: page)
            let label = page.map { "\(key) p.\($0)" } ?? key
            return stash("<a class=\"folia-ref\" href=\"\(href)\">\(escapeHTML(label))</a>")
        }

        // Escape remaining raw HTML characters
        result = escapeHTML(working)

        // 8. Bold, italic, strikethrough
        result = replaceMatches(in: result, pattern: #"\*\*(.+?)\*\*"#) { ns, m in
            "<strong>\(ns.substring(with: m.range(at: 1)))</strong>"
        }
        result = replaceMatches(in: result, pattern: #"(?<!\*)\*(?!\*)(.+?)(?<!\*)\*(?!\*)"#) { ns, m in
            "<em>\(ns.substring(with: m.range(at: 1)))</em>"
        }
        result = replaceMatches(in: result, pattern: #"~~(.+?)~~"#) { ns, m in
            "<del>\(ns.substring(with: m.range(at: 1)))</del>"
        }

        // Restore stashed HTML fragments
        for (token, fragment) in placeholders {
            result = result.replacingOccurrences(of: token, with: fragment)
        }
        return result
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
