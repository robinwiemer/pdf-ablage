import Foundation
import PDFKit
import Vision
import CoreGraphics

public enum PDFTextExtractor {
    public static func extract(from url: URL, pageProgress: ((Int, Int) -> Void)? = nil) throws -> [ExtractedPage] {
        guard let document = PDFDocument(url: url) else { throw AblageError.unreadablePDF }
        guard !document.isLocked else { throw AblageError.lockedPDF }
        var result: [ExtractedPage] = []
        for number in 0..<document.pageCount {
            try Task.checkCancellation()
            let extracted: ExtractedPage = try autoreleasepool {
                guard let page = document.page(at: number) else { throw AblageError.unreadablePDF }
                let text = (page.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty { return ExtractedPage(number: number, text: text) }
                guard let image = image(of: page) else { throw AblageError.unreadablePDF }
                let request = VNRecognizeTextRequest()
                request.recognitionLevel = .accurate
                request.recognitionLanguages = ["de-DE", "en-US"]
                request.usesLanguageCorrection = true
                try VNImageRequestHandler(cgImage: image).perform([request])
                let recognized = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
                return ExtractedPage(number: number, text: recognized, usedOCR: true)
            }
            result.append(extracted)
            pageProgress?(number + 1, document.pageCount)
        }
        try Task.checkCancellation()
        return result
    }

    private static func image(of page: PDFPage) -> CGImage? {
        guard let reference = page.pageRef else { return nil }
        let bounds = reference.getBoxRect(.cropBox)
        guard bounds.width > 0, bounds.height > 0 else { return nil }
        let scale = min(3.0, 2600.0 / max(bounds.width, bounds.height))
        let width = max(1, Int(bounds.width * scale))
        let height = max(1, Int(bounds.height * scale))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.concatenate(reference.getDrawingTransform(.cropBox, rect: CGRect(x: 0, y: 0, width: width, height: height), rotate: 0, preserveAspectRatio: true))
        context.drawPDFPage(reference)
        return context.makeImage()
    }
}

private final class CoordinatorHandle: @unchecked Sendable {
    let value = NSFileCoordinator()
}

public actor PDFIndexWorker {
    public init() {}
    public func extract(_ file: PDFFile, allowDownload: Bool, progress: @escaping @Sendable (Int, Int) -> Void) async throws -> [ExtractedPage] {
        try Task.checkCancellation()
        guard allowDownload || FileMetadata.availability(at: file.url) == .local else { throw AblageError.unavailable }
        let coordinator = CoordinatorHandle()
        return try await withTaskCancellationHandler {
            try CoordinatedRead.perform(url: file.url, coordinator: coordinator.value) { url in
                try Task.checkCancellation()
                let before = try FileMetadata.file(at: url, rootID: file.rootID, relativePath: file.relativePath)
                guard before.fingerprint == file.fingerprint else { throw AblageError.changedDuringRead }
                let pages = try PDFTextExtractor.extract(from: url, pageProgress: progress)
                let after = try FileMetadata.file(at: url, rootID: file.rootID, relativePath: file.relativePath)
                guard before.fingerprint == after.fingerprint else { throw AblageError.changedDuringRead }
                return pages
            }
        } onCancel: { coordinator.value.cancel() }
    }
}
