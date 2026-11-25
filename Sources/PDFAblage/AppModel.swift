import SwiftUI
import AppKit
import UniformTypeIdentifiers
import PDFAblageCore

let internalDocumentType = "de.robinwiemer.pdfablage.document-reference"
let internalFolderType = "de.robinwiemer.pdfablage.folder-reference"

struct OpenedFolder: Identifiable {
    var saved: SavedFolder
    var url: URL?
    var issue: String?
    var id: UUID { saved.id }
}

struct AppNotice: Identifiable {
    let id = UUID()
    var title: String
    var message: String
}

struct NameRequest: Identifiable {
    enum Action { case newFolder(FolderNode), rename(PDFFile) }
    let id = UUID()
    let action: Action
    var title: String {
        switch action { case .newFolder: return "Neuer Ordner"; case .rename: return "PDF umbenennen" }
    }
    var initialName: String {
        switch action { case .newFolder: return ""; case .rename(let file): return file.name }
    }
}

struct IndexProgress {
    var file = ""
    var completed = 0
    var total = 0
    var page = 0
    var pages = 0
}

private final class FolderLease: @unchecked Sendable {
    let url: URL
    let scoped: Bool
    init(_ url: URL) { self.url = url; scoped = url.startAccessingSecurityScopedResource() }
    deinit { if scoped { url.stopAccessingSecurityScopedResource() } }
}

@MainActor
final class AppModel: ObservableObject {
    @Published private(set) var roots: [OpenedFolder] = []
    @Published private(set) var scans: [UUID: FolderScan] = [:]
    @Published private(set) var hits: [SearchHit] = []
    @Published private(set) var coverage = IndexCoverage()
    @Published private(set) var isScanning = false
    @Published private(set) var isSearching = false
    @Published private(set) var activeOperations = 0
    @Published private(set) var indexProgress: IndexProgress?
    @Published var notice: AppNotice?
    @Published var nameRequest: NameRequest?
    @Published var movingFile: PDFFile?
    @Published var operationMessage: String?
    @Published var editorError: String?
    @Published var dateRequest: DateEditRequest?
    @Published var bulkDateRequest: BulkDateRequest?
    @Published private(set) var bulkDateProgress: BulkDateProgress?
    @Published private(set) var bulkDateIssues: [String] = []
    @Published private(set) var bulkDateSummary: String?
    @Published private(set) var localSorts: [String: DocumentSort] = [:]
    @Published private(set) var sortStorageIssues: [String: String] = [:]
    @Published var selectedFolderID: String? {
        didSet {
            guard oldValue != selectedFolderID else { return }
            selectedDocumentID = nil
            persist(); refreshResults(); updateCoverage()
        }
    }
    @Published var selectedDocumentID: String? {
        didSet { if oldValue != selectedDocumentID { persist() } }
    }
    @Published var query = "" { didSet { refreshResults(); updateCoverage() } }
    @Published var searchAllFolders = false { didSet { persist(); refreshResults(); updateCoverage() } }
    @Published var expandedIDs: Set<String> = [] { didSet { persist() } }

    private let storage: WorkspaceStorage
    private var index: SearchIndex?
    private let worker = PDFIndexWorker()
    private let operations = FileOperations()
    private let documentMetadata = DocumentMetadataLibrary()
    private var metadataWriteDepth = 0
    private var bulkDateTask: Task<Void, Never>?
    private var leases: [UUID: FolderLease] = [:]
    private var observers: [UUID: FolderObserver] = [:]
    private var scanTask: Task<Void, Never>?
    private var searchTask: Task<Void, Never>?
    private var indexTask: Task<Void, Never>?
    private var debounceTask: Task<Void, Never>?
    private var coverageTask: Task<Void, Never>?
    private var indexGeneration = UUID()
    private var scanGeneration = UUID()
    private var restoring = true
    private var workspaceReadable = true
    private var restoredFilePath: String?
    private var reindexAfterCurrent = false
    private var draggedFolder: FolderNode?

    var allFiles: [PDFFile] { roots.flatMap { scans[$0.id]?.files ?? [] } }
    var selectedFolder: FolderNode? {
        guard let selectedFolderID else { return nil }
        return folderNodes.first { $0.id == selectedFolderID }
    }
    var selectedHit: SearchHit? { hits.first { $0.id == selectedDocumentID } }
    var folderNodes: [FolderNode] {
        func flatten(_ node: FolderNode) -> [FolderNode] { [node] + node.children.flatMap(flatten) }
        return roots.flatMap { scans[$0.id].map { flatten($0.tree) } ?? [] }
    }
    var scopeFiles: [PDFFile] {
        if searchAllFolders && !query.isEmpty { return deduplicated(allFiles) }
        guard let folder = selectedFolder else { return [] }
        return scans[folder.rootID]?.files.filter { $0.isWithin(folder.relativePath) } ?? []
    }
    var folderWarningCount: Int { scans.values.reduce(0) { $0 + $1.warnings.count + $1.metadataWarnings.count } }
    var selectedSort: DocumentSort {
        guard let folder = selectedFolder else { return .default }
        return localSorts[folder.url.path] ?? scans[folder.rootID]?.sortPreferences[folder.relativePath] ?? .default
    }
    var sortStorageIssue: String? { selectedFolder.flatMap { sortStorageIssues[$0.url.path] } }

    init() {
        let arguments = ProcessInfo.processInfo.arguments
        let testRoot = Self.argument("--ui-test-root", in: arguments)
        let directory: URL
        if let testStorage = Self.argument("--ui-test-storage", in: arguments) {
            directory = URL(fileURLWithPath: testStorage, isDirectory: true)
        } else {
            directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("PDF-Ablage", isDirectory: true)
        }
        storage = WorkspaceStorage(directory: directory)
        do { index = try SearchIndex(url: directory.appendingPathComponent("search.sqlite")) }
        catch { notice = AppNotice(title: "Suchindex nicht verfügbar", message: error.localizedDescription) }
        do {
            let state = try storage.load()
            searchAllFolders = state.searchAllFolders
            localSorts = state.localSorts ?? [:]
            expandedIDs = state.expandedFolderIDs
            selectedFolderID = state.selectedFolderID
            restoredFilePath = state.selectedFilePath
            for var saved in state.folders {
                do {
                    let url = try saved.resolve()
                    leases[saved.id] = FolderLease(url)
                    roots.append(OpenedFolder(saved: saved, url: url))
                    observe(id: saved.id, url: url)
                } catch { roots.append(OpenedFolder(saved: saved, issue: error.localizedDescription)) }
            }
        } catch {
            workspaceReadable = false
            notice = AppNotice(title: "Ordnerliste konnte nicht geladen werden", message: error.localizedDescription + " Die gespeicherte Liste wird nicht überschrieben, bis du einen Ordner öffnest.")
        }
        restoring = false
        if let testRoot, !arguments.contains("--ui-start-empty") { addFolders([URL(fileURLWithPath: testRoot, isDirectory: true)]) }
        else { refresh() }
    }

    static func argument(_ flag: String, in arguments: [String] = ProcessInfo.processInfo.arguments) -> String? {
        guard let i = arguments.firstIndex(of: flag), i + 1 < arguments.count else { return nil }
        return arguments[i + 1]
    }

    func openFolders(replacing id: UUID? = nil) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false; panel.canChooseDirectories = true
        panel.allowsMultipleSelection = id == nil
        panel.prompt = id == nil ? "Ordner öffnen" : "Ordner zuordnen"
        panel.message = "Wähle vorhandene Ordner aus. Die Dateien bleiben an ihrem bisherigen Ort."
        panel.begin { [weak self] response in
            guard response == .OK else { return }
            Task { @MainActor in
                if let id, let url = panel.urls.first { self?.replaceFolder(id, with: url) }
                else { self?.addFolders(panel.urls) }
            }
        }
    }

    func addFolders(_ urls: [URL]) {
        workspaceReadable = true
        for url in urls {
            let canonical = url.standardizedFileURL.resolvingSymlinksInPath()
            if let existing = roots.first(where: { $0.url?.standardizedFileURL.resolvingSymlinksInPath().path == canonical.path }) {
                selectedFolderID = existing.id.uuidString + ":"; continue
            }
            do {
                let lease = FolderLease(url)
                let saved = try SavedFolder(url: url)
                leases[saved.id] = lease
                roots.append(OpenedFolder(saved: saved, url: url))
                expandedIDs.insert(saved.id.uuidString + ":")
                selectedFolderID = saved.id.uuidString + ":"
                observe(id: saved.id, url: url)
            } catch { show(error, title: "Ordner konnte nicht geöffnet werden") }
        }
        persist(); refresh()
    }

    func closeFolder(_ id: UUID) {
        observers.removeValue(forKey: id)?.stop()
        roots.removeAll { $0.id == id }; scans.removeValue(forKey: id)
        leases.removeValue(forKey: id)
        expandedIDs = expandedIDs.filter { !$0.hasPrefix(id.uuidString + ":") }
        if selectedFolderID?.hasPrefix(id.uuidString + ":") == true {
            selectedFolderID = roots.first.map { $0.id.uuidString + ":" }
        }
        persist(); refreshResults(); updateCoverage()
        Task { try? await index?.removeRoot(id) }
    }

    private func replaceFolder(_ id: UUID, with url: URL) {
        do {
            let lease = FolderLease(url)
            let saved = try SavedFolder(id: id, url: url)
            observers.removeValue(forKey: id)?.stop()
            leases[id] = lease
            if let position = roots.firstIndex(where: { $0.id == id }) { roots[position] = OpenedFolder(saved: saved, url: url) }
            scans.removeValue(forKey: id)
            observe(id: id, url: url)
            selectedFolderID = id.uuidString + ":"
            persist(); refresh()
        } catch { show(error, title: "Ordner konnte nicht zugeordnet werden") }
    }

    private func observe(id: UUID, url: URL) {
        observers[id] = FolderObserver(url: url, changed: { [weak self] in
            Task { @MainActor in self?.scheduleRefresh() }
        }, moved: { [weak self] newURL in
            Task { @MainActor in self?.replaceFolder(id, with: newURL) }
        })
    }

    func scheduleRefresh() {
        debounceTask?.cancel()
        debounceTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(700))
            guard !Task.isCancelled else { return }
            self?.refresh()
        }
    }

    func refresh() {
        guard metadataWriteDepth == 0 else { return }
        scanTask?.cancel()
        let generation = UUID(); scanGeneration = generation
        let opened = roots
        let retainedLeases = leases
        isScanning = !opened.isEmpty
        scanTask = Task { [weak self] in
            guard let self else { return }
            for root in opened {
                guard !Task.isCancelled, let url = root.url else { continue }
                do {
                    let scanning = Task.detached(priority: .utility) {
                        try withExtendedLifetime(retainedLeases) { try FolderScanner.scan(root: url, id: root.id) }
                    }
                    let rawScan = try await withTaskCancellationHandler { try await scanning.value } onCancel: { scanning.cancel() }
                    try Task.checkCancellation()
                    let scan = try await self.documentMetadata.prepare(rawScan)
                    guard !Task.isCancelled, self.scanGeneration == generation, self.roots.contains(where: { $0.id == root.id }) else { return }
                    self.scans[root.id] = scan
                    if let position = self.roots.firstIndex(where: { $0.id == root.id }) { self.roots[position].issue = nil }
                    try await self.index?.reconcile(files: scan.files, rootID: root.id, removeMissing: scan.complete)
                } catch {
                    guard !Task.isCancelled, self.scanGeneration == generation else { return }
                    self.scans.removeValue(forKey: root.id)
                    if let position = self.roots.firstIndex(where: { $0.id == root.id }) { self.roots[position].issue = error.localizedDescription }
                }
            }
            guard !Task.isCancelled, self.scanGeneration == generation else { return }
            self.isScanning = false
            if self.selectedFolder == nil {
                self.selectedFolderID = self.roots.compactMap { self.scans[$0.id]?.tree.id }.first
            }
            self.refreshResults(); self.updateCoverage()
            if self.indexTask == nil { self.startIndexing(includeOnline: false) }
            else { self.reindexAfterCurrent = true }
        }
    }

    func refreshResults() {
        searchTask?.cancel()
        guard let folder = selectedFolder else { hits = []; selectedDocumentID = nil; isSearching = false; return }
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty {
            hits = sorted((scans[folder.rootID]?.files ?? []).filter { $0.parentPath == folder.relativePath }.map { SearchHit(file: $0) })
            restoreSelection(); isSearching = false; return
        }
        let files = scopeFiles
        let all = searchAllFolders
        isSearching = true
        searchTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(180))
            guard let self, !Task.isCancelled else { return }
            do {
                let matches = try await self.index?.search(text, rootID: all ? nil : folder.rootID, folderPath: folder.relativePath) ?? []
                guard !Task.isCancelled else { return }
                let byID = Dictionary(uniqueKeysWithValues: files.map { ($0.id, $0) })
                var results: [String: SearchHit] = [:]
                for file in files where file.name.range(of: text, options: [.caseInsensitive, .diacriticInsensitive]) != nil {
                    results[file.id] = SearchHit(file: file)
                }
                for match in matches {
                    if let file = byID[match.fileID] { results[file.id] = SearchHit(file: file, page: match.page, excerpt: match.excerpt) }
                }
                self.hits = self.sorted(self.deduplicatedHits(Array(results.values)))
                self.restoreSelection(); self.isSearching = false
            } catch {
                guard !Task.isCancelled else { return }
                self.isSearching = false
                self.hits = self.sorted(files.filter { $0.name.localizedCaseInsensitiveContains(text) }.map { SearchHit(file: $0) })
                self.show(error, title: "Inhaltssuche nicht verfügbar")
            }
        }
    }

    private func restoreSelection() {
        if let restoredFilePath {
            selectedDocumentID = hits.first { $0.file.url.path == restoredFilePath }?.id
            self.restoredFilePath = nil
        }
        if selectedDocumentID == nil || !hits.contains(where: { $0.id == selectedDocumentID }) {
            // A folder selection must not silently hydrate its first online PDF.
            selectedDocumentID = hits.first(where: { $0.file.availability == .local })?.id
        }
    }

    func updateCoverage() {
        coverageTask?.cancel()
        let files = scopeFiles
        coverageTask = Task { [weak self] in
            guard let self else { return }
            if let coverage = try? await self.index?.coverage(for: files), !Task.isCancelled { self.coverage = coverage }
        }
    }

    func startIndexing(includeOnline: Bool) {
        guard metadataWriteDepth == 0 else { return }
        if includeOnline { cancelIndexing() }
        guard indexTask == nil, let index else { return }
        let files = includeOnline ? scopeFiles : allFiles
        let generation = UUID(); indexGeneration = generation
        indexTask = Task { [weak self] in
            guard let self else { return }
            do {
                let candidates = try await index.candidates(from: files, includeOnline: includeOnline, retryFailures: includeOnline)
                guard !Task.isCancelled, self.indexGeneration == generation else { return }
                if !candidates.isEmpty { self.indexProgress = IndexProgress(total: candidates.count) }
                for (offset, file) in candidates.enumerated() {
                    try Task.checkCancellation()
                    guard let lease = self.leases[file.rootID] else { continue }
                    self.indexProgress = IndexProgress(file: file.name, completed: offset, total: candidates.count)
                    do {
                        let pages = try await self.worker.extract(file, allowDownload: includeOnline) { [weak self] page, total in
                            Task { @MainActor in
                                guard let self, self.indexGeneration == generation else { return }
                                self.indexProgress?.page = page; self.indexProgress?.pages = total
                            }
                        }
                        withExtendedLifetime(lease) {} // Keep the grant alive through asynchronous extraction.
                        try Task.checkCancellation()
                        if self.leases[file.rootID] != nil { try await index.store(pages: pages, for: file) }
                    } catch is CancellationError { throw CancellationError() }
                    catch {
                        if Task.isCancelled { throw CancellationError() }
                        if self.leases[file.rootID] != nil { try await index.markFailed(file, error: error.localizedDescription) }
                    }
                    self.indexProgress?.completed = offset + 1
                    self.updateCoverage()
                }
            } catch is CancellationError { }
            catch { if !Task.isCancelled { self.show(error, title: "Indexierung fehlgeschlagen") } }
            guard self.indexGeneration == generation else { return }
            self.indexProgress = nil; self.indexTask = nil
            self.updateCoverage(); self.refreshResults()
            if self.reindexAfterCurrent {
                self.reindexAfterCurrent = false
                self.startIndexing(includeOnline: false)
            }
        }
    }

    func cancelIndexing() {
        reindexAfterCurrent = false
        indexGeneration = UUID(); indexTask?.cancel(); indexTask = nil; indexProgress = nil
    }

    func showIndexErrors() {
        Task {
            let errors = (try? await index?.failures()) ?? []
            let messages = errors.map { "\($0.0)\n\($0.1)" }
            let folderWarnings = scans.values.flatMap { $0.warnings + $0.metadataWarnings }
            notice = AppNotice(title: "Hinweise zu Ordnern und Suche", message: (messages + folderWarnings).joined(separator: "\n\n"))
        }
    }

    func requestNewFolder(in folder: FolderNode? = nil) {
        editorError = nil
        if let folder = folder ?? selectedFolder { nameRequest = NameRequest(action: .newFolder(folder)) }
    }
    func requestRename(_ file: PDFFile) { editorError = nil; nameRequest = NameRequest(action: .rename(file)) }
    func commitName(_ name: String, request: NameRequest) async -> Bool {
        activeOperations += 1; defer { activeOperations -= 1 }
        do {
            switch request.action {
            case .newFolder(let folder):
                let parent = try checkedFolder(folder)
                let lease = leases[folder.rootID]
                let created = try await operations.createFolder(in: parent, name: name)
                withExtendedLifetime(lease) {}
                let path = folder.relativePath.isEmpty ? created.lastPathComponent : folder.relativePath + "/" + created.lastPathComponent
                expandedIDs.insert(folder.id)
                selectedFolderID = folder.rootID.uuidString + ":" + path
                operationMessage = "Ordner „\(created.lastPathComponent)“ angelegt"
            case .rename(let file):
                let source = try checkedFile(file)
                let lease = leases[file.rootID]
                let renamed = try await operations.renamePDF(source, to: name)
                withExtendedLifetime(lease) {}
                do {
                    let updated = try FileMetadata.file(at: renamed, rootID: file.rootID, relativePath: file.parentPath.isEmpty ? renamed.lastPathComponent : file.parentPath + "/" + renamed.lastPathComponent)
                    try await documentMetadata.relocated(from: source, to: updated)
                } catch { sortStorageIssues[renamed.deletingLastPathComponent().path] = "Datei umbenannt; Datumsliste konnte nicht aktualisiert werden: \(error.localizedDescription)" }
                restoredFilePath = renamed.path
                operationMessage = "Umbenannt in „\(renamed.lastPathComponent)“"
            }
            refresh(); return true
        } catch { editorError = error.localizedDescription; return false }
    }

    func move(_ file: PDFFile, to folderID: String) async {
        guard let folder = folderNodes.first(where: { $0.id == folderID }) else { return }
        activeOperations += 1; defer { activeOperations -= 1 }
        do {
            let source = try checkedFile(file), destination = try checkedFolder(folder)
            let retained = leases
            let moved = try await operations.movePDF(source, into: destination)
            withExtendedLifetime(retained) {}
            await recordMove(from: source, to: moved, folder: folder)
            selectedFolderID = folder.id; restoredFilePath = moved.path
            operationMessage = "Nach „\(folder.name)“ verschoben"
            refresh()
        } catch { show(error, title: "Verschieben nicht möglich") }
    }

    func acceptDrop(_ providers: [NSItemProvider], folder: FolderNode?) -> Bool {
        guard let folder, providers.contains(where: { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) || $0.hasItemConformingToTypeIdentifier(internalDocumentType) }) else { return false }
        Task { await performPDFDrop(providers, into: folder) }
        return true
    }

    private func performPDFDrop(_ providers: [NSItemProvider], into folder: FolderNode) async {
        activeOperations += 1; defer { activeOperations -= 1 }
        var imported = 0
        var failures: [String] = []
        let retained = leases
        for provider in providers {
            do {
                let destination = try checkedFolder(folder)
                if provider.hasItemConformingToTypeIdentifier(internalDocumentType) {
                    let data = try await Self.loadData(provider, type: internalDocumentType)
                    let id = try JSONDecoder().decode(String.self, from: data)
                    guard let file = allFiles.first(where: { $0.id == id }) else { throw AblageError.unavailable }
                    let source = try checkedFile(file)
                    let moved = try await operations.movePDF(source, into: destination)
                    await recordMove(from: source, to: moved, folder: folder)
                    restoredFilePath = moved.path
                } else {
                    let url = try await Self.loadURL(provider)
                    let copied = try await operations.importPDF(from: url, into: destination)
                    if let warning = copied.warning { failures.append(warning) }
                    let relative = folder.relativePath.isEmpty ? copied.url.lastPathComponent : folder.relativePath + "/" + copied.url.lastPathComponent
                    do { try await documentMetadata.record(FileMetadata.file(at: copied.url, rootID: folder.rootID, relativePath: relative)) }
                    catch { failures.append("PDF abgelegt; Datumsliste: \(error.localizedDescription)") }
                    restoredFilePath = copied.url.path
                }
                imported += 1
            } catch { failures.append(error.localizedDescription) }
        }
        withExtendedLifetime(retained) {}
        selectedFolderID = folder.id
        operationMessage = "\(imported) PDF\(imported == 1 ? "" : "s") abgelegt"
        refresh()
        if !failures.isEmpty { notice = AppNotice(title: "Hinweise zur Dateiablage", message: failures.joined(separator: "\n")) }
    }

    func acceptSidebarDrop(_ providers: [NSItemProvider], folder: FolderNode? = nil) -> Bool {
        if providers.contains(where: { $0.hasItemConformingToTypeIdentifier(internalFolderType) }) {
            guard let folder, providers.count == 1, activeOperations == 0 else { return false }
            activeOperations += 1
            Task {
                defer { activeOperations -= 1 }
                do {
                    let data = try await Self.loadData(providers[0], type: internalFolderType)
                    let id = try JSONDecoder().decode(String.self, from: data)
                    guard let source = folderNodes.first(where: { $0.id == id }) else { throw AblageError.unavailable }
                    try await moveFolder(source, into: folder)
                } catch { show(error, title: "Ordner konnte nicht verschoben werden") }
            }
            return true
        }
        let supported = providers.filter {
            $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) || $0.hasItemConformingToTypeIdentifier(internalDocumentType)
        }
        guard !supported.isEmpty else { return false }
        let documentTarget = folder ?? selectedFolder
        activeOperations += 1
        Task {
            defer { activeOperations -= 1 }
            var accesses: [FolderLease] = []
            defer { withExtendedLifetime(accesses) {} }
            var folders: [URL] = []
            var documents: [NSItemProvider] = []
            var failures: [String] = []
            for provider in supported {
                if provider.hasItemConformingToTypeIdentifier(internalDocumentType) {
                    documents.append(provider); continue
                }
                do {
                    let url = try await Self.loadURL(provider)
                    accesses.append(FolderLease(url))
                    let isDirectory = try await Task.detached(priority: .userInitiated) {
                        try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true
                    }.value
                    if isDirectory { folders.append(url) }
                    else if url.pathExtension.lowercased() == "pdf" { documents.append(provider) }
                    else { failures.append("„\(url.lastPathComponent)“ ist weder ein Ordner noch ein PDF.") }
                } catch { failures.append(error.localizedDescription) }
            }
            // Even a folder dropped on an existing tree row opens as a root.
            // The incoming grant stays alive until SavedFolder and its lease exist.
            if !folders.isEmpty {
                addFolders(folders)
                operationMessage = folders.count == 1 ? "Ordner „\(folders[0].lastPathComponent)“ geöffnet" : "\(folders.count) Ordner geöffnet"
            }
            if !documents.isEmpty {
                if let documentTarget { await performPDFDrop(documents, into: documentTarget) }
                else { failures.append("Öffne zuerst einen Zielordner, um PDFs abzulegen.") }
            }
            if !failures.isEmpty {
                notice = AppNotice(title: "Nicht alle Objekte konnten geöffnet werden", message: failures.joined(separator: "\n"))
            }
        }
        return true
    }

    func dragProvider(for file: PDFFile) -> NSItemProvider {
        let provider = NSItemProvider(object: file.url as NSURL)
        provider.registerDataRepresentation(forTypeIdentifier: internalDocumentType, visibility: .ownProcess) { completion in
            completion(try? JSONEncoder().encode(file.id), nil); return nil
        }
        provider.suggestedName = file.name
        return provider
    }

    func dragProvider(for folder: FolderNode) -> NSItemProvider {
        draggedFolder = folder
        let provider = NSItemProvider()
        provider.registerDataRepresentation(forTypeIdentifier: internalFolderType, visibility: .ownProcess) { completion in
            completion(try? JSONEncoder().encode(folder.id), nil); return nil
        }
        provider.suggestedName = folder.name
        return provider
    }

    func canDropFolder(on folder: FolderNode, sourceID: String? = nil) -> Bool {
        guard activeOperations == 0 else { return false }
        let sourceNode: FolderNode?
        if let sourceID {
            guard let current = folderNodes.first(where: { $0.id == sourceID }) else { return false }
            sourceNode = current
        } else { sourceNode = draggedFolder }
        guard let source = sourceNode?.url.standardizedFileURL.resolvingSymlinksInPath() else { return true }
        let destination = folder.url.standardizedFileURL.resolvingSymlinksInPath()
        return destination.path != source.path && !destination.path.hasPrefix(source.path + "/")
    }

    private func moveFolder(_ folder: FolderNode, into target: FolderNode) async throws {
        let source = try checkedFolder(folder), destination = try checkedFolder(target)
        let retained = leases
        // Suspend scans/OCR and presenters while all affected open-root paths are
        // remapped. Otherwise a move notification can restore a stale selection.
        beginMetadataWrites()
        debounceTask?.cancel(); searchTask?.cancel()
        let oldRoots = roots
        let oldFiles = allFiles
        let oldSelection = selectedHit?.file.url ?? restoredFilePath.map { URL(fileURLWithPath: $0) }
        let oldExpanded = expandedIDs
        observers.values.forEach { $0.stop() }; observers.removeAll()
        defer {
            for root in roots { if let url = root.url { observe(id: root.id, url: url) } }
            endMetadataWrites()
            withExtendedLifetime(retained) {}
        }
        let moved = try await operations.moveFolder(source, into: destination)
        let mergedRootID = folder.relativePath.isEmpty && folder.rootID != target.rootID ? folder.rootID : nil
        guard moved.path != source.path || mergedRootID != nil else {
            operationMessage = "Der Ordner liegt bereits an diesem Ort."
            return
        }
        func relocated(_ url: URL) -> URL {
            if url.path == source.path { return moved }
            if url.path.hasPrefix(source.path + "/") { return moved.appendingPathComponent(String(url.path.dropFirst(source.path.count + 1))) }
            return url
        }
        func relativePath(_ url: URL, in root: URL) -> String? {
            if url.path == root.path { return "" }
            guard url.path.hasPrefix(root.path + "/") else { return nil }
            return String(url.path.dropFirst(root.path.count + 1))
        }
        var warnings: [String] = []
        if let mergedRootID {
            // The dragged root is now represented inside the target's open
            // hierarchy. Keeping its old top-level shortcut would show it twice.
            roots.removeAll { $0.id == mergedRootID }
            leases.removeValue(forKey: mergedRootID)
        }
        for position in roots.indices {
            guard let oldURL = roots[position].url else { continue }
            let newURL = relocated(oldURL)
            guard newURL.path != oldURL.path else { continue }
            let id = roots[position].id
            leases[id] = FolderLease(newURL)
            do {
                roots[position] = OpenedFolder(saved: try SavedFolder(id: id, url: newURL), url: newURL)
            } catch {
                // Keep the valid in-session location even if bookmark creation
                // fails; the next launch will resolve the old inode bookmark.
                roots[position].url = newURL
                roots[position].saved.lastKnownPath = newURL.path
                roots[position].saved.name = newURL.lastPathComponent
                warnings.append("Ordnerverweis für „\(newURL.lastPathComponent)“: \(error.localizedDescription)")
            }
        }
        func newID(for oldID: String) -> String? {
            guard let root = oldRoots.first(where: { oldID.hasPrefix($0.id.uuidString + ":") }), let oldURL = root.url else { return nil }
            let relative = String(oldID.dropFirst(root.id.uuidString.count + 1))
            let newURL = relocated(relative.isEmpty ? oldURL : oldURL.appendingPathComponent(relative))
            let preferredRoots = roots.sorted { ($0.id == root.id ? 0 : $0.id == target.rootID ? 1 : 2) < ($1.id == root.id ? 0 : $1.id == target.rootID ? 1 : 2) }
            for candidate in preferredRoots {
                if let location = candidate.url, let path = relativePath(newURL, in: location) { return candidate.id.uuidString + ":" + path }
            }
            return nil
        }
        expandedIDs = Set(oldExpanded.compactMap(newID))
        // Reveal every ancestor of the new location in its target root.
        if let rootURL = roots.first(where: { $0.id == target.rootID })?.url, let relative = relativePath(moved, in: rootURL) {
            let components = relative.split(separator: "/")
            expandedIDs.insert(target.rootID.uuidString + ":")
            for index in components.indices {
                expandedIDs.insert(target.rootID.uuidString + ":" + components.prefix(index + 1).joined(separator: "/"))
            }
            selectedFolderID = target.rootID.uuidString + ":" + relative
        }
        if let oldSelection, relativePath(oldSelection, in: source) != nil { restoredFilePath = relocated(oldSelection).path }
        func remappedValues<T>(_ values: [String: T]) -> [String: T] {
            var result = values
            for key in values.keys where relocated(URL(fileURLWithPath: key)).path != key { result.removeValue(forKey: key) }
            for (key, value) in values {
                let newKey = relocated(URL(fileURLWithPath: key)).path
                if newKey != key { result[newKey] = value }
            }
            return result
        }
        localSorts = remappedValues(localSorts)
        sortStorageIssues = remappedValues(sortStorageIssues)
        // Relative folder JSON files travel with the tree. Retain existing OCR
        // text for paths which changed rather than rerunning recognition.
        var copied = Set<String>()
        for file in oldFiles {
            let newURL = relocated(file.url)
            guard newURL.path != file.url.path || file.rootID == mergedRootID else { continue }
            for root in roots {
                guard let rootURL = root.url, let relative = relativePath(newURL, in: rootURL) else { continue }
                let updated = PDFFile(rootID: root.id, relativePath: relative, url: newURL, modifiedAt: file.modifiedAt, byteCount: file.byteCount, availability: file.availability)
                guard copied.insert(updated.id).inserted else { continue }
                do { try await index?.copyTextAfterMove(from: file, to: updated) }
                catch { warnings.append("Suchindex: \(error.localizedDescription)") }
            }
        }
        if let mergedRootID { try? await index?.removeRoot(mergedRootID) }
        scans.removeAll()
        selectedDocumentID = nil
        operationMessage = "„\(folder.name)“ nach „\(target.name)“ verschoben" + (moved.lastPathComponent != folder.name ? " als „\(moved.lastPathComponent)“" : "")
        persist()
        if !warnings.isEmpty { notice = AppNotice(title: "Ordner verschoben – Hinweise", message: warnings.joined(separator: "\n")) }
    }

    private static func loadURL(_ provider: NSItemProvider) async throws -> URL {
        // Prefer NSURL so a Finder drop can carry its security-scoped access.
        if provider.canLoadObject(ofClass: NSURL.self), let url = try? await loadURLObject(provider), url.isFileURL { return url }
        let data = try await loadData(provider, type: UTType.fileURL.identifier)
        guard let url = URL(dataRepresentation: data, relativeTo: nil), url.isFileURL else { throw AblageError.unavailable }
        return url
    }
    private static func loadURLObject(_ provider: NSItemProvider) async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            provider.loadObject(ofClass: NSURL.self) { value, error in
                if let error { continuation.resume(throwing: error) }
                else if let url = value as? NSURL { continuation.resume(returning: url as URL) }
                else { continuation.resume(throwing: AblageError.unavailable) }
            }
        }
    }
    private static func loadData(_ provider: NSItemProvider, type: String) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            provider.loadDataRepresentation(forTypeIdentifier: type) { data, error in
                if let error { continuation.resume(throwing: error) }
                else if let data { continuation.resume(returning: data) }
                else { continuation.resume(throwing: AblageError.unavailable) }
            }
        }
    }

    private func checkedFolder(_ folder: FolderNode) throws -> URL {
        guard let root = leases[folder.rootID]?.url else { throw AblageError.unavailable }
        return try FileMetadata.containedURL(root: root, relativePath: folder.relativePath)
    }
    private func checkedFile(_ file: PDFFile) throws -> URL {
        guard let root = leases[file.rootID]?.url else { throw AblageError.unavailable }
        return try FileMetadata.containedURL(root: root, relativePath: file.relativePath)
    }

    func reveal(_ url: URL) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    func show(_ error: Error, title: String) { notice = AppNotice(title: title, message: error.localizedDescription) }
    func persist() {
        guard !restoring, workspaceReadable else { return }
        var state = WorkspaceState()
        state.folders = roots.map(\.saved)
        state.selectedFolderID = selectedFolderID
        state.selectedFilePath = selectedHit?.file.url.path ?? restoredFilePath
        state.searchAllFolders = searchAllFolders
        state.expandedFolderIDs = expandedIDs
        state.localSorts = localSorts
        do { try storage.save(state) }
        catch { show(error, title: "Einstellungen konnten nicht gespeichert werden") }
    }
    func shutdown() {
        persist(); cancelIndexing(); scanTask?.cancel(); searchTask?.cancel(); debounceTask?.cancel(); bulkDateTask?.cancel()
        observers.values.forEach { $0.stop() }; observers.removeAll()
    }
    private func sorted(_ values: [SearchHit]) -> [SearchHit] {
        let sort = selectedSort
        return values.sorted { sort.ordered($0.file, before: $1.file) }
    }

    @discardableResult
    func saveSort(_ value: DocumentSort, for explicitFolder: FolderNode? = nil) async -> Bool {
        guard let folder = explicitFolder ?? selectedFolder, let lease = leases[folder.rootID] else { return false }
        localSorts[folder.url.path] = value
        persist(); refreshResults()
        do {
            let directory = try checkedFolder(folder)
            let saved = try await documentMetadata.store.merge(in: directory, sort: value)
            withExtendedLifetime(lease) {}
            scans[folder.rootID]?.sortPreferences[folder.relativePath] = saved.sort
            if localSorts[folder.url.path] == value { localSorts.removeValue(forKey: folder.url.path) }
            sortStorageIssues.removeValue(forKey: folder.url.path)
            persist(); refresh()
            return true
        } catch {
            sortStorageIssues[folder.url.path] = "Die Sortierung gilt vorerst nur auf diesem Mac. " + error.localizedDescription
            persist(); refreshResults()
            return false
        }
    }

    func requestDocumentDate(_ file: PDFFile) { editorError = nil; dateRequest = DateEditRequest(file: file) }
    func requestBulkDocumentDates() {
        guard let folder = selectedFolder else { return }
        bulkDateIssues = []; bulkDateSummary = nil; bulkDateProgress = nil
        bulkDateRequest = BulkDateRequest(folder: folder)
    }
    func dateCandidates(in folder: FolderNode, recursive: Bool) -> [PDFFile] {
        (scans[folder.rootID]?.files ?? []).filter { recursive ? $0.isWithin(folder.relativePath) : $0.parentPath == folder.relativePath }
    }
    private func beginMetadataWrites() {
        metadataWriteDepth += 1
        scanTask?.cancel(); scanGeneration = UUID(); isScanning = false
        cancelIndexing()
    }
    private func endMetadataWrites() { metadataWriteDepth -= 1; if metadataWriteDepth == 0 { refresh() } }

    func saveDocumentDate(_ date: DocumentDate, for file: PDFFile) async -> Bool {
        guard let lease = leases[file.rootID] else { editorError = AblageError.unavailable.localizedDescription; return false }
        activeOperations += 1; beginMetadataWrites()
        defer { activeOperations -= 1; endMetadataWrites(); withExtendedLifetime(lease) {} }
        do {
            _ = try checkedFile(file)
            let result = try await operations.setDocumentDate(file, to: date)
            await applyDateResult(result)
            operationMessage = "Dokumentdatum \(result.date.displayValue) gespeichert"
            return true
        } catch { editorError = error.localizedDescription; return false }
    }

    private func applyDateResult(_ result: PDFDateWriteResult) async {
        let aliases = allFiles.filter { $0.url.path == result.updated.url.path }
        for original in aliases {
            var updated = PDFFile(rootID: original.rootID, relativePath: original.relativePath, url: original.url, modifiedAt: result.updated.modifiedAt, byteCount: result.updated.byteCount, availability: result.updated.availability)
            updated.documentDate = result.date; updated.dateSource = .pdf
            do { try await index?.preserveTextAfterMetadataChange(from: original, to: updated) }
            catch { operationMessage = "Dokumentdatum gespeichert; Suchindex wird erneut geprüft." }
            if let index = scans[original.rootID]?.files.firstIndex(where: { $0.id == original.id }) { scans[original.rootID]?.files[index] = updated }
        }
        do { try await documentMetadata.record(result.updated) }
        catch { sortStorageIssues[result.updated.url.deletingLastPathComponent().path] = "Datum im PDF gespeichert; portable Datumsliste konnte nicht aktualisiert werden: \(error.localizedDescription)" }
        refreshResults(); updateCoverage()
    }

    func startBulkDocumentDates(in folder: FolderNode, recursive: Bool) {
        guard bulkDateTask == nil, let lease = leases[folder.rootID] else { return }
        let files = dateCandidates(in: folder, recursive: recursive).filter { $0.documentDate != nil && $0.dateSource == .filename }
        bulkDateIssues = []; bulkDateSummary = nil
        bulkDateProgress = BulkDateProgress(completed: 0, total: files.count, filename: "")
        beginMetadataWrites(); activeOperations += 1
        bulkDateTask = Task {
            var saved = 0
            for (offset, file) in files.enumerated() {
                if Task.isCancelled { break }
                bulkDateProgress = BulkDateProgress(completed: offset, total: files.count, filename: file.name)
                do {
                    _ = try checkedFile(file)
                    let result = try await operations.setDocumentDate(file, to: file.documentDate!, onlyIfMissing: true)
                    await applyDateResult(result)
                    if result.changed { saved += 1 }
                } catch is CancellationError { break }
                catch { bulkDateIssues.append("\(file.relativePath): \(error.localizedDescription)") }
                bulkDateProgress?.completed = offset + 1
            }
            bulkDateSummary = "\(saved) Dokumentdaten gespeichert" + (Task.isCancelled ? " · Abgebrochen" : "") + (bulkDateIssues.isEmpty ? "" : " · \(bulkDateIssues.count) übersprungen")
            bulkDateProgress = nil; bulkDateTask = nil
            activeOperations -= 1; endMetadataWrites()
            withExtendedLifetime(lease) {}
        }
    }
    func cancelBulkDocumentDates() { bulkDateTask?.cancel() }

    private func recordMove(from source: URL, to destination: URL, folder: FolderNode) async {
        let relative = folder.relativePath.isEmpty ? destination.lastPathComponent : folder.relativePath + "/" + destination.lastPathComponent
        do { try await documentMetadata.relocated(from: source, to: FileMetadata.file(at: destination, rootID: folder.rootID, relativePath: relative)) }
        catch { sortStorageIssues[folder.url.path] = "Datei verschoben; Datumsliste konnte nicht aktualisiert werden: \(error.localizedDescription)" }
    }
    private func deduplicated(_ values: [PDFFile]) -> [PDFFile] {
        var seen = Set<String>()
        return values.filter { seen.insert($0.url.standardizedFileURL.path).inserted }
    }
    private func deduplicatedHits(_ values: [SearchHit]) -> [SearchHit] {
        var seen = Set<String>()
        return values.filter { seen.insert($0.file.url.standardizedFileURL.path).inserted }
    }
}
