import Foundation

public struct PortableDateEntry: Codable, Equatable, Sendable {
    public var date: DocumentDate
    public var source: DocumentDateSource
    public var fingerprint: String
    public init(date: DocumentDate, source: DocumentDateSource, fingerprint: String) {
        self.date = date; self.source = source == .portableCache ? .pdf : source; self.fingerprint = fingerprint
    }
}

public struct FolderPresentation: Codable, Sendable {
    public var schemaVersion = 1
    public var application = "de.robinwiemer.pdfablage"
    public var sort = DocumentSort.default
    public var dates: [String: PortableDateEntry] = [:]
    public init() {}
}

public enum PresentationError: LocalizedError {
    case unrecognizedFile(String)
    public var errorDescription: String? {
        switch self { case .unrecognizedFile(let path): return "Die vorhandene Ordnerdatei „\(path)“ ist beschädigt oder hat ein unbekanntes Format. Sie wird nicht überschrieben." }
    }
}

public actor FolderPresentationStore {
    public static let filename = "PDF-Ablage.json"
    public init() {}
    public func load(in directory: URL) throws -> FolderPresentation {
        let file = directory.appendingPathComponent(Self.filename)
        guard FileManager.default.fileExists(atPath: file.path) else { return FolderPresentation() }
        return try CoordinatedRead.perform(url: file) { try Self.decode(Self.readObject($0), at: file) }
    }

    @discardableResult
    public func merge(in directory: URL, sort: DocumentSort? = nil, dates: [String: PortableDateEntry] = [:], removing: Set<String> = []) throws -> FolderPresentation {
        let file = directory.appendingPathComponent(Self.filename)
        if sort == nil, dates.isEmpty, removing.isEmpty { return try load(in: directory) }
        var coordinationError: NSError?
        var result: Result<FolderPresentation, Error>?
        NSFileCoordinator().coordinate(writingItemAt: file, options: .forReplacing, error: &coordinationError) { target in
            result = Result {
                let exists = FileManager.default.fileExists(atPath: target.path)
                let old = exists ? try Self.readObject(target) : try Self.object(FolderPresentation())
                _ = try Self.decode(old, at: target)
                var merged = old
                if let sort { merged["sort"] = try Self.object(sort) }
                var entries = merged["dates"] as? [String: Any] ?? [:]
                for name in removing { entries.removeValue(forKey: name) }
                for (name, entry) in dates {
                    guard !name.isEmpty, !name.contains("/"), name != ".", name != ".." else { throw AblageError.outsideFolder }
                    // Preserve additional fields written by another compatible client.
                    var value = entries[name] as? [String: Any] ?? [:]
                    for (key, item) in try Self.object(entry) { value[key] = item }
                    entries[name] = value
                }
                merged["dates"] = entries
                let decoded = try Self.decode(merged, at: target)
                if !exists || !NSDictionary(dictionary: old).isEqual(to: merged) {
                    if exists {
                        let mode = (try FileManager.default.attributesOfItem(atPath: target.path)[.posixPermissions] as? NSNumber)?.intValue ?? 0
                        guard FileManager.default.isWritableFile(atPath: target.path), mode & 0o222 != 0 else { throw CocoaError(.fileWriteNoPermission) }
                    }
                    try JSONSerialization.data(withJSONObject: merged, options: [.prettyPrinted, .sortedKeys]).write(to: target, options: .atomic)
                }
                return decoded
            }
        }
        if let result { return try result.get() }
        throw coordinationError ?? CocoaError(.fileWriteUnknown)
    }
    private static func readObject(_ url: URL) throws -> [String: Any] {
        guard try url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true,
              let value = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any] else { throw PresentationError.unrecognizedFile(url.path) }
        return value
    }
    private static func decode(_ object: [String: Any], at url: URL) throws -> FolderPresentation {
        guard object["application"] as? String == "de.robinwiemer.pdfablage", object["schemaVersion"] as? Int == 1 else { throw PresentationError.unrecognizedFile(url.path) }
        do { return try JSONDecoder().decode(FolderPresentation.self, from: JSONSerialization.data(withJSONObject: object)) }
        catch { throw PresentationError.unrecognizedFile(url.path) }
    }
    private static func object<T: Encodable>(_ value: T) throws -> [String: Any] {
        try JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) as! [String: Any]
    }
}

public actor DocumentMetadataLibrary {
    public let store = FolderPresentationStore()
    private struct CachedPDF { var fingerprint: String; var date: DocumentDate? }
    private var pdfCache: [String: CachedPDF] = [:]
    public init() {}

    public func prepare(_ original: FolderScan) async throws -> FolderScan {
        var scan = original
        func nodes(_ value: FolderNode) -> [FolderNode] { [value] + value.children.flatMap(nodes) }
        let grouped = Dictionary(grouping: scan.files.indices, by: { scan.files[$0].parentPath })
        for folder in nodes(scan.tree) {
            try Task.checkCancellation()
            var presentation = FolderPresentation()
            var mayWrite = true
            do { presentation = try await store.load(in: folder.url) }
            catch { mayWrite = false; scan.metadataWarnings.append(error.localizedDescription) }
            scan.sortPreferences[folder.relativePath] = presentation.sort
            var updates: [String: PortableDateEntry] = [:]
            var removals = Set<String>()
            for index in grouped[folder.relativePath] ?? [] {
                try Task.checkCancellation()
                var file = scan.files[index]
                let prior = presentation.dates[file.name]
                let resolution = resolve(file: file, cached: prior)
                file.documentDate = resolution.0; file.dateSource = resolution.1
                scan.files[index] = file
                if let date = file.documentDate, let source = file.dateSource {
                    let entry = source == .portableCache ? prior! : PortableDateEntry(date: date, source: source, fingerprint: file.fingerprint)
                    if entry != prior { updates[file.name] = entry }
                } else if prior != nil { removals.insert(file.name) }
            }
            // Missing files may simply not have arrived from OneDrive yet. Only
            // explicit renames/moves remove their old entries.
            if mayWrite, !updates.isEmpty || !removals.isEmpty {
                do { _ = try await store.merge(in: folder.url, dates: updates, removing: removals) }
                catch { scan.metadataWarnings.append(error.localizedDescription) }
            }
        }
        return scan
    }

    private func resolve(file: PDFFile, cached: PortableDateEntry?) -> (DocumentDate?, DocumentDateSource?) {
        if file.availability == .local {
            do {
                let date: DocumentDate?
                if let hit = pdfCache[file.url.path], hit.fingerprint == file.fingerprint { date = hit.date }
                else {
                    date = try PDFDateMetadata.read(from: file.url)
                    pdfCache[file.url.path] = CachedPDF(fingerprint: file.fingerprint, date: date)
                }
                if let date { return (date, .pdf) }
                let fromName = DocumentDate.fromFilename(file.name)
                return (fromName, fromName == nil ? nil : .filename)
            } catch { /* A temporary provider/read error must not erase a portable value. */ }
        }
        if let cached, cached.source != .filename { return (cached.date, .portableCache) }
        let fromName = DocumentDate.fromFilename(file.name)
        return (fromName, fromName == nil ? nil : .filename)
    }

    public func record(_ file: PDFFile) async throws {
        pdfCache.removeValue(forKey: file.url.path)
        let directory = file.url.deletingLastPathComponent()
        let prior = try await store.load(in: directory).dates[file.name]
        let (date, source) = resolve(file: file, cached: prior)
        if let date, let source {
            try await store.merge(in: directory, dates: [file.name: PortableDateEntry(date: date, source: source, fingerprint: file.fingerprint)])
        }
    }
    public func relocated(from oldURL: URL, to newFile: PDFFile) async throws {
        guard oldURL.path != newFile.url.path else { return }
        let oldDirectory = oldURL.deletingLastPathComponent(), newDirectory = newFile.url.deletingLastPathComponent()
        let prior = try await store.load(in: oldDirectory).dates[oldURL.lastPathComponent]
        pdfCache.removeValue(forKey: oldURL.path); pdfCache.removeValue(forKey: newFile.url.path)
        let (date, source) = resolve(file: newFile, cached: prior?.source == .filename ? nil : prior)
        var updates: [String: PortableDateEntry] = [:]
        if let date, let source { updates[newFile.name] = PortableDateEntry(date: date, source: source, fingerprint: newFile.fingerprint) }
        if oldDirectory.path == newDirectory.path {
            try await store.merge(in: newDirectory, dates: updates, removing: [oldURL.lastPathComponent])
        } else {
            // Publish the new entry first so an interrupted move cannot lose it.
            if !updates.isEmpty { try await store.merge(in: newDirectory, dates: updates) }
            try await store.merge(in: oldDirectory, removing: [oldURL.lastPathComponent])
        }
    }
}
