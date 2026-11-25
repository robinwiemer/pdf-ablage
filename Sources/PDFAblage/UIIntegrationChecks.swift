import Foundation
import AppKit
import PDFKit
import UniformTypeIdentifiers
import PDFAblageCore

@MainActor
private final class NativeDragInfo: NSObject, NSDraggingInfo {
    let draggingPasteboard: NSPasteboard
    let draggingDestinationWindow: NSWindow?
    let draggingSource: Any?
    let draggingLocation: NSPoint
    var draggedImageLocation: NSPoint { draggingLocation }
    nonisolated var draggedImage: NSImage? { nil }
    let draggingSourceOperationMask: NSDragOperation
    var draggingSequenceNumber: Int { 1 }
    var draggingFormation: NSDraggingFormation = .none
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    init(pasteboard: NSPasteboard, window: NSWindow, source: NSView?, location: NSPoint, operation: NSDragOperation = .move) {
        draggingPasteboard = pasteboard; draggingDestinationWindow = window; draggingSource = source; draggingLocation = location
        draggingSourceOperationMask = operation
    }
    func slideDraggedImage(to screenPoint: NSPoint) {}
    nonisolated override func namesOfPromisedFilesDropped(atDestination dropDestination: URL) -> [String]? { nil }
    func resetSpringLoading() {}
    func enumerateDraggingItems(options enumOpts: NSDraggingItemEnumerationOptions, for view: NSView?, classes classArray: [AnyClass], searchOptions: [NSPasteboard.ReadingOptionKey: Any], using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {
        for (index, item) in (draggingPasteboard.pasteboardItems ?? []).enumerated() {
            let dragging = NSDraggingItem(pasteboardWriter: item)
            dragging.setDraggingFrame(NSRect(x: draggingLocation.x, y: draggingLocation.y, width: 16, height: 16), contents: NSImage(size: NSSize(width: 16, height: 16)))
            var stop = ObjCBool(false)
            block(dragging, index, &stop)
            if stop.boolValue { break }
        }
    }
}

// Invoked only by the explicit --ui-self-check development flag. Every mutation
// targets the synthetic root supplied by scripts/ui-smoke.sh.
@MainActor
enum UIIntegrationChecks {
    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }
    static func wait(_ description: String, timeout: TimeInterval = 90, condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            guard Date() < deadline else { throw Failure(message: "Timeout: " + description) }
            try await Task.sleep(for: .milliseconds(150))
        }
    }

    private static func descendants<T: NSView>(_ view: NSView, of type: T.Type) -> [T] {
        (view as? T).map { [$0] } ?? [] + view.subviews.flatMap { descendants($0, of: type) }
    }

    static func checkDocumentClicks(model: AppModel) async throws {
        guard AppModel.argument("--ui-test-storage")?.contains("/.build/qa/") == true else { throw Failure(message: "Click checks require an isolated workspace") }
        try await wait("document list for pointer checks") { !model.isScanning && model.hits.count >= 3 }
        try await wait("rendered document table", timeout: 10) {
            guard let content = NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil })?.contentView else { return false }
            return descendants(content, of: NSTableView.self).contains { $0.identifier?.rawValue != "folder-tree" && $0.numberOfRows == model.hits.count && $0.bounds.height > 0 }
        }
        guard let window = NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil }), let content = window.contentView,
              let table = descendants(content, of: NSTableView.self).first(where: { $0.identifier?.rawValue != "folder-tree" && $0.numberOfRows == model.hits.count }),
              let project = model.hits.first(where: { $0.file.name.contains("Projekt") }),
              let invoice = model.hits.first(where: { $0.file.name.contains("01 Rechnung") }) else {
            throw Failure(message: "Document table or pointer-test fixtures unavailable")
        }
        window.makeKey()

        func click(_ hit: SearchHit, x: CGFloat, title: Bool) async throws {
            guard let row = model.hits.firstIndex(where: { $0.id == hit.id }) else { throw Failure(message: "Missing click target") }
            table.scrollRowToVisible(row)
            content.layoutSubtreeIfNeeded()
            let bounds = table.rect(ofRow: row)
            let point = table.convert(NSPoint(x: bounds.minX + min(x, bounds.width - 8), y: title ? bounds.minY + 20 : bounds.midY), to: nil)
            let timestamp = ProcessInfo.processInfo.systemUptime
            guard let down = NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [], timestamp: timestamp, windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1),
                  let up = NSEvent.mouseEvent(with: .leftMouseUp, location: point, modifierFlags: [], timestamp: timestamp + 0.05, windowNumber: window.windowNumber, context: nil, eventNumber: 2, clickCount: 1, pressure: 0) else { throw Failure(message: "Cannot create pointer events") }
            NSApp.postEvent(down, atStart: false)
            NSApp.postEvent(up, atStart: false)
            try await wait("pointer selection of \(hit.file.name)", timeout: 5) { model.selectedDocumentID == hit.id }
            let expected = hit.id == project.id ? "Projektübersicht" : "Rechnung 2026-042"
            try await wait("PDF preview after pointer selection", timeout: 10) {
                descendants(content, of: PDFView.self).first?.document?.string?.contains(expected) == true
            }
        }

        try await click(project, x: 110, title: true)
        print("UI_PASS: click on PDF filename selects and loads its preview")
        try await click(invoice, x: 28, title: false)
        print("UI_PASS: click on thumbnail selects and loads its preview")
        try await click(project, x: table.bounds.width - 12, title: false)
        print("UI_PASS: click on row whitespace selects and loads its preview")

        window.makeFirstResponder(table)
        let timestamp = ProcessInfo.processInfo.systemUptime
        for (type, offset) in [(NSEvent.EventType.keyDown, 0.0), (.keyUp, 0.05)] {
            guard let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [.function, .numericPad], timestamp: timestamp + offset, windowNumber: window.windowNumber, context: nil, characters: "\u{F700}", charactersIgnoringModifiers: "\u{F700}", isARepeat: false, keyCode: 126) else { throw Failure(message: "Cannot create keyboard event") }
            window.sendEvent(event)
        }
        try await wait("keyboard selection after pointer selection", timeout: 5) { model.selectedDocumentID == invoice.id }
        print("UI_PASS: arrow-key navigation remains available")
    }

    static func checkSidebarFolderDrops(model: AppModel) async throws {
        guard let rootArgument = AppModel.argument("--ui-test-root"), rootArgument.contains("/.build/qa/"),
              let storageArgument = AppModel.argument("--ui-test-storage"), storageArgument.contains("/.build/qa/"), model.roots.isEmpty else {
            throw Failure(message: "Folder-drop checks require an isolated, empty sidebar")
        }
        let rootURL = URL(fileURLWithPath: rootArgument, isDirectory: true)
        let originalPDF = rootURL.appendingPathComponent("01 Rechnung – Studio.pdf")
        let originalData = try Data(contentsOf: originalPDF)
        let finderProvider = NSItemProvider()
        finderProvider.registerDataRepresentation(forTypeIdentifier: UTType.fileURL.identifier, visibility: .all) { completion in
            completion(Data(rootURL.absoluteString.utf8), nil); return nil
        }
        guard model.acceptSidebarDrop([finderProvider]) else { throw Failure(message: "Sidebar rejected a Finder folder URL") }
        try await wait("folder dropped into empty sidebar") {
            model.activeOperations == 0 && !model.isScanning && model.roots.count == 1 && model.hits.count == 3
        }
        guard let tree = model.selectedFolder else { throw Failure(message: "Dropped folder not selected") }
        print("UI_PASS: Finder file-URL drop opens a root in an empty sidebar")

        let withoutTrailingSlash = URL(string: rootURL.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/")))!
        _ = model.acceptSidebarDrop([NSItemProvider(object: withoutTrailingSlash as NSURL)])
        try await wait("duplicate folder drop") { model.activeOperations == 0 && !model.isScanning }
        guard model.roots.count == 1 else { throw Failure(message: "Duplicate folder was added twice") }
        print("UI_PASS: duplicate folder drops reuse the existing root")

        let secondary = rootURL.deletingLastPathComponent().appendingPathComponent("Finder-Projekt", isDirectory: true)
        let tertiary = rootURL.deletingLastPathComponent().appendingPathComponent("Finder-Archiv", isDirectory: true)
        try FileManager.default.createDirectory(at: secondary.appendingPathComponent("Unterordner"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: tertiary, withIntermediateDirectories: true)
        let secondPDF = secondary.appendingPathComponent("Unterordner/Beleg.pdf")
        try originalData.write(to: secondPDF)
        _ = model.acceptSidebarDrop([NSItemProvider(object: secondary as NSURL)], folder: tree)
        try await wait("folder dropped on an existing row") {
            model.activeOperations == 0 && !model.isScanning && model.roots.count == 2
        }
        guard !FileManager.default.fileExists(atPath: rootURL.appendingPathComponent("Finder-Projekt").path),
              model.folderNodes.contains(where: { $0.url.path == secondary.appendingPathComponent("Unterordner").path }) else {
            throw Failure(message: "Dropped folder was copied or its subfolders were not loaded")
        }
        print("UI_PASS: folder drop on a tree row adds a root and preserves its subfolders")

        _ = model.acceptSidebarDrop([NSItemProvider(object: secondary as NSURL), NSItemProvider(object: tertiary as NSURL)])
        try await wait("multiple folder drop") { model.activeOperations == 0 && !model.isScanning && model.roots.count == 3 }
        model.persist()
        var saved = try WorkspaceStorage(directory: URL(fileURLWithPath: storageArgument)).load()
        guard saved.folders.count == 3 else { throw Failure(message: "Dropped folders were not persisted") }
        for index in saved.folders.indices { _ = try saved.folders[index].resolve() }
        guard try Data(contentsOf: originalPDF) == originalData, try Data(contentsOf: secondPDF) == originalData else {
            throw Failure(message: "Folder drop changed an original document")
        }
        print("UI_PASS: multiple folder drops persist bookmarks and leave original files unchanged")

        for root in model.roots where root.url?.path != rootURL.path { model.closeFolder(root.id) }
        guard let primary = model.roots.first else { throw Failure(message: "Primary root lost") }
        model.selectedFolderID = primary.id.uuidString + ":"
        model.persist()
    }

    static func checkFolderMoves(model: AppModel) async throws {
        guard let fixture = AppModel.argument("--ui-test-root"), fixture.contains("/.build/qa/"),
              let storage = AppModel.argument("--ui-test-storage"), storage.contains("/.build/qa/"), model.roots.isEmpty else {
            throw Failure(message: "Folder-move checks require an isolated, empty workspace")
        }
        let base = URL(fileURLWithPath: fixture).deletingLastPathComponent()
        let first = base.appendingPathComponent("Ordner-Quelle"), second = base.appendingPathComponent("Ordner-Ziel")
        let source = first.appendingPathComponent("Projekt"), nested = source.appendingPathComponent("Unterordner")
        let occupied = second.appendingPathComponent("Projekt")
        for directory in [nested, source.appendingPathComponent("Leer"), occupied] { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
        let template = try Data(contentsOf: base.appendingPathComponent("Import.pdf"))
        let pdf = source.appendingPathComponent("21.06.2026 - Beleg.pdf"), nestedPDF = nested.appendingPathComponent("01.01.2026 - Anlage.pdf")
        try template.write(to: pdf); try template.write(to: nestedPDF)
        try Data("Vorhandene Zieldatei".utf8).write(to: occupied.appendingPathComponent("Behalten.txt"))
        try Data("Weitere Datei".utf8).write(to: source.appendingPathComponent("Notizen.txt"))
        let originalFile = try FileMetadata.file(at: pdf, rootID: UUID(), relativePath: pdf.lastPathComponent)
        _ = try await FileOperations().setDocumentDate(originalFile, to: DocumentDate(isoValue: "2024-02-29")!)
        let bytes = try Data(contentsOf: pdf)
        model.addFolders([first, second, nested])
        try await wait("three folder-move roots") { !model.isScanning && model.roots.count == 3 && model.allFiles.count == 3 }
        guard let sourceNode = model.folderNodes.first(where: { $0.url.path == source.path }),
              let targetNode = model.folderNodes.first(where: { $0.url.path == second.path }),
              let childNode = model.folderNodes.first(where: { $0.url.path == nested.path && $0.rootID == sourceNode.rootID }),
              let aliasID = model.roots.first(where: { $0.url?.path == nested.path })?.id else { throw Failure(message: "Missing folder-move fixtures") }
        model.selectedFolderID = sourceNode.id
        guard await model.saveSort(DocumentSort(field: .documentDate, direction: .ascending), for: sourceNode) else { throw Failure(message: "Could not set source sort") }
        try await wait("source indexing complete") { !model.isScanning && model.indexProgress == nil && model.coverage.total == 2 && model.coverage.indexed == 2 }
        model.selectedDocumentID = model.hits.first?.id
        model.expandedIDs.insert(sourceNode.id); model.expandedIDs.insert(childNode.id)
        let metadata = try Data(contentsOf: source.appendingPathComponent(FolderPresentationStore.filename))
        let childMetadata = try Data(contentsOf: nested.appendingPathComponent(FolderPresentationStore.filename))
        let provider = model.dragProvider(for: sourceNode)
        guard provider.hasItemConformingToTypeIdentifier(internalFolderType),
              !model.canDropFolder(on: sourceNode), !model.canDropFolder(on: childNode), model.canDropFolder(on: targetNode),
              !model.acceptSidebarDrop([provider]) else { throw Failure(message: "Folder drop validation failed") }
        for invalidTarget in [sourceNode, childNode] {
            guard model.acceptSidebarDrop([model.dragProvider(for: sourceNode)], folder: invalidTarget) else { throw Failure(message: "Missing guarded folder-drop route") }
            try await wait("invalid folder move rejected") { model.activeOperations == 0 && !model.isScanning }
            guard model.notice != nil, FileManager.default.fileExists(atPath: source.path), try Data(contentsOf: pdf) == bytes else { throw Failure(message: "Invalid folder move changed files or failed silently") }
            model.notice = nil
        }
        print("UI_PASS: internal folder payload; self/descendant and empty-sidebar drops are rejected")
        guard model.acceptSidebarDrop([model.dragProvider(for: sourceNode)], folder: targetNode) else { throw Failure(message: "Folder move rejected") }
        let moved = second.appendingPathComponent("Projekt (2)")
        try await wait("folder tree moved across roots") { model.activeOperations == 0 && !model.isScanning && model.selectedFolder?.url.path == moved.path && model.hits.count == 1 }
        guard !FileManager.default.fileExists(atPath: source.path),
              try Data(contentsOf: moved.appendingPathComponent(pdf.lastPathComponent)) == bytes,
              try Data(contentsOf: moved.appendingPathComponent("Unterordner/" + nestedPDF.lastPathComponent)) == template,
              try Data(contentsOf: moved.appendingPathComponent(FolderPresentationStore.filename)) == metadata,
              try Data(contentsOf: moved.appendingPathComponent("Unterordner/" + FolderPresentationStore.filename)) == childMetadata,
              try String(contentsOf: occupied.appendingPathComponent("Behalten.txt"), encoding: .utf8) == "Vorhandene Zieldatei",
              FileManager.default.fileExists(atPath: moved.appendingPathComponent("Leer").path),
              FileManager.default.fileExists(atPath: moved.appendingPathComponent("Notizen.txt").path),
              model.selectedHit?.file.url.path == moved.appendingPathComponent(pdf.lastPathComponent).path,
              model.hits.first?.file.documentDate?.isoValue == "2024-02-29",
              model.selectedSort.direction == .ascending,
              model.roots.first(where: { $0.id == aliasID })?.url?.path == moved.appendingPathComponent("Unterordner").path,
              model.expandedIDs.contains(targetNode.id) else { throw Failure(message: "Moved tree, selection, metadata or nested root was not preserved") }
        print("UI_PASS: folder moves across roots preserve whole trees, date metadata, sorting, selection and open subfolder references")
        try await wait("search coverage at moved location", timeout: 10) { model.coverage.total == 2 && model.coverage.indexed == 2 }
        model.query = "Importierte"
        try await wait("search after folder move") { !model.isSearching && model.hits.count == 2 }
        guard model.hits.allSatisfy({ $0.file.url.path.hasPrefix(moved.path + "/") }) else { throw Failure(message: "Search returned stale pre-move paths") }
        model.query = ""
        print("UI_PASS: existing full-text search follows relocated PDF paths")
        guard let alias = model.folderNodes.first(where: { $0.rootID == aliasID && $0.relativePath.isEmpty }),
              let firstRoot = model.folderNodes.first(where: { $0.url.path == first.path }) else { throw Failure(message: "Moved open-root reference missing") }
        model.selectedFolderID = alias.id
        _ = model.acceptSidebarDrop([model.dragProvider(for: alias)], folder: firstRoot)
        let movedRoot = first.appendingPathComponent("Unterordner")
        try await wait("opened root moved") { model.activeOperations == 0 && !model.isScanning && model.selectedFolder?.url.path == movedRoot.path && model.hits.count == 1 }
        guard !FileManager.default.fileExists(atPath: moved.appendingPathComponent("Unterordner").path),
              try Data(contentsOf: movedRoot.appendingPathComponent(nestedPDF.lastPathComponent)) == template,
              !model.roots.contains(where: { $0.id == aliasID }), model.roots.count == 2 else { throw Failure(message: "Moved root retained a duplicate top-level shortcut") }
        model.persist()
        var saved = try WorkspaceStorage(directory: URL(fileURLWithPath: storage)).load()
        guard saved.folders.count == 2 else { throw Failure(message: "Moved root references not persisted") }
        for index in saved.folders.indices {
            let resolved = try saved.folders[index].resolve()
            guard resolved.path == model.roots.first(where: { $0.id == saved.folders[index].id })?.url?.path else { throw Failure(message: "Moved bookmark resolves to the old location") }
        }
        print("UI_PASS: moving an opened root integrates it into the target tree without a duplicate shortcut")
    }

    static func checkNativeFolderHierarchy(model: AppModel) async throws {
        guard let fixture = AppModel.argument("--ui-test-root"), fixture.contains("/.build/qa/"),
              AppModel.argument("--ui-test-storage")?.contains("/.build/qa/") == true, model.roots.isEmpty else {
            throw Failure(message: "Native hierarchy checks require an isolated, empty workspace")
        }
        let base = URL(fileURLWithPath: fixture).deletingLastPathComponent()
        let year = base.appendingPathComponent("2026"), media = year.appendingPathComponent("Media Markt")
        let location = media.appendingPathComponent("Glienicke Nordbahn")
        try FileManager.default.createDirectory(at: location, withIntermediateDirectories: true)
        let bytes = try Data(contentsOf: base.appendingPathComponent("Import.pdf"))
        try bytes.write(to: location.appendingPathComponent("Beleg.pdf"))
        model.addFolders([year])
        try await wait("nested 2026 hierarchy") { !model.isScanning && model.folderNodes.count == 3 }
        for node in model.folderNodes { model.expandedIDs.insert(node.id) }
        try await wait("native outline rows") {
            guard let content = NSApp.windows.first(where: { $0.isVisible })?.contentView else { return false }
            return descendants(content, of: NSOutlineView.self).contains { $0.identifier?.rawValue == "folder-tree" && $0.numberOfRows == 3 }
        }
        guard let window = NSApp.windows.first(where: { $0.isVisible }), let content = window.contentView,
              let outline = descendants(content, of: NSOutlineView.self).first(where: { $0.identifier?.rawValue == "folder-tree" }) else { throw Failure(message: "Native outline missing") }

        func nativeDrop(from sourceURL: URL, into targetURL: URL) async throws {
            func row(_ path: String) -> Int? {
                (0..<outline.numberOfRows).first { (outline.item(atRow: $0) as? NativeFolderTree.Entry)?.node?.url.path == path }
            }
            try await wait("native source and destination rows", timeout: 10) { row(sourceURL.path) != nil && row(targetURL.path) != nil }
            guard let sourceRow = row(sourceURL.path), let targetRow = row(targetURL.path),
                  let sourceItem = outline.item(atRow: sourceRow),
                  let writer = outline.dataSource?.outlineView?(outline, pasteboardWriterForItem: sourceItem) else { throw Failure(message: "Native folder drag source does not provide a pasteboard item") }
            // Click the actual native name cell first; no direct model selection.
            let sourceCell = outline.frameOfCell(atColumn: 0, row: sourceRow)
            let point = outline.convert(NSPoint(x: sourceCell.minX + 55, y: sourceCell.midY), to: nil)
            let timestamp = ProcessInfo.processInfo.systemUptime
            for (type, offset) in [(NSEvent.EventType.leftMouseDown, 0.0), (.leftMouseUp, 0.05)] {
                guard let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: timestamp + offset, windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0) else { throw Failure(message: "Cannot create folder click") }
                NSApp.postEvent(event, atStart: false)
            }
            try await wait("native folder name selection", timeout: 5) { model.selectedFolder?.url.path == sourceURL.path }
            let pasteboard = NSPasteboard(name: NSPasteboard.Name("de.pdfablage.qa." + UUID().uuidString))
            defer { pasteboard.releaseGlobally() }
            guard pasteboard.writeObjects([writer]) else { throw Failure(message: "Native drag pasteboard is empty") }
            let targetRect = outline.rect(ofRow: targetRow)
            let targetPoint = outline.convert(NSPoint(x: 110, y: targetRect.midY), to: nil)
            let info = NativeDragInfo(pasteboard: pasteboard, window: window, source: outline, location: targetPoint)
            // AppKit determines the row under the pointer and calls its real
            // outline destination methods, including drop-target highlighting.
            let entered = outline.draggingEntered(info)
            let updated = outline.draggingUpdated(info)
            guard entered.contains(.move) || updated.contains(.move), outline.prepareForDragOperation(info), outline.performDragOperation(info) else {
                outline.draggingExited(info)
                throw Failure(message: "Native outline rejected the folder drag at „\(targetURL.lastPathComponent)“ (\(entered.rawValue)/\(updated.rawValue))")
            }
            outline.concludeDragOperation(info)
            try await wait("native folder drop completed", timeout: 15) { model.activeOperations == 0 && !model.isScanning }
            guard model.notice == nil else { throw Failure(message: model.notice?.message ?? "Folder move failed") }
        }

        try await nativeDrop(from: location, into: year)
        let directChild = year.appendingPathComponent("Glienicke Nordbahn")
        guard FileManager.default.fileExists(atPath: directChild.appendingPathComponent("Beleg.pdf").path),
              !FileManager.default.fileExists(atPath: location.path),
              try Data(contentsOf: directChild.appendingPathComponent("Beleg.pdf")) == bytes,
              model.selectedFolder?.url.path == directChild.path,
              model.scans.values.first?.tree.children.map(\.name).contains("Glienicke Nordbahn") == true,
              model.folderNodes.first(where: { $0.url.path == media.path })?.children.isEmpty == true else { throw Failure(message: "Glienicke is not a direct child of 2026") }
        print("UI_PASS: native outline name click, drag pasteboard and pointer-targeted drop move 2026/Media Markt/Glienicke Nordbahn directly into 2026")

        for root in model.roots { model.closeFolder(root.id) }
        let separate = base.appendingPathComponent("Separat")
        let separateYear = separate.appendingPathComponent("2026"), separateMedia = separate.appendingPathComponent("Media Markt"), separateLocation = separate.appendingPathComponent("Glienicke Nordbahn")
        for directory in [separateYear, separateMedia, separateLocation] { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
        try bytes.write(to: separateLocation.appendingPathComponent("Beleg.pdf"))
        model.addFolders([separateYear, separateMedia, separateLocation])
        try await wait("three separate native roots") { !model.isScanning && model.roots.count == 3 }
        try await nativeDrop(from: separateLocation, into: separateYear)
        let combined = separateYear.appendingPathComponent("Glienicke Nordbahn")
        guard model.roots.count == 2, !model.roots.contains(where: { $0.saved.name == "Glienicke Nordbahn" }),
              !FileManager.default.fileExists(atPath: separateLocation.path),
              !FileManager.default.fileExists(atPath: separateMedia.appendingPathComponent("Glienicke Nordbahn").path),
              try Data(contentsOf: combined.appendingPathComponent("Beleg.pdf")) == bytes,
              model.selectedFolder?.url.path == combined.path else { throw Failure(message: "Moved top-level folder was not integrated under 2026") }
        print("UI_PASS: separate roots 2026 / Media Markt / Glienicke Nordbahn become 2026/Glienicke Nordbahn without a duplicate top-level entry")

        model.addFolders([combined])
        try await wait("already-contained folder shortcut") { !model.isScanning && model.roots.count == 3 }
        // The visible child and the additional shortcut point at the same URL;
        // use the root row as the source for this no-filesystem-change case.
        let aliasRow = (0..<outline.numberOfRows).first { let entry = outline.item(atRow: $0) as? NativeFolderTree.Entry; return entry?.node?.url.path == combined.path && entry?.node?.relativePath.isEmpty == true }
        guard let aliasRow, let alias = outline.item(atRow: aliasRow) as? NativeFolderTree.Entry, let node = alias.node,
              let destination = model.folderNodes.first(where: { $0.url.path == separateYear.path }) else { throw Failure(message: "Shortcut fixture missing") }
        _ = model.acceptSidebarDrop([model.dragProvider(for: node)], folder: destination)
        try await wait("redundant shortcut integrated") { model.activeOperations == 0 && !model.isScanning && model.roots.count == 2 }
        guard try Data(contentsOf: combined.appendingPathComponent("Beleg.pdf")) == bytes else { throw Failure(message: "No-op folder integration modified a PDF") }
        print("UI_PASS: an already-contained open folder integrates into its parent tree without rewriting files")

        let incomingFolder = base.appendingPathComponent("Finder-Neu")
        try FileManager.default.createDirectory(at: incomingFolder, withIntermediateDirectories: true)
        for incoming in [incomingFolder, base.appendingPathComponent("Import.pdf")] {
            let targetRow = (0..<outline.numberOfRows).first { (outline.item(atRow: $0) as? NativeFolderTree.Entry)?.node?.url.path == separateYear.path }
            guard let targetRow else { throw Failure(message: "Finder drop target row missing") }
            let pasteboard = NSPasteboard(name: NSPasteboard.Name("de.pdfablage.qa.finder." + UUID().uuidString))
            defer { pasteboard.releaseGlobally() }
            guard pasteboard.writeObjects([incoming as NSURL]) else { throw Failure(message: "Finder URL pasteboard unavailable") }
            let point = outline.convert(NSPoint(x: 110, y: outline.rect(ofRow: targetRow).midY), to: nil)
            let info = NativeDragInfo(pasteboard: pasteboard, window: window, source: nil, location: point, operation: .copy)
            let entered = outline.draggingEntered(info), updated = outline.draggingUpdated(info)
            guard entered.contains(.copy) || updated.contains(.copy), outline.prepareForDragOperation(info), outline.performDragOperation(info) else { throw Failure(message: "Native Finder drop rejected") }
            outline.concludeDragOperation(info)
            try await wait("native Finder drop") { model.activeOperations == 0 && !model.isScanning }
            guard model.notice == nil else { throw Failure(message: model.notice?.message ?? "Finder drop failed") }
            if incoming == incomingFolder {
                guard let opened = model.roots.first(where: { $0.url?.path == incomingFolder.path }), model.roots.count == 3,
                      !FileManager.default.fileExists(atPath: separateYear.appendingPathComponent("Finder-Neu").path) else { throw Failure(message: "Native Finder folder drop moved or copied its source") }
                model.closeFolder(opened.id)
            } else {
                guard try Data(contentsOf: incoming) == bytes,
                      try Data(contentsOf: separateYear.appendingPathComponent("Import.pdf")) == bytes else { throw Failure(message: "Native Finder PDF copy failed") }
            }
        }
        print("UI_PASS: native outline Finder-folder drop opens a root; Finder-PDF drop copies into the highlighted year and preserves its source")
        if let child = model.folderNodes.first(where: { $0.url.path == combined.path }) { model.selectedFolderID = child.id }
        model.persist()
    }

    static func run(model: AppModel) async throws {
        guard let rootArgument = AppModel.argument("--ui-test-root"), let importArgument = AppModel.argument("--ui-test-source") else { throw Failure(message: "Missing synthetic fixture arguments") }
        let fixtureURL = URL(fileURLWithPath: rootArgument)
        // Never run diagnostic mutations against a normally opened user workspace.
        guard fixtureURL.path.contains("/.build/qa/"), AppModel.argument("--ui-test-storage")?.contains("/.build/qa/") == true else { throw Failure(message: "UI checks require an isolated .build/qa workspace") }
        try await checkSidebarFolderDrops(model: model)
        try await wait("initial folder scan") { !model.isScanning && !model.allFiles.isEmpty }
        guard let root = model.roots.first, let tree = model.scans[root.id]?.tree,
              tree.url.standardizedFileURL == fixtureURL.standardizedFileURL else { throw Failure(message: "Unexpected fixture root") }
        let source = URL(fileURLWithPath: importArgument)
        guard source.path.contains("/.build/qa/") else { throw Failure(message: "Import fixture outside diagnostic directory") }
        try await checkDocumentClicks(model: model)
        let sourceBefore = try Data(contentsOf: source)
        guard model.acceptSidebarDrop([NSItemProvider(object: source as NSURL)], folder: tree) else { throw Failure(message: "External drop rejected") }
        try await wait("external PDF copy") { model.activeOperations == 0 && model.allFiles.contains { $0.relativePath == "Import.pdf" } }
        guard try Data(contentsOf: source) == sourceBefore else { throw Failure(message: "Drop altered the source") }
        print("UI_PASS: external NSItemProvider copy; source unchanged")

        _ = model.acceptDrop([NSItemProvider(object: source as NSURL)], folder: tree)
        try await wait("duplicate copy") { model.activeOperations == 0 && model.allFiles.contains { $0.relativePath == "Import (2).pdf" } }
        print("UI_PASS: duplicate filename gets a suffix")

        guard let imported = model.allFiles.first(where: { $0.relativePath == "Import.pdf" }), let child = tree.children.first(where: { $0.name == "2025" }) else { throw Failure(message: "Move fixtures unavailable") }
        _ = model.acceptSidebarDrop([model.dragProvider(for: imported)], folder: child)
        try await wait("internal drag move") { model.activeOperations == 0 && model.allFiles.contains { $0.relativePath == "2025/Import.pdf" } }
        guard !FileManager.default.fileExists(atPath: fixtureURL.appendingPathComponent("Import.pdf").path) else { throw Failure(message: "Internal move left the original in place") }
        print("UI_PASS: internal NSItemProvider move")

        let request = NameRequest(action: .newFolder(tree))
        guard await model.commitName("Archiv", request: request) else { throw Failure(message: model.editorError ?? "Folder creation failed") }
        try await wait("new subfolder") { model.folderNodes.contains { $0.name == "Archiv" } }
        print("UI_PASS: native folder operation updates the tree")

        let selection = root.id.uuidString + ":"
        model.selectedFolderID = selection
        model.startIndexing(includeOnline: true)
        try await wait("OCR and search coverage") { model.indexProgress == nil && model.coverage.total > 0 && model.coverage.indexed == model.coverage.total }
        model.query = "Gesamtbetrag"
        try await wait("page-aware search") { !model.isSearching && model.hits.contains { $0.file.name.contains("Eingescannter") && $0.page == 0 } }
        print("UI_PASS: OCR search returns the scanned page")
        model.query = ""
        try await wait("document list restored") { !model.isSearching && model.hits.count >= 3 }
        model.persist()
        guard let storagePath = AppModel.argument("--ui-test-storage") else { throw Failure(message: "No isolated workspace") }
        let persisted = try WorkspaceStorage(directory: URL(fileURLWithPath: storagePath)).load()
        guard persisted.folders.count == 1, persisted.selectedFolderID == selection else { throw Failure(message: "Workspace state not persisted") }
        model.closeFolder(root.id)
        guard FileManager.default.fileExists(atPath: fixtureURL.appendingPathComponent("2025/Import.pdf").path) else { throw Failure(message: "Closing a root deleted a file") }
        model.addFolders([fixtureURL])
        try await wait("reopened folder") { !model.isScanning && model.hits.count >= 3 }
        print("UI_PASS: persisted folder state; closing preserves files")

        let secondary = fixtureURL.deletingLastPathComponent().appendingPathComponent("Projektunterlagen", isDirectory: true)
        try FileManager.default.createDirectory(at: secondary, withIntermediateDirectories: true)
        _ = model.acceptSidebarDrop([NSItemProvider(object: secondary as NSURL)])
        try await wait("two concurrent roots") { !model.isScanning && model.roots.count == 2 }
        guard let primaryID = model.roots.first(where: { $0.url?.standardizedFileURL == fixtureURL.standardizedFileURL })?.id else { throw Failure(message: "Primary root lost") }
        model.selectedFolderID = primaryID.uuidString + ":"
        try await wait("primary document list") { model.hits.count >= 3 }
        model.persist()
        print("UI_PASS: multiple concurrently opened folders")
    }

    static func checkDocumentDates(model: AppModel) async throws {
        guard let fixture = AppModel.argument("--ui-test-root"), fixture.contains("/.build/qa/"),
              let storage = AppModel.argument("--ui-test-storage"), storage.contains("/.build/qa/"), model.roots.isEmpty else {
            throw Failure(message: "Date checks require an isolated, empty workspace")
        }
        let base = URL(fileURLWithPath: fixture).deletingLastPathComponent()
        let folderURL = base.appendingPathComponent("Dokumentdaten", isDirectory: true)
        try FileManager.default.createDirectory(at: folderURL.appendingPathComponent("Unterordner"), withIntermediateDirectories: true)
        let originalTemplate = try Data(contentsOf: base.appendingPathComponent("Import.pdf"))
        for name in ["31.12.2025 - Jahresende.pdf", "01.01.2026 - Jahresanfang.pdf", "Undatiert.pdf", "Unterordner/15.03.2026 - Beleg.pdf"] {
            try originalTemplate.write(to: folderURL.appendingPathComponent(name))
        }
        _ = model.acceptSidebarDrop([NSItemProvider(object: folderURL as NSURL)])
        try await wait("dated folder scan") { !model.isScanning && model.hits.count == 3 }
        guard let folder = model.selectedFolder else { throw Failure(message: "Date folder unavailable") }
        guard model.hits.map(\.file.name) == ["01.01.2026 - Jahresanfang.pdf", "31.12.2025 - Jahresende.pdf", "Undatiert.pdf"] else { throw Failure(message: "Document-date default ordering is wrong") }
        guard try Data(contentsOf: folderURL.appendingPathComponent("01.01.2026 - Jahresanfang.pdf")) == originalTemplate,
              try PDFDateMetadata.read(from: folderURL.appendingPathComponent("31.12.2025 - Jahresende.pdf")) == nil else { throw Failure(message: "Opening a folder rewrote an existing PDF") }
        print("UI_PASS: document-date ordering across years; opening existing PDFs is read-only")

        let ascending = DocumentSort(field: .documentDate, direction: .ascending)
        guard await model.saveSort(ascending, for: folder) else { throw Failure(message: "Portable sort could not be saved") }
        try await wait("ascending date ordering") { !model.isScanning && model.hits.first?.file.name.contains("Jahresende") == true }
        let presentation = try await FolderPresentationStore().load(in: folderURL)
        guard presentation.sort == ascending else { throw Failure(message: "Sort setting missing from folder file") }
        print("UI_PASS: selectable date direction is persisted per folder")

        let source = base.appendingPathComponent("21.06.2026 - Import.pdf")
        try originalTemplate.write(to: source)
        _ = model.acceptDrop([NSItemProvider(object: source as NSURL)], folder: folder)
        try await wait("dated PDF import") { model.activeOperations == 0 && !model.isScanning && model.hits.count == 4 }
        let imported = folderURL.appendingPathComponent(source.lastPathComponent)
        guard try PDFDateMetadata.read(from: imported)?.isoValue == "2026-06-21", try Data(contentsOf: source) == originalTemplate else { throw Failure(message: "Import date embedding or source integrity failed") }
        print("UI_PASS: dropped PDF gets embedded date; source remains byte-identical")

        guard let undated = model.hits.first(where: { $0.file.name == "Undatiert.pdf" })?.file else { throw Failure(message: "Undated fixture unavailable") }
        guard await model.saveDocumentDate(DocumentDate(isoValue: "2024-02-29")!, for: undated) else { throw Failure(message: model.editorError ?? "Manual date failed") }
        try await wait("manual date sorting") { !model.isScanning && model.hits.first?.file.name == "Undatiert.pdf" }
        guard let updated = model.hits.first?.file else { throw Failure(message: "Manual date result missing") }
        model.requestDocumentDate(updated)
        try await wait("date editor sheet", timeout: 10) { NSApp.windows.contains { $0.isVisible && $0.sheetParent != nil } }
        guard let sheet = NSApp.windows.first(where: { $0.isVisible && $0.sheetParent != nil }), let view = sheet.contentView else { throw Failure(message: "Date editor not displayed") }
        if let picker = descendants(view, of: NSDatePicker.self).first {
            guard DocumentDate(date: picker.dateValue).isoValue == "2024-02-29" else { throw Failure(message: "Date picker does not show the stored document date") }
        }
        try await Task.sleep(nanoseconds: 600_000_000)
        view.layoutSubtreeIfNeeded()
        if let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
            view.cacheDisplay(in: view.bounds, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])?.write(to: base.appendingPathComponent("date-editor.png"))
        }
        model.dateRequest = nil
        try await wait("date editor dismissed", timeout: 10) { !sheet.isVisible }
        print("UI_PASS: manual document date reorders the list and populates its calendar editor")

        model.requestBulkDocumentDates()
        model.startBulkDocumentDates(in: folder, recursive: false)
        try await wait("nonrecursive bulk dates") { model.bulkDateSummary != nil && model.bulkDateProgress == nil && !model.isScanning }
        guard model.bulkDateIssues.isEmpty,
              try PDFDateMetadata.read(from: folderURL.appendingPathComponent("31.12.2025 - Jahresende.pdf"))?.isoValue == "2025-12-31",
              try PDFDateMetadata.read(from: folderURL.appendingPathComponent("Unterordner/15.03.2026 - Beleg.pdf")) == nil else { throw Failure(message: "Nonrecursive batch changed the wrong files: \(model.bulkDateIssues)") }
        model.bulkDateRequest = nil
        model.requestBulkDocumentDates()
        model.startBulkDocumentDates(in: folder, recursive: true)
        try await wait("recursive bulk dates") { model.bulkDateSummary != nil && model.bulkDateProgress == nil && !model.isScanning }
        guard model.bulkDateIssues.isEmpty,
              try PDFDateMetadata.read(from: folderURL.appendingPathComponent("Unterordner/15.03.2026 - Beleg.pdf"))?.isoValue == "2026-03-15" else { throw Failure(message: "Recursive batch failed: \(model.bulkDateIssues)") }
        model.bulkDateRequest = nil
        print("UI_PASS: batch writes respect the subfolder option")

        let unknownFolder = base.appendingPathComponent("Unbekannte-Einstellungen", isDirectory: true)
        try FileManager.default.createDirectory(at: unknownFolder, withIntermediateDirectories: true)
        try originalTemplate.write(to: unknownFolder.appendingPathComponent("Test.pdf"))
        let unrelated = Data("{\"anderesProgramm\":true}".utf8)
        try unrelated.write(to: unknownFolder.appendingPathComponent(FolderPresentationStore.filename))
        model.addFolders([unknownFolder])
        try await wait("unknown settings folder") { !model.isScanning && model.selectedFolder?.url.path == unknownFolder.path }
        guard let readonlyFolder = model.selectedFolder else { throw Failure(message: "Local sort fixture unavailable") }
        guard !(await model.saveSort(DocumentSort(field: .name, direction: .descending), for: readonlyFolder)), model.sortStorageIssue != nil,
              try Data(contentsOf: unknownFolder.appendingPathComponent(FolderPresentationStore.filename)) == unrelated else { throw Failure(message: "Unrecognized folder metadata was overwritten") }
        model.closeFolder(readonlyFolder.rootID)
        print("UI_PASS: unrecognized folder settings are preserved; local sorting remains usable")

        let copiedFolder = base.appendingPathComponent("Neuer-Mac", isDirectory: true)
        try FileManager.default.copyItem(at: folderURL, to: copiedFolder)
        model.closeFolder(folder.rootID)
        model.addFolders([copiedFolder])
        try await wait("portable folder reopening") { !model.isScanning && model.hits.count == 4 }
        guard model.selectedSort == ascending, model.hits.first?.file.name == "Undatiert.pdf", model.hits.first?.file.documentDate?.isoValue == "2024-02-29" else { throw Failure(message: "Fresh folder path did not restore portable dates and sorting") }
        model.persist()
        print("UI_PASS: copied folder restores dates and sorting independently of local folder identity")
    }
}
