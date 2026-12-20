import Foundation

/// Tokenizes mixed CJK + Latin text for SQLite FTS5 `unicode61`.
/// CJK characters are separated by spaces so 1-, 2-, and multi-character Chinese/Japanese/Korean
/// substrings match cleanly via FTS5 phrase queries while Latin words retain full prefix search.
public enum CJKTokenizer {
    public static func indexableText(_ text: String) -> String {
        guard !text.isEmpty else { return "" }
        var output = String()
        output.reserveCapacity(text.count + text.count / 3)

        var previousWasCJK = false
        for scalar in text.unicodeScalars {
            let currentIsCJK = isCJKScalar(scalar)
            if currentIsCJK {
                if !output.isEmpty && !output.hasSuffix(" ") {
                    output.append(" ")
                }
                output.unicodeScalars.append(scalar)
                output.append(" ")
                previousWasCJK = true
            } else {
                if previousWasCJK && !output.hasSuffix(" ") {
                    output.append(" ")
                }
                output.unicodeScalars.append(scalar)
                previousWasCJK = false
            }
        }
        return output
    }

    /// Converts a user search query into a safe, injection-free FTS5 MATCH expression.
    public static func buildFTSQuery(from rawQuery: String) -> String? {
        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let segments = trimmed.split(whereSeparator: { $0.isWhitespace })
        var clauses: [String] = []

        for segment in segments {
            let word = String(segment)
            let runs = splitIntoScriptRuns(word)
            for run in runs {
                if run.isCJK {
                    let spaced = run.text.unicodeScalars.map { String($0) }.joined(separator: " ")
                    clauses.append("\"\(spaced)\"")
                } else {
                    let cleaned = run.text.unicodeScalars
                        .filter { CharacterSet.alphanumerics.contains($0) || $0 == "_" || $0 == "-" }
                        .map { String($0) }
                        .joined()
                    guard !cleaned.isEmpty else { continue }
                    if cleaned.contains("-") {
                        clauses.append("\"\(cleaned)\"")
                    } else {
                        clauses.append("\(cleaned)*")
                    }
                }
            }
        }

        guard !clauses.isEmpty else { return nil }
        return clauses.joined(separator: " AND ")
    }

    private struct ScriptRun {
        let text: String
        let isCJK: Bool
    }

    private static func splitIntoScriptRuns(_ input: String) -> [ScriptRun] {
        var runs: [ScriptRun] = []
        var buffer = ""
        var currentCJK: Bool?

        for scalar in input.unicodeScalars {
            let isCJK = isCJKScalar(scalar)
            if let active = currentCJK, active != isCJK {
                if !buffer.isEmpty {
                    runs.append(ScriptRun(text: buffer, isCJK: active))
                    buffer = ""
                }
            }
            currentCJK = isCJK
            buffer.unicodeScalars.append(scalar)
        }
        if let active = currentCJK, !buffer.isEmpty {
            runs.append(ScriptRun(text: buffer, isCJK: active))
        }
        return runs
    }

    public static func isCJKScalar(_ scalar: UnicodeScalar) -> Bool {
        let v = scalar.value
        return (0x4E00...0x9FFF).contains(v)
            || (0x3400...0x4DBF).contains(v)
            || (0x20000...0x2A6DF).contains(v)
            || (0x3040...0x30FF).contains(v)
            || (0xAC00...0xD7AF).contains(v)
    }

    public static func makeExcerpt(from rawText: String, query: String, maxLength: Int = 180) -> String {
        let compact = rawText.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard compact.count > maxLength else { return compact }

        let tokens = query
            .split(whereSeparator: { $0.isWhitespace })
            .map { String($0) }
            .filter { !$0.isEmpty }

        for token in tokens {
            if let range = compact.range(of: token, options: [.caseInsensitive, .diacriticInsensitive]) {
                let matchStart = compact.distance(from: compact.startIndex, to: range.lowerBound)
                let startOffset = max(0, matchStart - maxLength / 3)
                let startIdx = compact.index(compact.startIndex, offsetBy: startOffset)
                let endOffset = min(compact.count, startOffset + maxLength)
                let endIdx = compact.index(compact.startIndex, offsetBy: endOffset)
                let prefix = startOffset > 0 ? "…" : ""
                let suffix = endOffset < compact.count ? "…" : ""
                return prefix + String(compact[startIdx..<endIdx]) + suffix
            }
        }
        return String(compact.prefix(maxLength)) + "…"
    }
}
