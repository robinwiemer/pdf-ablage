import Foundation
import Darwin

public enum FileMetadata {
    // File Provider placeholders on macOS use SF_DATALESS. stat reads metadata,
    // not file contents, and therefore does not hydrate an online-only PDF.
    public static func availability(at url: URL) -> Availability {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return .unknown }
        if info.st_flags & UInt32(SF_DATALESS) != 0 { return .onlineOnly }
        if let values = try? url.resourceValues(forKeys: [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey]),
           values.isUbiquitousItem == true,
           values.ubiquitousItemDownloadingStatus == .notDownloaded { return .onlineOnly }
        return .local
    }

    public static func file(at url: URL, rootID: UUID, relativePath: String) throws -> PDFFile {
        let values = try url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
        return PDFFile(rootID: rootID, relativePath: relativePath, url: url,
                       modifiedAt: values.contentModificationDate ?? .distantPast,
                       byteCount: Int64(values.fileSize ?? 0), availability: availability(at: url))
    }

    public static func containedURL(root: URL, relativePath: String) throws -> URL {
        guard !relativePath.hasPrefix("/"), !relativePath.split(separator: "/").contains("..") else { throw AblageError.outsideFolder }
        let base = root.resolvingSymlinksInPath().standardizedFileURL
        // Resolve every existing ancestor, even when the final leaf doesn't yet
        // exist. realpath-style resolution of the whole missing path is insufficient.
        var result = base
        for component in relativePath.split(separator: "/") {
            result = result.appendingPathComponent(String(component)).resolvingSymlinksInPath().standardizedFileURL
            guard result.path == base.path || result.path.hasPrefix(base.path + "/") else { throw AblageError.outsideFolder }
        }
        return result
    }
}

public enum FolderScanner {
    public static func scan(root: URL, id: UUID) throws -> FolderScan {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: root.path, isDirectory: &isDirectory), isDirectory.boolValue else { throw AblageError.unavailable }
        var files: [PDFFile] = []
        var warnings: [String] = []
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .isPackageKey, .isRegularFileKey]
        func walk(_ directory: URL, path: String, depth: Int) throws -> FolderNode {
            try Task.checkCancellation()
            var node = FolderNode(rootID: id, relativePath: path, url: directory)
            guard depth < 128 else { warnings.append("Ordnerstruktur zu tief: \(path)"); return node }
            let items: [URL]
            do {
                items = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles])
            } catch {
                if path.isEmpty { throw error }
                warnings.append("\(path): \(error.localizedDescription)")
                return node
            }
            for item in items.sorted(by: { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }) {
                try Task.checkCancellation()
                do {
                    let values = try item.resourceValues(forKeys: keys)
                    // Avoid loops and accidentally traversing a linked directory outside a grant.
                    guard values.isSymbolicLink != true, values.isPackage != true else { continue }
                    let relative = path.isEmpty ? item.lastPathComponent : path + "/" + item.lastPathComponent
                    if values.isDirectory == true {
                        node.children.append(try walk(item, path: relative, depth: depth + 1))
                    } else if values.isRegularFile == true && item.pathExtension.lowercased() == "pdf" {
                        files.append(try FileMetadata.file(at: item, rootID: id, relativePath: relative))
                    }
                } catch is CancellationError { throw CancellationError() }
                catch { warnings.append("\(item.lastPathComponent): \(error.localizedDescription)") }
            }
            return node
        }
        let tree = try walk(root, path: "", depth: 0)
        return FolderScan(tree: tree, files: files, warnings: warnings)
    }
}

public enum CoordinatedRead {
    public static func perform<T>(url: URL, coordinator: NSFileCoordinator = NSFileCoordinator(), _ body: (URL) throws -> T) throws -> T {
        var coordinationError: NSError?
        var result: Result<T, Error>?
        coordinator.coordinate(readingItemAt: url, options: [], error: &coordinationError) { coordinatedURL in
            result = Result { try body(coordinatedURL) }
        }
        if let result { return try result.get() }
        throw coordinationError ?? CocoaError(.fileReadUnknown)
    }
}

public actor FileOperations {
    public init() {}

    public static func validatedName(_ name: String) throws -> String {
        let result = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !result.isEmpty, result != ".", result != "..", !result.contains("/"), !result.contains(":"), !result.contains("\0"), !result.hasPrefix(".") else { throw AblageError.invalidName }
        return result
    }

    public func createFolder(in parent: URL, name: String) throws -> URL {
        let destination = parent.appendingPathComponent(try Self.validatedName(name), isDirectory: true)
        try write(at: destination) { url in
            guard !FileManager.default.fileExists(atPath: url.path) else { throw AblageError.destinationExists }
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        }
        return destination
    }

    public func copyPDF(from source: URL, into directory: URL) throws -> URL {
        try importPDF(from: source, into: directory).url
    }

    public func importPDF(from source: URL, into directory: URL) throws -> PDFImportResult {
        guard source.isFileURL, source.pathExtension.lowercased() == "pdf" else { throw AblageError.unreadablePDF }
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        let originalTarget = directory.appendingPathComponent(source.lastPathComponent)
        if originalTarget.standardizedFileURL.resolvingSymlinksInPath() == source.standardizedFileURL.resolvingSymlinksInPath() { return PDFImportResult(url: source, warning: nil) }
        var destination: URL?
        var metadataWarning: String?
        var failure: Error?
        var coordinationError: NSError?
        NSFileCoordinator().coordinate(readingItemAt: source, options: [.withoutChanges], writingItemAt: directory, options: [.forMerging], error: &coordinationError) { readURL, parentURL in
            do {
                try Task.checkCancellation()
                let staging = parentURL.appendingPathComponent(".pdfablage-import-" + UUID().uuidString)
                defer { try? FileManager.default.removeItem(at: staging) }
                try FileManager.default.copyItem(at: readURL, to: staging)
                try Task.checkCancellation()
                if let date = DocumentDate.fromFilename(source.lastPathComponent) {
                    do { _ = try PDFDateMetadata.writeCoordinatedFile(staging, date: date, onlyIfMissing: true) }
                    catch is CancellationError { throw CancellationError() }
                    catch { metadataWarning = "\(source.lastPathComponent): Datum nicht im PDF gespeichert. \(error.localizedDescription)" }
                }
                let target = Self.uniqueDestination(in: parentURL, name: source.lastPathComponent)
                // moveItem refuses to overwrite; a concurrent external collision is safe.
                try FileManager.default.moveItem(at: staging, to: target)
                destination = target
            } catch { failure = error }
        }
        if let failure { throw failure }
        if let coordinationError { throw coordinationError }
        guard let destination else { throw CocoaError(.fileWriteUnknown) }
        return PDFImportResult(url: destination, warning: metadataWarning)
    }

    public func setDocumentDate(_ file: PDFFile, to date: DocumentDate, onlyIfMissing: Bool = false) throws -> PDFDateWriteResult {
        var coordinationError: NSError?
        var result: Result<PDFDateWriteResult, Error>?
        NSFileCoordinator().coordinate(writingItemAt: file.url, options: .forReplacing, error: &coordinationError) { url in
            result = Result {
                let before = try FileMetadata.file(at: url, rootID: file.rootID, relativePath: file.relativePath)
                guard before.fingerprint == file.fingerprint else { throw AblageError.changedDuringRead }
                let (stored, changed) = try PDFDateMetadata.writeCoordinatedFile(url, date: date, onlyIfMissing: onlyIfMissing)
                var updated = try FileMetadata.file(at: url, rootID: file.rootID, relativePath: file.relativePath)
                updated.documentDate = stored; updated.dateSource = .pdf
                return PDFDateWriteResult(original: before, updated: updated, date: stored, changed: changed)
            }
        }
        if let result { return try result.get() }
        throw coordinationError ?? CocoaError(.fileWriteUnknown)
    }

    public func renamePDF(_ source: URL, to name: String) throws -> URL {
        var clean = try Self.validatedName(name)
        if (clean as NSString).pathExtension.lowercased() != "pdf" { clean += ".pdf" }
        let destination = source.deletingLastPathComponent().appendingPathComponent(clean)
        if source == destination { return source }
        try move(source, to: destination)
        return destination
    }

    public func movePDF(_ source: URL, into directory: URL) throws -> URL {
        if source.deletingLastPathComponent().standardizedFileURL == directory.standardizedFileURL { return source }
        let destination = Self.uniqueDestination(in: directory, name: source.lastPathComponent)
        try move(source, to: destination)
        return destination
    }

    public func moveFolder(_ source: URL, into directory: URL) throws -> URL {
        func checkedDirectory(_ url: URL) throws -> URL {
            let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard values.isDirectory == true, values.isSymbolicLink != true else { throw AblageError.unavailable }
            return url.standardizedFileURL.resolvingSymlinksInPath()
        }
        let original = try checkedDirectory(source), parent = try checkedDirectory(directory)
        guard parent.path != original.path, !parent.path.hasPrefix(original.path + "/") else { throw AblageError.invalidFolderMove }
        if original.deletingLastPathComponent().path == parent.path { return original }
        var target = parent.appendingPathComponent(original.lastPathComponent, isDirectory: true)
        var suffix = 2
        while FileManager.default.fileExists(atPath: target.path) {
            target = parent.appendingPathComponent("\(original.lastPathComponent) (\(suffix))", isDirectory: true)
            suffix += 1
        }
        // Recheck inside the coordinated operation. A concurrent collision must
        // fail rather than merge trees or overwrite another directory.
        try move(original, to: target, validate: { oldURL, newURL in
            let currentSource = try checkedDirectory(oldURL)
            let currentParent = try checkedDirectory(newURL.deletingLastPathComponent())
            guard currentSource.path == original.path, currentParent.path == parent.path else { throw AblageError.outsideFolder }
            guard currentParent.path != currentSource.path, !currentParent.path.hasPrefix(currentSource.path + "/") else { throw AblageError.invalidFolderMove }
        })
        return target
    }

    private func move(_ source: URL, to destination: URL, validate: ((URL, URL) throws -> Void)? = nil) throws {
        let coordinator = NSFileCoordinator()
        var coordinationError: NSError?
        var failure: Error?
        coordinator.coordinate(writingItemAt: source, options: [.forMoving], writingItemAt: destination, options: [], error: &coordinationError) { oldURL, newURL in
            do {
                try Task.checkCancellation()
                try validate?(oldURL, newURL)
                guard !FileManager.default.fileExists(atPath: newURL.path) else { throw AblageError.destinationExists }
                coordinator.item(at: oldURL, willMoveTo: newURL)
                try FileManager.default.moveItem(at: oldURL, to: newURL)
                coordinator.item(at: oldURL, didMoveTo: newURL)
            } catch { failure = error }
        }
        if let failure { throw failure }
        if let coordinationError { throw coordinationError }
    }

    private func write(at url: URL, body: (URL) throws -> Void) throws {
        var coordinationError: NSError?
        var failure: Error?
        NSFileCoordinator().coordinate(writingItemAt: url, options: [], error: &coordinationError) { target in
            do { try body(target) } catch { failure = error }
        }
        if let failure { throw failure }
        if let coordinationError { throw coordinationError }
    }

    private static func uniqueDestination(in directory: URL, name: String) -> URL {
        let ext = (name as NSString).pathExtension
        let stem = (name as NSString).deletingPathExtension
        var candidate = directory.appendingPathComponent(name)
        var suffix = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = directory.appendingPathComponent("\(stem) (\(suffix))" + (ext.isEmpty ? "" : "." + ext))
            suffix += 1
        }
        return candidate
    }
}
