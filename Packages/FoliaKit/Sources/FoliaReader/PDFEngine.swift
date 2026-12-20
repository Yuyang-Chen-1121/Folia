import AppKit
import FoliaCore
import Foundation
import PDFKit

public struct PDFOutlineNode: Identifiable, Hashable, Sendable {
    public let id: String
    public let label: String
    public let pageIndex: Int?
    public let children: [PDFOutlineNode]

    public init(id: String = UUID().uuidString, label: String, pageIndex: Int?, children: [PDFOutlineNode] = []) {
        self.id = id
        self.label = label
        self.pageIndex = pageIndex
        self.children = children
    }
}

public enum PDFEngine {
    public static func extractOutline(from document: PDFDocument) -> [PDFOutlineNode] {
        guard let root = document.outlineRoot else { return [] }
        return children(of: root, in: document, pathPrefix: "root")
    }

    private static func children(of outline: PDFOutline, in document: PDFDocument, pathPrefix: String) -> [PDFOutlineNode] {
        var result: [PDFOutlineNode] = []
        for idx in 0..<outline.numberOfChildren {
            guard let child = outline.child(at: idx) else { continue }
            let label = child.label?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "Section \(idx + 1)"
            let pageIndex = child.destination?.page.map { document.index(for: $0) }
            let nodeID = "\(pathPrefix).\(idx)"
            result.append(PDFOutlineNode(
                id: nodeID,
                label: label,
                pageIndex: pageIndex,
                children: children(of: child, in: document, pathPrefix: nodeID)
            ))
        }
        return result
    }

    /// Extracts 1-based page text segments for SQLite FTS5 indexing.
    public static func extractPageSegments(from url: URL) -> [(location: Int, text: String)] {
        guard let pdf = PDFDocument(url: url) else { return [] }
        var segments: [(Int, String)] = []
        segments.reserveCapacity(pdf.pageCount)
        for idx in 0..<pdf.pageCount {
            if let text = pdf.page(at: idx)?.string {
                let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !cleaned.isEmpty {
                    segments.append((idx + 1, cleaned))
                }
            }
        }
        return segments
    }

    /// Writes a Folia AnnotationItem to the PDF's standard Annotation layer and optionally saves the file.
    @discardableResult
    public static func applyAnnotation(
        _ item: AnnotationItem,
        to document: PDFDocument,
        persistTo url: URL? = nil
    ) throws -> [PDFAnnotation] {
        guard let page = document.page(at: item.pageIndex) else {
            throw FoliaError.invalidInput("PDF page index \(item.pageIndex) out of range")
        }

        let color = nsColor(fromHex: item.colorHex)
        var created: [PDFAnnotation] = []
        let rects = item.bounds.isEmpty
            ? [CGRect(x: 40, y: 40, width: 120, height: 24)]
            : item.bounds.map { CGRect(x: $0.x, y: $0.y, width: $0.width, height: $0.height) }

        switch item.kind {
        case .highlight:
            for rect in rects {
                let ann = PDFAnnotation(bounds: rect, forType: .highlight, withProperties: nil)
                ann.color = color.withAlphaComponent(0.45)
                ann.contents = item.noteText ?? item.selectedText
                ann.userName = "Folia:\(item.id)"
                page.addAnnotation(ann)
                created.append(ann)
            }
        case .underline:
            for rect in rects {
                let ann = PDFAnnotation(bounds: rect, forType: .underline, withProperties: nil)
                ann.color = color
                ann.contents = item.noteText ?? item.selectedText
                ann.userName = "Folia:\(item.id)"
                page.addAnnotation(ann)
                created.append(ann)
            }
        case .note:
            let anchor = rects.first ?? CGRect(x: 40, y: 40, width: 24, height: 24)
            let noteBounds = CGRect(x: anchor.minX, y: anchor.minY, width: max(anchor.width, 24), height: max(anchor.height, 24))
            let ann = PDFAnnotation(bounds: noteBounds, forType: .text, withProperties: nil)
            ann.color = color
            ann.contents = item.noteText ?? item.selectedText
            ann.userName = "Folia:\(item.id)"
            page.addAnnotation(ann)
            created.append(ann)
        case .excerpt:
            for rect in rects {
                let ann = PDFAnnotation(bounds: rect, forType: .square, withProperties: nil)
                ann.color = color
                ann.interiorColor = color.withAlphaComponent(0.12)
                ann.contents = item.noteText ?? item.selectedText
                ann.userName = "Folia:\(item.id)"
                page.addAnnotation(ann)
                created.append(ann)
            }
        }

        if let url {
            guard document.write(to: url) else {
                throw FoliaError.invalidInput("Failed to persist PDF annotations to \(url.lastPathComponent)")
            }
        }
        return created
    }

    public static func removeAnnotation(id: String, onPage pageIndex: Int, from document: PDFDocument, persistTo url: URL? = nil) {
        guard let page = document.page(at: pageIndex) else { return }
        let tag = "Folia:\(id)"
        for ann in page.annotations where ann.userName == tag {
            page.removeAnnotation(ann)
        }
        if let url {
            _ = document.write(to: url)
        }
    }

    /// Removes all PDFAnnotations belonging to a Folia AnnotationItem (matching by Folia tag first,
    /// and falling back to annotation type + bounds proximity for external/imported annotations).
    @discardableResult
    public static func removeAnnotation(
        _ item: AnnotationItem,
        from document: PDFDocument,
        persistTo url: URL? = nil
    ) -> Bool {
        guard let page = document.page(at: item.pageIndex) else { return false }
        let tag = "Folia:\(item.id)"
        var removedCount = 0

        for ann in page.annotations where ann.userName == tag {
            page.removeAnnotation(ann)
            removedCount += 1
        }

        // Fallback: match imported or untagged annotations by kind + overlapping bounds
        if removedCount == 0 && !item.bounds.isEmpty {
            let expectedTypes: Set<String>
            switch item.kind {
            case .highlight: expectedTypes = ["Highlight"]
            case .underline: expectedTypes = ["Underline"]
            case .note: expectedTypes = ["Text", "FreeText"]
            case .excerpt: expectedTypes = ["Square"]
            }

            let targetRects = item.bounds.map {
                CGRect(x: $0.x, y: $0.y, width: $0.width, height: $0.height).insetBy(dx: -3, dy: -3)
            }

            for ann in page.annotations {
                guard let t = ann.type, expectedTypes.contains(t) else { continue }
                let matchesBounds = targetRects.contains { rect in
                    rect.intersects(ann.bounds) &&
                        abs(rect.midX - ann.bounds.midX) < max(rect.width * 0.5, 24) &&
                        abs(rect.midY - ann.bounds.midY) < max(rect.height * 0.5, 16)
                }
                if matchesBounds {
                    page.removeAnnotation(ann)
                    removedCount += 1
                }
            }
        }

        if removedCount > 0, let url {
            _ = document.write(to: url)
        }
        return removedCount > 0
    }

    /// Computes the matching Folia AnnotationItem ID for any PDFAnnotation on a page.
    public static func annotationID(
        for annotation: PDFAnnotation,
        on page: PDFPage,
        pageIndex: Int,
        documentID: String
    ) -> String {
        if let userName = annotation.userName, userName.hasPrefix("Folia:") {
            return String(userName.dropFirst("Folia:".count))
        }
        let selectedText = page.selection(for: annotation.bounds)?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return FileHasher.sha256(of: "\(documentID):\(pageIndex):\(annotation.bounds.origin.x):\(annotation.bounds.origin.y):\(selectedText)")
            .prefix(24).description
    }

    /// Reads standard PDF annotations already present in a PDF file (cross-app compatibility).
    public static func extractStandardAnnotations(from url: URL, documentID: String) -> [AnnotationItem] {
        guard let pdf = PDFDocument(url: url) else { return [] }
        var items: [AnnotationItem] = []

        for pageIndex in 0..<pdf.pageCount {
            guard let page = pdf.page(at: pageIndex) else { continue }
            for ann in page.annotations {
                let type = ann.type ?? ""
                let kind: AnnotationKind
                switch type {
                case "Highlight": kind = .highlight
                case "Underline": kind = .underline
                case "Text", "FreeText": kind = .note
                case "Square": kind = .excerpt
                default: continue
                }

                let selectedText = page.selection(for: ann.bounds)?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let noteText = ann.contents?.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !selectedText.isEmpty || !(noteText ?? "").isEmpty else { continue }

                let stableID: String
                if let userName = ann.userName, userName.hasPrefix("Folia:") {
                    stableID = String(userName.dropFirst("Folia:".count))
                } else {
                    stableID = FileHasher.sha256(of: "\(documentID):\(pageIndex):\(ann.bounds.origin.x):\(ann.bounds.origin.y):\(selectedText)")
                        .prefix(24).description
                }

                let rect = AnnotationRect(
                    x: Double(ann.bounds.origin.x),
                    y: Double(ann.bounds.origin.y),
                    width: Double(ann.bounds.size.width),
                    height: Double(ann.bounds.size.height)
                )

                items.append(AnnotationItem(
                    id: stableID,
                    documentID: documentID,
                    kind: kind,
                    pageIndex: pageIndex,
                    bounds: [rect],
                    selectedText: selectedText,
                    noteText: noteText,
                    colorHex: hexString(from: ann.color)
                ))
            }
        }
        return items
    }

    public static func nsColor(fromHex hex: String) -> NSColor {
        let cleaned = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        guard cleaned.count == 6, let value = UInt64(cleaned, radix: 16) else {
            return .systemYellow
        }
        let r = CGFloat((value >> 16) & 0xFF) / 255.0
        let g = CGFloat((value >> 8) & 0xFF) / 255.0
        let b = CGFloat(value & 0xFF) / 255.0
        return NSColor(srgbRed: r, green: g, blue: b, alpha: 1.0)
    }

    public static func hexString(from color: NSColor) -> String {
        guard let rgb = color.usingColorSpace(.sRGB) else { return "#FFD60A" }
        let r = Int(round(rgb.redComponent * 255))
        let g = Int(round(rgb.greenComponent * 255))
        let b = Int(round(rgb.blueComponent * 255))
        return String(format: "#%02X%02X%02X", r, g, b)
    }
}
