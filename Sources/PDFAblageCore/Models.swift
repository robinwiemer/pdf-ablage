import Foundation

public struct SavedFolder: Codable, Identifiable, Sendable {
    public var id: UUID
    public var bookmark: Data
    public var lastKnownPath: String
    public var name: String

    public init(id: UUID = UUID(), url: URL) throws {
        self.id = id
        bookmark = try url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil)
        lastKnownPath = url.path
        name = url.lastPathComponent
    }

    public mutating func resolve() throws -> URL {
        var stale = false
        let url = try URL(resolvingBookmarkData: bookmark, options: [.withSecurityScope, .withoutUI], relativeTo: nil, bookmarkDataIsStale: &stale)
        if stale {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            bookmark = try url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil)
        }
        lastKnownPath = url.path
        name = url.lastPathComponent
        return url
    }
}

public struct WorkspaceState: Codable, Sendable {
    public var folders: [SavedFolder] = []
    public var selectedFolderID: String?
    public var selectedFilePath: String?
    public var expandedFolderIDs: Set<String> = []
    public var searchAllFolders = false
    public var localSorts: [String: DocumentSort]?
    public init() {}
}

public struct WorkspaceStorage: Sendable {
    public let directory: URL
    public init(directory: URL) { self.directory = directory }
    public func load() throws -> WorkspaceState {
        let url = directory.appendingPathComponent("workspace.json")
        guard FileManager.default.fileExists(atPath: url.path) else { return WorkspaceState() }
        return try JSONDecoder().decode(WorkspaceState.self, from: Data(contentsOf: url))
    }
    public func save(_ state: WorkspaceState) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(state).write(to: directory.appendingPathComponent("workspace.json"), options: .atomic)
    }
}

public enum Availability: String, Sendable { case local, onlineOnly, unknown }

public struct PDFFile: Identifiable, Hashable, Sendable {
    public let rootID: UUID
    public let relativePath: String
    public let url: URL
    public let modifiedAt: Date
    public let byteCount: Int64
    public let availability: Availability
    public var documentDate: DocumentDate?
    public var dateSource: DocumentDateSource?
    public var id: String { rootID.uuidString + ":" + relativePath }
    public var name: String { url.lastPathComponent }
    public var parentPath: String { (relativePath as NSString).deletingLastPathComponent }
    public var fingerprint: String { "\(byteCount):\(modifiedAt.timeIntervalSince1970)" }

    public init(rootID: UUID, relativePath: String, url: URL, modifiedAt: Date, byteCount: Int64, availability: Availability) {
        self.rootID = rootID; self.relativePath = relativePath; self.url = url
        self.modifiedAt = modifiedAt; self.byteCount = byteCount; self.availability = availability
        documentDate = DocumentDate.fromFilename(url.lastPathComponent)
        dateSource = documentDate == nil ? nil : .filename
    }
    public func isWithin(_ folderPath: String) -> Bool {
        folderPath.isEmpty || relativePath.hasPrefix(folderPath + "/")
    }
}

public struct FolderNode: Identifiable, Hashable, Sendable {
    public let rootID: UUID
    public let relativePath: String
    public let url: URL
    public var children: [FolderNode]
    public var id: String { rootID.uuidString + ":" + relativePath }
    public var name: String { url.lastPathComponent }
    public init(rootID: UUID, relativePath: String, url: URL, children: [FolderNode] = []) {
        self.rootID = rootID; self.relativePath = relativePath; self.url = url; self.children = children
    }
}

public struct FolderScan: Sendable {
    public var tree: FolderNode
    public var files: [PDFFile]
    public var warnings: [String]
    public var metadataWarnings: [String] = []
    public var sortPreferences: [String: DocumentSort] = [:]
    public var complete: Bool { warnings.isEmpty }
    public init(tree: FolderNode, files: [PDFFile], warnings: [String], metadataWarnings: [String] = [], sortPreferences: [String: DocumentSort] = [:]) {
        self.tree = tree; self.files = files; self.warnings = warnings
        self.metadataWarnings = metadataWarnings; self.sortPreferences = sortPreferences
    }
}

public struct SearchHit: Identifiable, Sendable {
    public let file: PDFFile
    public var page: Int?
    public var excerpt: String
    public var id: String { file.id }
    public init(file: PDFFile, page: Int? = nil, excerpt: String = "") {
        self.file = file; self.page = page; self.excerpt = excerpt
    }
}

public struct ExtractedPage: Sendable {
    public let number: Int
    public let text: String
    public let usedOCR: Bool
    public init(number: Int, text: String, usedOCR: Bool = false) {
        self.number = number; self.text = text; self.usedOCR = usedOCR
    }
}

public struct IndexCoverage: Sendable {
    public var total = 0
    public var indexed = 0
    public var online = 0
    public var failed = 0
    public var pending = 0
    public init() {}
}

public enum AblageError: LocalizedError {
    case invalidName, destinationExists, outsideFolder, unreadablePDF, lockedPDF, changedDuringRead, unavailable, invalidIndex, invalidFolderMove
    public var errorDescription: String? {
        switch self {
        case .invalidName: return "Bitte einen gültigen Namen ohne / oder : eingeben."
        case .destinationExists: return "An diesem Ort gibt es bereits eine Datei oder einen Ordner mit diesem Namen."
        case .outsideFolder: return "Das Ziel liegt außerhalb des geöffneten Ordners."
        case .unreadablePDF: return "Dieses PDF konnte nicht gelesen werden. Es ist möglicherweise beschädigt oder noch nicht verfügbar."
        case .lockedPDF: return "Dieses PDF ist passwortgeschützt. Öffne es zum Lesen und gib das Passwort ein."
        case .changedDuringRead: return "Die Datei wurde während der Verarbeitung geändert. Bitte erneut indexieren."
        case .unavailable: return "Der Ordner ist nicht erreichbar. Prüfe OneDrive oder wähle den Ordner erneut aus."
        case .invalidIndex: return "Der Suchindex konnte nicht geöffnet werden."
        case .invalidFolderMove: return "Ein Ordner kann nicht in sich selbst oder einen eigenen Unterordner verschoben werden."
        }
    }
}
