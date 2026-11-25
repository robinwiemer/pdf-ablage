import Foundation
import PDFKit
import CoreGraphics
import CryptoKit

public enum PDFDateError: LocalizedError {
    case encrypted, signed, readOnly, validationFailed, archival
    public var errorDescription: String? {
        switch self {
        case .encrypted: return "Verschlüsselte oder gesperrte PDFs werden nicht neu geschrieben."
        case .signed: return "Dieses PDF enthält eine digitale Signatur oder ein Signaturfeld und wird nicht verändert."
        case .readOnly: return "Dieses PDF ist schreibgeschützt."
        case .validationFailed: return "Das Datum konnte nicht gespeichert werden, ohne andere PDF-Eigenschaften zu verändern. Die Datei bleibt erhalten."
        case .archival: return "Bei diesem Archiv-PDF kann die PDF/A-Konformität beim Ergänzen von Metadaten nicht garantiert werden. Die Datei wird nicht verändert."
        }
    }
}

public struct PDFImportResult: Sendable {
    public let url: URL
    public let warning: String?
}
public struct PDFDateWriteResult: Sendable {
    public let original: PDFFile
    public let updated: PDFFile
    public let date: DocumentDate
    public let changed: Bool
}

public enum PDFDateMetadata {
    public static let key = PDFDocumentAttribute(rawValue: "PDFAblageDocumentDate")
    public static func read(from url: URL) throws -> DocumentDate? {
        try CoordinatedRead.perform(url: url) { location in
            guard let document = PDFDocument(url: location) else { throw AblageError.unreadablePDF }
            guard !document.isLocked else { throw PDFDateError.encrypted }
            return date(in: document)
        }
    }
    private static func date(in document: PDFDocument) -> DocumentDate? {
        guard let raw = document.documentAttributes?[key] as? String else { return nil }
        return DocumentDate(isoValue: raw)
    }

    // The caller owns coordinated write access, including for an import's hidden
    // staging file. Nested file coordination here could deadlock the directory.
    static func writeCoordinatedFile(_ url: URL, date proposed: DocumentDate, onlyIfMissing: Bool) throws -> (DocumentDate, Bool) {
        try Task.checkCancellation()
        guard let original = PDFDocument(url: url) else { throw AblageError.unreadablePDF }
        let previous = date(in: original)
        if let previous, onlyIfMissing || previous == proposed { return (previous, false) }
        guard !original.isEncrypted, !original.isLocked else { throw PDFDateError.encrypted }
        let permissions = (try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)?.intValue ?? 0
        guard FileManager.default.isWritableFile(atPath: url.path), permissions & 0o222 != 0 else { throw PDFDateError.readOnly }
        guard !hasSignature(original) else { throw PDFDateError.signed }
        let originalXMP = metadataStream(original.documentRef?.catalog)
        if let originalXMP, let xml = String(data: originalXMP, encoding: .utf8), xml.range(of: "pdfaid:part", options: .caseInsensitive) != nil { throw PDFDateError.archival }
        let candidateURL = url.deletingLastPathComponent().appendingPathComponent(".pdfablage-date-" + UUID().uuidString + ".pdf")
        defer { try? FileManager.default.removeItem(at: candidateURL) }
        let originalAttributes = original.documentAttributes ?? [:]
        let oldAnnotations = annotationValues(original)
        let oldOutlines = outlineValues(original)
        let oldAttachments = attachments(original.documentRef?.catalog)
        var attributes = originalAttributes
        attributes[key] = proposed.isoValue
        original.documentAttributes = attributes
        guard original.write(to: candidateURL, withOptions: [
            .burnInAnnotationsOption: false, .saveTextFromOCROption: false,
            .saveImagesAsJPEGOption: false, .optimizeImagesForScreenOption: false
        ]), let candidate = PDFDocument(url: candidateURL), date(in: candidate) == proposed,
              candidate.pageCount == original.pageCount,
              (0..<original.pageCount).allSatisfy({ original.page(at: $0)?.string == candidate.page(at: $0)?.string }),
              annotationValues(candidate) == oldAnnotations, outlineValues(candidate) == oldOutlines,
              attachments(candidate.documentRef?.catalog) == oldAttachments,
              metadataStream(candidate.documentRef?.catalog) == originalXMP else { throw PDFDateError.validationFailed }
        for (key, value) in originalAttributes where key != AnyHashable(Self.key) {
            guard let expected = value as? NSObject, let actual = candidate.documentAttributes?[key] as? NSObject, expected.isEqual(actual) else { throw PDFDateError.validationFailed }
        }
        for index in 0..<original.pageCount {
            try Task.checkCancellation()
            try autoreleasepool {
                guard let before = original.documentRef?.page(at: index + 1), let after = candidate.documentRef?.page(at: index + 1),
                      before.getBoxRect(.mediaBox) == after.getBoxRect(.mediaBox),
                      before.getBoxRect(.cropBox) == after.getBoxRect(.cropBox),
                      before.getBoxRect(.bleedBox) == after.getBoxRect(.bleedBox),
                      before.getBoxRect(.trimBox) == after.getBoxRect(.trimBox),
                      before.getBoxRect(.artBox) == after.getBoxRect(.artBox), before.rotationAngle == after.rotationAngle,
                      let hash = renderedHash(before), renderedHash(after) == hash else { throw PDFDateError.validationFailed }
            }
        }
        try Task.checkCancellation()
        _ = try FileManager.default.replaceItemAt(url, withItemAt: candidateURL)
        return (proposed, true)
    }

    private static func hasSignature(_ document: PDFDocument) -> Bool {
        guard let catalog = document.documentRef?.catalog else { return false }
        var permissions: CGPDFDictionaryRef?
        if CGPDFDictionaryGetDictionary(catalog, "Perms", &permissions), let permissions {
            var signature: CGPDFDictionaryRef?
            if CGPDFDictionaryGetDictionary(permissions, "DocMDP", &signature) { return true }
        }
        func fields(_ dictionary: CGPDFDictionaryRef, depth: Int) -> Bool {
            guard depth < 100 else { return true }
            var type: UnsafePointer<CChar>?
            if CGPDFDictionaryGetName(dictionary, "FT", &type), let type, String(cString: type) == "Sig" { return true }
            for name in ["Fields", "Kids"] {
                var array: CGPDFArrayRef?
                if CGPDFDictionaryGetArray(dictionary, name, &array), let array {
                    for index in 0..<CGPDFArrayGetCount(array) {
                        var child: CGPDFDictionaryRef?
                        if CGPDFArrayGetDictionary(array, index, &child), let child, fields(child, depth: depth + 1) { return true }
                    }
                }
            }
            return false
        }
        var form: CGPDFDictionaryRef?
        if CGPDFDictionaryGetDictionary(catalog, "AcroForm", &form), let form, fields(form, depth: 0) { return true }
        for index in 0..<document.pageCount {
            if document.page(at: index)?.annotations.contains(where: { $0.widgetFieldType == .signature }) == true { return true }
        }
        return false
    }
    private static func metadataStream(_ dictionary: CGPDFDictionaryRef?) -> Data? {
        guard let dictionary else { return nil }
        var stream: CGPDFStreamRef?
        guard CGPDFDictionaryGetStream(dictionary, "Metadata", &stream), let stream else { return nil }
        var format = CGPDFDataFormat.raw
        return CGPDFStreamCopyData(stream, &format) as Data?
    }
    private static func annotationValues(_ document: PDFDocument) -> [[String]] {
        (0..<document.pageCount).map { index in
            (document.page(at: index)?.annotations ?? []).map { annotation in
                [annotation.type ?? "", NSStringFromRect(annotation.bounds), annotation.contents ?? "", annotation.userName ?? "", annotation.widgetFieldType.rawValue, annotation.fieldName ?? "", annotation.widgetStringValue ?? ""].joined(separator: "\u{1f}")
            }
        }
    }
    private static func outlineValues(_ document: PDFDocument) -> [String] {
        func walk(_ item: PDFOutline) -> [String] {
            let page = item.destination?.page.map { document.index(for: $0) } ?? -1
            return ["\(item.label ?? ""):\(page):\(item.numberOfChildren)"] + (0..<item.numberOfChildren).flatMap { item.child(at: $0).map(walk) ?? [] }
        }
        return document.outlineRoot.map(walk) ?? []
    }
    private static func attachments(_ catalog: CGPDFDictionaryRef?) -> [String: String] {
        guard let catalog else { return [:] }
        var result: [String: String] = [:]
        func add(_ spec: CGPDFDictionaryRef, at key: String) {
            var ef: CGPDFDictionaryRef?
            guard CGPDFDictionaryGetDictionary(spec, "EF", &ef), let ef else { return }
            // Associated files (e.g. invoice XML) may use /UF and may occur only
            // in /AF rather than the older /Names/EmbeddedFiles name tree.
            for variant in ["F", "UF", "DOS", "Mac", "Unix"] {
                var stream: CGPDFStreamRef?
                if CGPDFDictionaryGetStream(ef, variant, &stream), let stream {
                    var format = CGPDFDataFormat.raw
                    result[key + "/" + variant] = (CGPDFStreamCopyData(stream, &format) as Data?).map { SHA256.hash(data: $0).description } ?? "!unreadable"
                }
            }
        }
        func associated(_ node: CGPDFDictionaryRef, at key: String) {
            var array: CGPDFArrayRef?
            if CGPDFDictionaryGetArray(node, "AF", &array), let array {
                for index in 0..<CGPDFArrayGetCount(array) {
                    var spec: CGPDFDictionaryRef?
                    if CGPDFArrayGetDictionary(array, index, &spec), let spec { add(spec, at: key + "/AF/\(index)") }
                }
            }
        }
        func visit(_ node: CGPDFDictionaryRef, depth: Int) {
            guard depth < 100 else { result["!depth"] = "too deep"; return }
            var names: CGPDFArrayRef?
            if CGPDFDictionaryGetArray(node, "Names", &names), let names {
                for index in stride(from: 0, to: CGPDFArrayGetCount(names) - 1, by: 2) {
                    var name: CGPDFStringRef?, spec: CGPDFDictionaryRef?
                    if CGPDFArrayGetString(names, index, &name), let name, CGPDFArrayGetDictionary(names, index + 1, &spec), let spec {
                        add(spec, at: "Names/" + (CGPDFStringCopyTextString(name) as String? ?? "attachment-\(index)"))
                    }
                }
            }
            var children: CGPDFArrayRef?
            if CGPDFDictionaryGetArray(node, "Kids", &children), let children {
                for index in 0..<CGPDFArrayGetCount(children) {
                    var child: CGPDFDictionaryRef?
                    if CGPDFArrayGetDictionary(children, index, &child), let child { visit(child, depth: depth + 1) }
                }
            }
        }
        var names: CGPDFDictionaryRef?, embedded: CGPDFDictionaryRef?
        if CGPDFDictionaryGetDictionary(catalog, "Names", &names), let names,
           CGPDFDictionaryGetDictionary(names, "EmbeddedFiles", &embedded), let embedded { visit(embedded, depth: 0) }
        associated(catalog, at: "Catalog")
        func pages(_ node: CGPDFDictionaryRef, path: String, depth: Int) {
            guard depth < 100 else { result["!pages-depth"] = "too deep"; return }
            associated(node, at: path)
            var annotations: CGPDFArrayRef?
            if CGPDFDictionaryGetArray(node, "Annots", &annotations), let annotations {
                for index in 0..<CGPDFArrayGetCount(annotations) {
                    var annotation: CGPDFDictionaryRef?, spec: CGPDFDictionaryRef?
                    if CGPDFArrayGetDictionary(annotations, index, &annotation), let annotation,
                       CGPDFDictionaryGetDictionary(annotation, "FS", &spec), let spec { add(spec, at: path + "/Annot/\(index)") }
                }
            }
            var kids: CGPDFArrayRef?
            if CGPDFDictionaryGetArray(node, "Kids", &kids), let kids {
                for index in 0..<CGPDFArrayGetCount(kids) {
                    var child: CGPDFDictionaryRef?
                    if CGPDFArrayGetDictionary(kids, index, &child), let child { pages(child, path: path + "/\(index)", depth: depth + 1) }
                }
            }
        }
        var root: CGPDFDictionaryRef?
        if CGPDFDictionaryGetDictionary(catalog, "Pages", &root), let root { pages(root, path: "Pages", depth: 0) }
        return result
    }
    private static func renderedHash(_ page: CGPDFPage) -> SHA256.Digest? {
        let bounds = page.getBoxRect(.cropBox)
        guard bounds.width > 0, bounds.height > 0 else { return nil }
        let scale = min(1, 1400 / max(bounds.width, bounds.height))
        let width = max(1, Int(bounds.width * scale)), height = max(1, Int(bounds.height * scale))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue), let pixels = context.data else { return nil }
        pixels.initializeMemory(as: UInt8.self, repeating: 0, count: context.bytesPerRow * height)
        let rect = CGRect(x: 0, y: 0, width: width, height: height)
        context.setFillColor(CGColor(gray: 1, alpha: 1)); context.fill(rect)
        context.concatenate(page.getDrawingTransform(.cropBox, rect: rect, rotate: 0, preserveAspectRatio: true))
        context.drawPDFPage(page)
        return SHA256.hash(data: Data(bytes: pixels, count: context.bytesPerRow * height))
    }
}
