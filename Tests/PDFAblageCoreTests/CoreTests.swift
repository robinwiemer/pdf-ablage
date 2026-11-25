import Foundation
import PDFKit
import CoreText
import CryptoKit
import PDFAblageCore

final class CoreChecks {
    private var directory: URL!
    func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("PDF-Ablage-Tests-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    func tearDownWithError() throws { try FileManager.default.removeItem(at: directory) }

    func testCopyNeverOverwritesAndLeavesSourceUnchanged() async throws {
        let source = directory.appendingPathComponent("Rechnung.pdf")
        try makePDF(at: source, texts: ["Rechnung 2026"])
        let before = try Data(contentsOf: source)
        let target = directory.appendingPathComponent("Ziel", isDirectory: true)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        let operations = FileOperations()
        let first = try await operations.copyPDF(from: source, into: target)
        let second = try await operations.copyPDF(from: source, into: target)
        try expectEqual(first.lastPathComponent, "Rechnung.pdf")
        try expectEqual(second.lastPathComponent, "Rechnung (2).pdf")
        try expectEqual(try Data(contentsOf: source), before)
        try expectEqual(try Data(contentsOf: first), before)
        try expectEqual(try Data(contentsOf: second), before)
        try expectFalse(try FileManager.default.contentsOfDirectory(atPath: target.path).contains { $0.hasPrefix(".pdfablage") })
    }

    func testFolderRenameAndMovePreserveBothFilesOnConflict() async throws {
        let operations = FileOperations()
        let folder = try await operations.createFolder(in: directory, name: "  Unterlagen  ")
        try expectEqual(folder.lastPathComponent, "Unterlagen")
        try await expectAsyncThrows { _ = try await operations.createFolder(in: directory, name: "Unterlagen") }
        let source = directory.appendingPathComponent("Alt.pdf")
        try makePDF(at: source, texts: ["Original"])
        let renamed = try await operations.renamePDF(source, to: "Neu")
        try expectEqual(renamed.lastPathComponent, "Neu.pdf")
        try expectFalse(FileManager.default.fileExists(atPath: source.path))
        let occupied = folder.appendingPathComponent("Neu.pdf")
        try makePDF(at: occupied, texts: ["Vorhandenes Dokument"])
        let occupiedData = try Data(contentsOf: occupied)
        let moved = try await operations.movePDF(renamed, into: folder)
        try expectEqual(moved.lastPathComponent, "Neu (2).pdf")
        try expectFalse(FileManager.default.fileExists(atPath: renamed.path))
        try expectEqual(try Data(contentsOf: occupied), occupiedData)
        try expectTrue(try PDFTextExtractor.extract(from: moved)[0].text.contains("Original"))
        try await expectAsyncThrows { _ = try await operations.renamePDF(moved, to: "Neu.pdf") }
    }

    func testContainmentRejectsTraversalAndSymlinkEscapes() throws {
        let root = directory.appendingPathComponent("Root")
        let outside = directory.appendingPathComponent("Outside")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("Link"), withDestinationURL: outside)
        try expectThrows(try FileMetadata.containedURL(root: root, relativePath: "../Outside"))
        try expectThrows(try FileMetadata.containedURL(root: root, relativePath: "/tmp"))
        try expectThrows(try FileMetadata.containedURL(root: root, relativePath: "Link/example.pdf"))
        try expectEqual(try FileMetadata.containedURL(root: root, relativePath: "Beleg.pdf"), root.resolvingSymlinksInPath().appendingPathComponent("Beleg.pdf"))
    }

    func testFolderMovesPreserveTreeDatesAndSearchWithoutOverwriting() async throws {
        let first = directory.appendingPathComponent("Quelle"), second = directory.appendingPathComponent("Ziel")
        let source = first.appendingPathComponent("Sammlung.2026"), nested = source.appendingPathComponent("Unterordner")
        let occupied = second.appendingPathComponent(source.lastPathComponent)
        for folder in [nested, source.appendingPathComponent("Leer"), occupied] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        let sourceURL = nested.appendingPathComponent("21.06.2026 - Beleg.pdf")
        try makePDF(at: sourceURL, texts: ["Originalbeleg"])
        let sourceRoot = UUID(), targetRoot = UUID(), operations = FileOperations()
        var oldFile = try FileMetadata.file(at: sourceURL, rootID: sourceRoot, relativePath: "Sammlung.2026/Unterordner/21.06.2026 - Beleg.pdf")
        oldFile = try await operations.setDocumentDate(oldFile, to: DocumentDate(isoValue: "2024-02-29")!).updated
        let store = FolderPresentationStore(), sort = DocumentSort(field: .documentDate, direction: .ascending)
        try await store.merge(in: nested, sort: sort, dates: [oldFile.name: PortableDateEntry(date: oldFile.documentDate!, source: .pdf, fingerprint: oldFile.fingerprint)])
        let pdfBytes = try Data(contentsOf: sourceURL)
        let settingsBytes = try Data(contentsOf: nested.appendingPathComponent(FolderPresentationStore.filename))
        try Data("Geschuetzter Zielinhalt".utf8).write(to: occupied.appendingPathComponent("Behalten.txt"))
        try Data("Weitere Datei".utf8).write(to: source.appendingPathComponent(".versteckt"))
        let index = try SearchIndex(url: directory.appendingPathComponent("index.sqlite"))
        try await index.reconcile(files: [oldFile], rootID: sourceRoot, removeMissing: true)
        try await index.store(pages: [ExtractedPage(number: 0, text: "Vorhandener OCR Suchbegriff")], for: oldFile)

        try await expectAsyncThrows { _ = try await operations.moveFolder(source, into: source) }
        try await expectAsyncThrows { _ = try await operations.moveFolder(source, into: nested) }
        try await expectAsyncThrows { _ = try await operations.moveFolder(source, into: sourceURL) }
        let link = directory.appendingPathComponent("Link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: source)
        try await expectAsyncThrows { _ = try await operations.moveFolder(link, into: second) }
        try await expectAsyncThrows { _ = try await operations.moveFolder(second, into: link) }
        let unchanged = try await operations.moveFolder(source, into: first)
        try expectEqual(unchanged.path, source.path)
        try expectEqual(try Data(contentsOf: sourceURL), pdfBytes)

        let moved = try await operations.moveFolder(source, into: second)
        try expectEqual(moved.lastPathComponent, "Sammlung.2026 (2)")
        try expectFalse(FileManager.default.fileExists(atPath: source.path))
        try expectEqual(try String(contentsOf: occupied.appendingPathComponent("Behalten.txt"), encoding: .utf8), "Geschuetzter Zielinhalt")
        try expectEqual(try String(contentsOf: moved.appendingPathComponent(".versteckt"), encoding: .utf8), "Weitere Datei")
        try expectTrue(FileManager.default.fileExists(atPath: moved.appendingPathComponent("Leer").path))
        let newURL = moved.appendingPathComponent("Unterordner/" + oldFile.name)
        try expectEqual(try Data(contentsOf: newURL), pdfBytes)
        try expectEqual(try Data(contentsOf: moved.appendingPathComponent("Unterordner/" + FolderPresentationStore.filename)), settingsBytes)
        try expectEqual(try PDFDateMetadata.read(from: newURL)?.isoValue, "2024-02-29")
        let newFile = try FileMetadata.file(at: newURL, rootID: targetRoot, relativePath: moved.lastPathComponent + "/Unterordner/" + oldFile.name)
        try await index.copyTextAfterMove(from: oldFile, to: newFile)
        try await index.reconcile(files: [], rootID: sourceRoot, removeMissing: true)
        try await index.reconcile(files: [newFile], rootID: targetRoot, removeMissing: true)
        let targetMatches = try await index.search("Suchbegriff", rootID: targetRoot)
        let sourceMatches = try await index.search("Suchbegriff", rootID: sourceRoot)
        let coverage = try await index.coverage(for: [newFile])
        try expectEqual(targetMatches.first?.fileID, newFile.id)
        try expectTrue(sourceMatches.isEmpty)
        try expectEqual(coverage.indexed, 1)
        let pendingAlias = PDFFile(rootID: UUID(), relativePath: newFile.name, url: newURL, modifiedAt: newFile.modifiedAt, byteCount: newFile.byteCount, availability: .local)
        try await index.reconcile(files: [pendingAlias], rootID: pendingAlias.rootID, removeMissing: true)
        try await index.copyTextAfterMove(from: pendingAlias, to: newFile)
        let retainedMatches = try await index.search("Suchbegriff", rootID: targetRoot)
        try expectEqual(retainedMatches.first?.fileID, newFile.id)
        let settings = try await store.load(in: moved.appendingPathComponent("Unterordner"))
        try expectEqual(settings.sort, sort)
    }

    func testScannerIncludesNestedPDFsAndSkipsHiddenFilesAndLinks() throws {
        let child = directory.appendingPathComponent("Unterordner")
        try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
        try makePDF(at: directory.appendingPathComponent("A.PDF"), texts: ["A"])
        try makePDF(at: child.appendingPathComponent("B.pdf"), texts: ["B"])
        try makePDF(at: directory.appendingPathComponent(".hidden.pdf"), texts: ["Hidden"])
        try Data("Text".utf8).write(to: directory.appendingPathComponent("Text.txt"))
        try FileManager.default.createSymbolicLink(at: child.appendingPathComponent("Loop"), withDestinationURL: directory)
        let scan = try FolderScanner.scan(root: directory, id: UUID())
        try expectEqual(Set(scan.files.map(\.relativePath)), ["A.PDF", "Unterordner/B.pdf"])
        try expectEqual(scan.tree.children.count, 1)
        try expectTrue(scan.complete)
        try expectTrue(scan.files.allSatisfy { $0.availability == .local })
    }

    func testPageAwareTextAndOCRDoNotModifyOriginal() throws {
        let pdf = directory.appendingPathComponent("Gemischt.pdf")
        try makePDF(at: pdf, texts: ["Vertrag und Unterlagen", "Rechnung 2026 Betrag 149 Euro"], rasterPages: [1])
        try expectTrue(PDFDocument(url: pdf)!.page(at: 1)!.string?.isEmpty ?? true)
        let before = SHA256.hash(data: try Data(contentsOf: pdf))
        let pages = try PDFTextExtractor.extract(from: pdf)
        try expectEqual(pages.count, 2)
        try expectEqual(pages.map(\.number), [0, 1])
        try expectFalse(pages[0].usedOCR)
        try expectTrue(pages[1].usedOCR)
        try expectTrue(pages[0].text.contains("Vertrag"))
        try expectTrue(pages[1].text.localizedCaseInsensitiveContains("Rechnung"), pages[1].text)
        try expectTrue(pages[1].text.contains("2026"), pages[1].text)
        try expectEqual(SHA256.hash(data: try Data(contentsOf: pdf)), before)
    }

    func testSearchScopesDiacriticsAndInvalidation() async throws {
        let index = try SearchIndex(url: directory.appendingPathComponent("index.sqlite"))
        let root = UUID()
        let a = fakeFile(root, "100%_Änderungen/A.pdf", signature: 1)
        let b = fakeFile(root, "Andere/B.pdf", signature: 2)
        try await index.reconcile(files: [a, b], rootID: root, removeMissing: true)
        try await index.store(pages: [ExtractedPage(number: 0, text: "Müller Rechnungsbetrag"), ExtractedPage(number: 1, text: "Seitenbezogener Vertrag")], for: a)
        try await index.store(pages: [ExtractedPage(number: 0, text: "Müller anderes Projekt")], for: b)
        let scoped = try await index.search("Muller", rootID: root, folderPath: "100%_Änderungen")
        try expectEqual(scoped.map(\.fileID), [a.id])
        let pageHits = try await index.search("Seitenbezogener")
        try expectEqual(pageHits.first?.page, 1)
        let prefix = try await index.search("Rechnungs")
        try expectEqual(prefix.first?.fileID, a.id)
        _ = try await index.search("\" OR * ('") // Input is literal and cannot inject an FTS expression.
        let changed = fakeFile(root, a.relativePath, signature: 3)
        try await index.reconcile(files: [changed, b], rootID: root, removeMissing: true)
        let invalidated = try await index.search("Rechnungs")
        try expectTrue(invalidated.isEmpty)
        try await expectAsyncThrows { try await index.store(pages: [ExtractedPage(number: 0, text: "Stale")], for: a) }
        try await index.reconcile(files: [changed], rootID: root, removeMissing: true)
        let deleted = try await index.search("anderes")
        try expectTrue(deleted.isEmpty)
    }

    func testDownloadPolicyAndFailureCoverage() async throws {
        let index = try SearchIndex(url: directory.appendingPathComponent("index.sqlite"))
        let root = UUID()
        let local = fakeFile(root, "Local.pdf", signature: 1)
        let online = fakeFile(root, "Online.pdf", signature: 2, availability: .onlineOnly)
        try await index.reconcile(files: [local, online], rootID: root, removeMissing: true)
        let automatic = try await index.candidates(from: [local, online], includeOnline: false)
        try expectEqual(automatic.map(\.id), [local.id])
        try await index.markFailed(local, error: "Test failure")
        let coverage = try await index.coverage(for: [local, online])
        try expectEqual(coverage.total, 2); try expectEqual(coverage.failed, 1); try expectEqual(coverage.online, 1)
        let retry = try await index.candidates(from: [local, online], includeOnline: true, retryFailures: true)
        try expectEqual(retry.count, 2)
        try await index.removeRoot(root)
        let cleared = try await index.failures()
        try expectTrue(cleared.isEmpty)
    }

    func testWorkspaceRetainsSeveralFoldersAndSelectedSubfolder() throws {
        let first = directory.appendingPathComponent("Eins")
        let second = directory.appendingPathComponent("Zwei")
        try FileManager.default.createDirectory(at: first, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: second, withIntermediateDirectories: true)
        let storage = WorkspaceStorage(directory: directory.appendingPathComponent("State"))
        var state = WorkspaceState()
        state.folders = [try SavedFolder(url: first), try SavedFolder(url: second)]
        state.selectedFolderID = state.folders[0].id.uuidString + ":Unterordner"
        state.expandedFolderIDs = [state.folders[0].id.uuidString + ":"]
        try storage.save(state)
        var restored = try storage.load()
        try expectEqual(restored.folders.count, 2)
        try expectEqual(restored.selectedFolderID, state.selectedFolderID)
        try expectEqual(try restored.folders[0].resolve().standardizedFileURL, first.standardizedFileURL)
        restored.folders.removeFirst()
        try storage.save(restored)
        try expectEqual(try storage.load().folders.count, 1)
        try expectTrue(FileManager.default.fileExists(atPath: first.path))
    }

    func testDamagedAndPasswordProtectedPDFsFailWithoutChanges() throws {
        let damaged = directory.appendingPathComponent("Damaged.pdf")
        try Data("not a pdf".utf8).write(to: damaged)
        try expectThrows(try PDFTextExtractor.extract(from: damaged))
        let valid = directory.appendingPathComponent("Valid.pdf")
        try makePDF(at: valid, texts: ["Vertraulich"])
        let locked = directory.appendingPathComponent("Locked.pdf")
        let document = PDFDocument(url: valid)!
        try expectTrue(document.write(to: locked, withOptions: [.userPasswordOption: "secret", .ownerPasswordOption: "owner"]))
        try expectThrows(try PDFTextExtractor.extract(from: locked))
    }

    func testLargeFolderScanAndCancellation() async throws {
        let data = Data("%PDF-1.4\n%%EOF\n".utf8)
        for folder in 0..<20 {
            let child = directory.appendingPathComponent("Ordner-\(folder)")
            try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
            for file in 0..<100 { try data.write(to: child.appendingPathComponent("Beleg-\(file).pdf")) }
        }
        let id = UUID()
        let start = Date()
        let scan = try FolderScanner.scan(root: directory, id: id)
        try expectEqual(scan.files.count, 2000)
        try expectEqual(scan.tree.children.count, 20)
        try expectTrue(scan.complete)
        print(String(format: "  2,000 PDF paths scanned in %.2f s without reading PDF contents", Date().timeIntervalSince(start)))
        let index = try SearchIndex(url: directory.appendingPathComponent("index.sqlite"))
        try await index.reconcile(files: scan.files, rootID: id, removeMissing: true)
        let coverage = try await index.coverage(for: scan.files)
        try expectEqual(coverage.total, 2000)
        try expectEqual(coverage.pending, 2000)
        let cancelled = Task.detached { try FolderScanner.scan(root: self.directory, id: id) }
        cancelled.cancel()
        do {
            _ = try await cancelled.value
            throw CheckFailure("Cancelled directory scan continued to completion")
        } catch is CancellationError { }
    }

    func testDocumentDatesAndChronologicalSorting() throws {
        try expectEqual(DocumentDate.fromFilename("21.06.2026 - Rechnung.pdf")?.isoValue, "2026-06-21")
        try expectEqual(DocumentDate.fromFilename("2026-01-02 - Rechnung.pdf")?.displayValue, "02.01.2026")
        try expectEqual(DocumentDate.fromFilename("29.02.2024.pdf")?.isoValue, "2024-02-29")
        for name in ["29.02.2026 - Falsch.pdf", "31.04.2026.pdf", "00.12.2026.pdf", "Datei 21.06.2026.pdf", "21.06.2026Text.pdf", "2026-13-01.pdf"] {
            try expectEqual(DocumentDate.fromFilename(name), nil, name)
        }
        let id = UUID()
        let files = [fakeFile(id, "31.12.2025 - Ende.pdf", signature: 99), fakeFile(id, "01.01.2026 - Anfang.pdf", signature: 1), fakeFile(id, "Ohne Datum.pdf", signature: 100)]
        let newest = files.sorted { DocumentSort.default.ordered($0, before: $1) }
        try expectEqual(newest.map(\.name), ["01.01.2026 - Anfang.pdf", "31.12.2025 - Ende.pdf", "Ohne Datum.pdf"])
        let oldest = DocumentSort(field: .documentDate, direction: .ascending)
        try expectEqual(files.sorted { oldest.ordered($0, before: $1) }.last?.name, "Ohne Datum.pdf")
        let tied = [fakeFile(id, "01.01.2026 - Beleg 10.pdf", signature: 1), fakeFile(id, "01.01.2026 - Beleg 2.pdf", signature: 1)]
        try expectTrue(tied.sorted { DocumentSort.default.ordered($0, before: $1) }[0].name.contains("Beleg 2"))
    }

    func testImportedDatePreservesOriginalAndPDFProperties() async throws {
        let source = directory.appendingPathComponent("21.06.2026 - Rechnung.pdf")
        try makePDF(at: source, texts: ["Rechnung mit Text", "Bildseite"], rasterPages: [1])
        let document = PDFDocument(url: source)!
        let note = PDFAnnotation(bounds: CGRect(x: 60, y: 620, width: 24, height: 24), forType: .text, withProperties: nil)
        note.contents = "Wichtige Anmerkung"; document.page(at: 0)!.addAnnotation(note)
        var attributes = document.documentAttributes ?? [:]
        attributes[PDFDocumentAttribute.titleAttribute] = "Originaltitel"
        attributes[PDFDocumentAttribute.authorAttribute] = "Originalautor"
        attributes[PDFDocumentAttribute.keywordsAttribute] = ["Originalschlagwort"]
        attributes[PDFDocumentAttribute(rawValue: "CustomField")] = "Vorhandener Wert"
        attributes[PDFDocumentAttribute.creationDateAttribute] = Date(timeIntervalSince1970: 1577836800)
        document.documentAttributes = attributes
        try expectTrue(document.write(to: source))
        let sourceData = try Data(contentsOf: source)
        let target = directory.appendingPathComponent("Ziel")
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        let operations = FileOperations()
        let result = try await operations.importPDF(from: source, into: target)
        try expectEqual(result.warning, nil, result.warning ?? "")
        try expectEqual(try Data(contentsOf: source), sourceData)
        try expectEqual(try PDFDateMetadata.read(from: result.url)?.isoValue, "2026-06-21")
        let after = PDFDocument(url: result.url)!
        try expectEqual(after.pageCount, 2)
        try expectTrue(after.page(at: 0)!.string!.contains("Rechnung mit Text"))
        try expectEqual(after.page(at: 0)!.annotations.first?.contents, "Wichtige Anmerkung")
        try expectEqual(after.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String, "Originaltitel")
        try expectEqual(after.documentAttributes?[PDFDocumentAttribute(rawValue: "CustomField")] as? String, "Vorhandener Wert")
        try expectEqual(after.documentAttributes?[PDFDocumentAttribute.creationDateAttribute] as? Date, Date(timeIntervalSince1970: 1577836800))
    }

    func testManualDateKeepsOCRAndHasPriorityOverFilename() async throws {
        let url = directory.appendingPathComponent("21.06.2026 - Rechnung.pdf")
        try makePDF(at: url, texts: ["Bereits erkannter Volltext"])
        let id = UUID(), operations = FileOperations()
        let file = try FileMetadata.file(at: url, rootID: id, relativePath: url.lastPathComponent)
        let index = try SearchIndex(url: directory.appendingPathComponent("index.sqlite"))
        try await index.reconcile(files: [file], rootID: id, removeMissing: true)
        try await index.store(pages: [ExtractedPage(number: 0, text: "Bereits erkannter Volltext")], for: file)
        let date = DocumentDate(isoValue: "2025-04-12")!
        let result = try await operations.setDocumentDate(file, to: date)
        try await index.preserveTextAfterMetadataChange(from: file, to: result.updated)
        try await index.reconcile(files: [result.updated], rootID: id, removeMissing: true)
        let matches = try await index.search("Volltext")
        try expectEqual(matches.first?.fileID, file.id)
        let library = DocumentMetadataLibrary()
        let enriched = try await library.prepare(FolderScanner.scan(root: directory, id: id))
        try expectEqual(enriched.files.first?.documentDate, date)
        try expectEqual(enriched.files.first?.dateSource, .pdf)
        let before = try Data(contentsOf: url)
        let unchanged = try await operations.setDocumentDate(result.updated, to: DocumentDate(isoValue: "2026-06-21")!, onlyIfMissing: true)
        try expectFalse(unchanged.changed)
        try expectEqual(try Data(contentsOf: url), before)
    }

    func testPortableSortingOnFreshComputerWithoutPDFDownloads() async throws {
        let first = directory.appendingPathComponent("Mac-A"), second = directory.appendingPathComponent("Mac-B")
        try FileManager.default.createDirectory(at: first, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: second, withIntermediateDirectories: true)
        let url = first.appendingPathComponent("Rechnung ohne Datum im Namen.pdf")
        try makePDF(at: url, texts: ["Portables Dokumentdatum"])
        let id = UUID(), date = DocumentDate(isoValue: "2026-06-21")!
        let file = try FileMetadata.file(at: url, rootID: id, relativePath: url.lastPathComponent)
        _ = try await FileOperations().setDocumentDate(file, to: date)
        let library = DocumentMetadataLibrary()
        _ = try await library.prepare(FolderScanner.scan(root: first, id: id))
        let sort = DocumentSort(field: .documentDate, direction: .ascending)
        _ = try await library.store.merge(in: first, sort: sort)
        let json = first.appendingPathComponent(FolderPresentationStore.filename)
        try FileManager.default.copyItem(at: json, to: second.appendingPathComponent(FolderPresentationStore.filename))
        // On Mac B only the folder metadata has arrived. There is no PDF body.
        let online = PDFFile(rootID: UUID(), relativePath: file.name, url: second.appendingPathComponent(file.name), modifiedAt: .distantPast, byteCount: 0, availability: .onlineOnly)
        let snapshot = FolderScan(tree: FolderNode(rootID: online.rootID, relativePath: "", url: second), files: [online], warnings: [])
        let fresh = DocumentMetadataLibrary()
        let bootstrapped = try await fresh.prepare(snapshot)
        try expectEqual(bootstrapped.sortPreferences[""], sort)
        try expectEqual(bootstrapped.files[0].documentDate, date)
        try expectEqual(bootstrapped.files[0].dateSource, .portableCache)
        try expectFalse(FileManager.default.fileExists(atPath: online.url.path))
        let empty = FolderScan(tree: snapshot.tree, files: [], warnings: [])
        _ = try await fresh.prepare(empty)
        let retained = try await fresh.store.load(in: second)
        try expectEqual(retained.dates[file.name]?.date, date)
        try FileManager.default.copyItem(at: url, to: online.url)
        let arrived = try await fresh.prepare(FolderScanner.scan(root: second, id: online.rootID))
        try expectEqual(arrived.files.first?.documentDate, date)
        try expectEqual(arrived.files.first?.dateSource, .pdf)
    }

    func testFolderMetadataMergingAndNoObserverWriteLoop() async throws {
        let store = FolderPresentationStore()
        let date = DocumentDate(isoValue: "2026-06-21")!
        let entry = PortableDateEntry(date: date, source: .pdf, fingerprint: "123:456")
        try await store.merge(in: directory, dates: ["A.pdf": entry])
        let url = directory.appendingPathComponent(FolderPresentationStore.filename)
        var object = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
        object["futureExtension"] = ["preserve": true]
        try JSONSerialization.data(withJSONObject: object, options: .sortedKeys).write(to: url)
        let sort = DocumentSort(field: .name, direction: .ascending)
        try await store.merge(in: directory, sort: sort)
        try await store.merge(in: directory, dates: ["B.pdf": entry])
        let merged = try await store.load(in: directory)
        try expectEqual(merged.dates.count, 2); try expectEqual(merged.sort, sort)
        let unknown = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
        try expectEqual((unknown["futureExtension"] as? [String: Bool])?["preserve"], true)
        let before = try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as! Date
        try await store.merge(in: directory, sort: sort, dates: ["B.pdf": entry])
        let after = try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as! Date
        try expectEqual(after, before)
        let originalData = try Data(contentsOf: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: url.path)
        try await expectAsyncThrows { _ = try await store.merge(in: self.directory, sort: .default) }
        try expectEqual(try Data(contentsOf: url), originalData)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
        try Data("{\"unrelated\":true}".utf8).write(to: url)
        let unrelated = try Data(contentsOf: url)
        try await expectAsyncThrows { _ = try await store.merge(in: self.directory, sort: .default) }
        try expectEqual(try Data(contentsOf: url), unrelated)
    }

    func testRenameAndMoveDateIndexKeepsEmbeddedAndReparsesNames() async throws {
        let id = UUID(), library = DocumentMetadataLibrary(), operations = FileOperations()
        let source = directory.appendingPathComponent("21.06.2026 - A.pdf")
        try makePDF(at: source, texts: ["Vorhandener Bestand"])
        let originalBytes = try Data(contentsOf: source)
        _ = try await library.prepare(FolderScanner.scan(root: directory, id: id))
        try expectEqual(try Data(contentsOf: source), originalBytes) // Opening a folder must not rewrite PDFs.
        let renamed = try await operations.renamePDF(source, to: "22.06.2026 - A.pdf")
        var file = try FileMetadata.file(at: renamed, rootID: id, relativePath: renamed.lastPathComponent)
        try await library.relocated(from: source, to: file)
        let indexed = try await library.store.load(in: directory)
        try expectEqual(indexed.dates[source.lastPathComponent], nil)
        try expectEqual(indexed.dates[renamed.lastPathComponent]?.date.isoValue, "2026-06-22")
        let manual = DocumentDate(isoValue: "2024-01-02")!
        file = try await operations.setDocumentDate(file, to: manual).updated
        try await library.record(file)
        let target = try await operations.createFolder(in: directory, name: "Unterordner")
        let moved = try await operations.movePDF(renamed, into: target)
        try await library.relocated(from: renamed, to: FileMetadata.file(at: moved, rootID: id, relativePath: "Unterordner/" + moved.lastPathComponent))
        let targetIndex = try await library.store.load(in: target)
        try expectEqual(targetIndex.dates[moved.lastPathComponent]?.date, manual)
        let oldIndex = try await library.store.load(in: directory)
        try expectEqual(oldIndex.dates[renamed.lastPathComponent], nil)
    }

    func testProtectedPDFDateWritesLeaveBytesUnchanged() async throws {
        let operations = FileOperations(), id = UUID(), date = DocumentDate(isoValue: "2026-06-21")!
        let plain = directory.appendingPathComponent("plain.pdf")
        try makePDF(at: plain, texts: ["Geschützte Dokumente"])
        let encrypted = directory.appendingPathComponent("encrypted.pdf")
        try expectTrue(PDFDocument(url: plain)!.write(to: encrypted, withOptions: [.userPasswordOption: "secret", .ownerPasswordOption: "owner"]))
        let signed = directory.appendingPathComponent("signature.pdf")
        let signedDocument = PDFDocument(url: plain)!
        let field = PDFAnnotation(bounds: CGRect(x: 20, y: 20, width: 120, height: 40), forType: .widget, withProperties: nil)
        field.widgetFieldType = .signature; field.fieldName = "Signature"
        signedDocument.page(at: 0)!.addAnnotation(field)
        try expectTrue(signedDocument.write(to: signed))
        let readOnly = directory.appendingPathComponent("readonly.pdf")
        try FileManager.default.copyItem(at: plain, to: readOnly)
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: readOnly.path)
        for url in [encrypted, signed, readOnly] {
            let before = try Data(contentsOf: url)
            let file = try FileMetadata.file(at: url, rootID: id, relativePath: url.lastPathComponent)
            try await expectAsyncThrows { _ = try await operations.setDocumentDate(file, to: date) }
            try expectEqual(try Data(contentsOf: url), before)
        }
    }

    func testRichPDFMetadataIsPreservedOrWriteIsRejected() async throws {
        let target = directory.appendingPathComponent("Importe")
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        for kind in ["associated", "named", "xmp", "archival"] {
            let url = directory.appendingPathComponent("21.06.2026 - \(kind).pdf")
            let xml = "<invoice><number>4711</number></invoice>"
            let xmp = kind == "archival" ? "<x:xmpmeta xmlns:x='adobe:ns:meta/' xmlns:pdfaid='http://www.aiim.org/pdfa/ns/id/'><pdfaid:part>3</pdfaid:part></x:xmpmeta>" : "<x:xmpmeta xmlns:x='adobe:ns:meta/'><original>Keep me</original></x:xmpmeta>"
            func stream(_ value: String, attributes: String = "") -> String { "<< /Length \(value.utf8.count) \(attributes) >>\nstream\n\(value)\nendstream" }
            let extra: String
            switch kind {
            case "associated": extra = "/AF [7 0 R]"
            case "named": extra = "/Names << /EmbeddedFiles << /Names [(invoice.xml) 7 0 R] >> >>"
            default: extra = "/Metadata 6 0 R"
            }
            let objects = [
                "<< /Type /Catalog /Pages 2 0 R \(extra) >>",
                "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
                "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595 842] /Resources << /Font << /F1 5 0 R >> >> /Contents 4 0 R >>",
                stream("BT /F1 18 Tf 40 700 Td (Invoice 4711) Tj ET"),
                "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",
                stream(xmp, attributes: "/Type /Metadata /Subtype /XML"),
                "<< /Type /Filespec /F (invoice.xml) /UF (invoice.xml) /AFRelationship /Data /EF << /F 8 0 R /UF 8 0 R >> >>",
                stream(xml, attributes: "/Type /EmbeddedFile /Subtype /application#2Fxml")
            ]
            var data = Data("%PDF-1.7\n".utf8), offsets: [Int] = []
            for (index, object) in objects.enumerated() {
                offsets.append(data.count)
                data.append(Data("\(index + 1) 0 obj\n\(object)\nendobj\n".utf8))
            }
            let crossref = data.count
            data.append(Data("xref\n0 \(objects.count + 1)\n0000000000 65535 f \n".utf8))
            for offset in offsets { data.append(Data(String(format: "%010d 00000 n \n", offset).utf8)) }
            data.append(Data("trailer\n<< /Size \(objects.count + 1) /Root 1 0 R >>\nstartxref\n\(crossref)\n%%EOF\n".utf8))
            try data.write(to: url)
            try expectEqual(PDFDocument(url: url)?.pageCount, 1)
            func preserved(_ url: URL) -> Bool {
                guard let document = PDFDocument(url: url), let catalog = document.documentRef?.catalog else { return false }
                if kind == "xmp" || kind == "archival" {
                    var metadata: CGPDFStreamRef?
                    guard CGPDFDictionaryGetStream(catalog, "Metadata", &metadata), let metadata else { return false }
                    var format = CGPDFDataFormat.raw
                    return CGPDFStreamCopyData(metadata, &format) as Data? == Data(xmp.utf8)
                }
                var specs: CGPDFArrayRef?, spec: CGPDFDictionaryRef?
                if kind == "associated" {
                    guard CGPDFDictionaryGetArray(catalog, "AF", &specs), let specs, CGPDFArrayGetDictionary(specs, 0, &spec) else { return false }
                } else {
                    var names: CGPDFDictionaryRef?, embedded: CGPDFDictionaryRef?
                    guard CGPDFDictionaryGetDictionary(catalog, "Names", &names), let names,
                          CGPDFDictionaryGetDictionary(names, "EmbeddedFiles", &embedded), let embedded,
                          CGPDFDictionaryGetArray(embedded, "Names", &specs), let specs,
                          CGPDFArrayGetDictionary(specs, 1, &spec) else { return false }
                }
                var ef: CGPDFDictionaryRef?, attachment: CGPDFStreamRef?
                guard let spec, CGPDFDictionaryGetDictionary(spec, "EF", &ef), let ef,
                      CGPDFDictionaryGetStream(ef, "F", &attachment), let attachment else { return false }
                var format = CGPDFDataFormat.raw
                return CGPDFStreamCopyData(attachment, &format) as Data? == Data(xml.utf8)
            }
            try expectTrue(preserved(url), "Invalid \(kind) fixture")
            let imported = try await FileOperations().importPDF(from: url, into: target)
            try expectEqual(try Data(contentsOf: url), data)
            if imported.warning == nil {
                try expectTrue(kind != "archival", "PDF/A must not be rewritten")
                try expectTrue(preserved(imported.url), "Lost \(kind) PDF metadata")
                try expectEqual(try PDFDateMetadata.read(from: imported.url)?.isoValue, "2026-06-21")
            } else {
                try expectEqual(try Data(contentsOf: imported.url), data, "Rejected PDF must be copied intact")
                try expectEqual(try PDFDateMetadata.read(from: imported.url), nil)
            }
        }
    }

    private func fakeFile(_ root: UUID, _ path: String, signature: Int, availability: Availability = .local) -> PDFFile {
        PDFFile(rootID: root, relativePath: path, url: directory.appendingPathComponent(path), modifiedAt: Date(timeIntervalSince1970: Double(signature)), byteCount: 100, availability: availability)
    }

    private func makePDF(at url: URL, texts: [String], rasterPages: Set<Int> = []) throws {
        var bounds = CGRect(x: 0, y: 0, width: 595, height: 842)
        guard let consumer = CGDataConsumer(url: url as CFURL), let pdf = CGContext(consumer: consumer, mediaBox: &bounds, nil) else { throw AblageError.unreadablePDF }
        for (index, text) in texts.enumerated() {
            pdf.beginPDFPage(nil)
            if rasterPages.contains(index) {
                let bitmap = CGContext(data: nil, width: 1190, height: 1684, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
                bitmap.setFillColor(CGColor(gray: 1, alpha: 1)); bitmap.fill(CGRect(x: 0, y: 0, width: 1190, height: 1684))
                draw(text, into: bitmap, size: 38, at: CGPoint(x: 80, y: 1400))
                pdf.draw(bitmap.makeImage()!, in: bounds)
            } else { draw(text, into: pdf, size: 19, at: CGPoint(x: 40, y: 700)) }
            pdf.endPDFPage()
        }
        pdf.closePDF()
    }
    private func draw(_ text: String, into context: CGContext, size: CGFloat, at point: CGPoint) {
        context.textPosition = point
        let font = CTFontCreateWithName("Helvetica" as CFString, size, nil)
        let attributed = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: CGColor(gray: 0, alpha: 1)])
        CTLineDraw(CTLineCreateWithAttributedString(attributed), context)
    }
}


private struct CheckFailure: Error, CustomStringConvertible {
    let description: String
    init(_ message: String) { description = message }
}
private func expectEqual<T: Equatable>(_ lhs: @autoclosure () throws -> T, _ rhs: @autoclosure () throws -> T, _ message: String = "") throws {
    let a = try lhs(), b = try rhs()
    guard a == b else { throw CheckFailure("Expected \(a) == \(b). \(message)") }
}
private func expectTrue(_ value: @autoclosure () throws -> Bool, _ message: String = "") throws {
    guard try value() else { throw CheckFailure("Expected true. " + message) }
}
private func expectFalse(_ value: @autoclosure () throws -> Bool, _ message: String = "") throws {
    guard try !value() else { throw CheckFailure("Expected false. " + message) }
}
private func expectThrows<T>(_ value: @autoclosure () throws -> T) throws {
    do { _ = try value() } catch { return }
    throw CheckFailure("Expected an error")
}
private func expectAsyncThrows(_ operation: () async throws -> Void) async throws {
    do { try await operation() } catch { return }
    throw CheckFailure("Expected an asynchronous error")
}

@main
struct CheckRunner {
    static func main() async {
        setvbuf(stdout, nil, _IONBF, 0)
        let suite = CoreChecks()
        let checks: [(String, () async throws -> Void)] = [
            ("Private GitHub updates, authentication and invalid releases", GitHubUpdateChecks.run),
            ("Copies preserve originals and handle collisions", suite.testCopyNeverOverwritesAndLeavesSourceUnchanged),
            ("Create, rename and move without overwriting", suite.testFolderRenameAndMovePreserveBothFilesOnConflict),
            ("Path traversal and symlink containment", suite.testContainmentRejectsTraversalAndSymlinkEscapes),
            ("Folder moves preserve trees, dates and existing OCR text", suite.testFolderMovesPreserveTreeDatesAndSearchWithoutOverwriting),
            ("Recursive PDF discovery without symlink loops", suite.testScannerIncludesNestedPDFsAndSkipsHiddenFilesAndLinks),
            ("Real OCR, page mapping and original integrity", suite.testPageAwareTextAndOCRDoNotModifyOriginal),
            ("Full-text search, scopes and stale-index invalidation", suite.testSearchScopesDiacriticsAndInvalidation),
            ("Download policy and error coverage", suite.testDownloadPolicyAndFailureCoverage),
            ("Persistent multi-folder workspace", suite.testWorkspaceRetainsSeveralFoldersAndSelectedSubfolder),
            ("Corrupt and password-protected PDFs", suite.testDamagedAndPasswordProtectedPDFsFailWithoutChanges),
            ("Large metadata-only scan and cancellation", suite.testLargeFolderScanAndCancellation),
            ("Valid document dates and chronological sorting", suite.testDocumentDatesAndChronologicalSorting),
            ("Import embeds date and preserves original PDF properties", suite.testImportedDatePreservesOriginalAndPDFProperties),
            ("Manual dates take priority and preserve full-text index", suite.testManualDateKeepsOCRAndHasPriorityOverFilename),
            ("Fresh-computer sorting without PDF downloads", suite.testPortableSortingOnFreshComputerWithoutPDFDownloads),
            ("Folder metadata merges, readonly handling and stable writes", suite.testFolderMetadataMergingAndNoObserverWriteLoop),
            ("Rename and move update the portable date list", suite.testRenameAndMoveDateIndexKeepsEmbeddedAndReparsesNames),
            ("Protected PDF date writes preserve original bytes", suite.testProtectedPDFDateWritesLeaveBytesUnchanged),
            ("Embedded XML, associated files, XMP and PDF/A remain intact", suite.testRichPDFMetadataIsPreservedOrWriteIsRejected)
        ]
        var failures = 0
        for (name, check) in checks {
            do {
                try suite.setUpWithError()
                try await check()
                try suite.tearDownWithError()
                print("PASS: " + name)
            } catch {
                failures += 1
                print("FAIL: \(name): \(error)")
                try? suite.tearDownWithError()
            }
        }
        print("\(checks.count - failures)/\(checks.count) checks passed")
        if failures > 0 { exit(1) }
    }
}
