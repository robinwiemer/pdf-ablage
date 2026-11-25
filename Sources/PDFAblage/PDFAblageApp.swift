import SwiftUI
import AppKit

@main
struct PDFAblageApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var model = AppModel()
    @StateObject private var appUpdater = AppUpdater()
    var body: some Scene {
        Window("PDF-Ablage", id: "main") {
            ContentView().environmentObject(model).frame(minWidth: 960, minHeight: 620)
                .onAppear {
                    delegate.model = model
                    appUpdater.prepareForRelaunch = { [weak appModel = model] in appModel?.shutdown() }
                    appUpdater.start()
                    if ProcessInfo.processInfo.arguments.contains("--ui-update-settings"),
                       AppModel.argument("--ui-test-storage")?.contains("/.build/qa/") == true {
                        appUpdater.showConnection = true
                    }
                }
                .sheet(isPresented: $appUpdater.showConnection) { GitHubConnectionView(updater: appUpdater) }
        }
        .defaultSize(width: 1250, height: 820)
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Nach Updates suchen …") { appUpdater.checkForUpdates() }
                    .disabled(!appUpdater.canCheckForUpdates)
                Button("GitHub für Updates verbinden …") { appUpdater.showConnection = true }
                    .disabled(!appUpdater.canCheckForUpdates)
                Toggle("Automatisch nach Updates suchen", isOn: Binding(
                    get: { appUpdater.automaticallyChecksForUpdates },
                    set: { appUpdater.setAutomaticChecks($0) }
                ))
                .disabled(!appUpdater.canCheckForUpdates)
                Divider()
            }
            CommandGroup(replacing: .newItem) {
                Button("Ordner öffnen …") { model.openFolders() }.keyboardShortcut("o")
                Button("Neuer Unterordner …") { model.requestNewFolder() }.keyboardShortcut("n", modifiers: [.command, .shift]).disabled(model.selectedFolder == nil)
                Button("Ordner schließen") { if let id = model.selectedFolder?.rootID { model.closeFolder(id) } }
                    .keyboardShortcut("w", modifiers: [.command, .shift]).disabled(model.selectedFolder == nil)
            }
            CommandGroup(after: .pasteboard) {
                Divider()
                Button("PDF umbenennen …") { if let file = model.selectedHit?.file { model.requestRename(file) } }.disabled(model.selectedHit == nil)
                Button("PDF verschieben …") { model.movingFile = model.selectedHit?.file }.keyboardShortcut("m", modifiers: [.command, .shift]).disabled(model.selectedHit == nil)
                Button("Im Finder anzeigen") { if let file = model.selectedHit?.file { model.reveal(file.url) } }.keyboardShortcut("r", modifiers: [.command, .shift]).disabled(model.selectedHit == nil)
            }
            CommandGroup(after: .textEditing) {
                Button("Suchen") { NotificationCenter.default.post(name: .focusPDFSearch, object: nil) }.keyboardShortcut("f")
            }
            CommandGroup(replacing: .printItem) {
                Button("PDF drucken …") { NotificationCenter.default.post(name: .printCurrentPDF, object: nil) }.keyboardShortcut("p").disabled(model.selectedHit == nil)
            }
            CommandMenu("Suchindex") {
                Button("Ordner vollständig indexieren") { model.startIndexing(includeOnline: true) }.disabled(model.selectedFolder == nil)
                Button("Indexierung abbrechen") { model.cancelIndexing() }.disabled(model.indexProgress == nil)
                Divider()
                Button("Ordner aktualisieren") { model.refresh() }.keyboardShortcut("r")
                Button("Fehler und Hinweise anzeigen") { model.showIndexErrors() }
            }
            CommandMenu("Dokumentdatum") {
                Button("Dokumentdatum ändern …") { if let file = model.selectedHit?.file { model.requestDocumentDate(file) } }.disabled(model.selectedHit == nil)
                Button("Dokumentdaten in PDFs speichern …") { model.requestBulkDocumentDates() }.disabled(model.selectedFolder == nil)
            }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var model: AppModel?
    func applicationDidFinishLaunching(_ notification: Notification) {
        if AppModel.argument("--snapshot") != nil { setvbuf(stdout, nil, _IONBF, 0) }
        let diagnosticRun = AppModel.argument("--snapshot") != nil
        NSApp.setActivationPolicy(diagnosticRun ? .accessory : .regular)
        if !diagnosticRun { NSApp.activate(ignoringOtherApps: true) }
        let clicksOnly = ProcessInfo.processInfo.arguments.contains("--ui-click-check")
        let foldersOnly = ProcessInfo.processInfo.arguments.contains("--ui-sidebar-check")
        let datesOnly = ProcessInfo.processInfo.arguments.contains("--ui-dates-check")
        let movesOnly = ProcessInfo.processInfo.arguments.contains("--ui-folder-move-check")
        let hierarchyOnly = ProcessInfo.processInfo.arguments.contains("--ui-hierarchy-check")
        if clicksOnly || foldersOnly || datesOnly || movesOnly || hierarchyOnly || ProcessInfo.processInfo.arguments.contains("--ui-self-check") {
            Task { @MainActor [weak self] in
                do {
                    try await UIIntegrationChecks.wait("app model") { self?.model != nil }
                    guard let model = self?.model else { return }
                    if hierarchyOnly { try await UIIntegrationChecks.checkNativeFolderHierarchy(model: model) }
                    else if movesOnly { try await UIIntegrationChecks.checkFolderMoves(model: model) }
                    else if datesOnly { try await UIIntegrationChecks.checkDocumentDates(model: model) }
                    else if foldersOnly { try await UIIntegrationChecks.checkSidebarFolderDrops(model: model) }
                    else if clicksOnly { try await UIIntegrationChecks.checkDocumentClicks(model: model) }
                    else { try await UIIntegrationChecks.run(model: model) }
                    if let destination = AppModel.argument("--snapshot") {
                        try await Task.sleep(for: .seconds(2))
                        self?.snapshot(to: destination)
                    } else { print("UI_CHECKS_PASSED"); NSApp.terminate(nil) }
                } catch {
                    fputs("UI_CHECKS_FAILED: \(error.localizedDescription)\n", stderr)
                    self?.model?.shutdown()
                    exit(1)
                }
            }
            return
        }
        if let destination = AppModel.argument("--snapshot") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
                self?.snapshot(to: destination)
            }
        }
    }
    @MainActor private func snapshot(to path: String) {
        let path = path == "AUTO" ? FileManager.default.temporaryDirectory.appendingPathComponent("PDF-Ablage-welcome.png").path : path
        let window = NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil })
        let snapshotWindow = ProcessInfo.processInfo.arguments.contains("--ui-update-settings") ? (window?.attachedSheet ?? window) : window
        guard let view = snapshotWindow?.contentView,
              let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
            fputs("UI_SNAPSHOT_FAILED\n", stderr); NSApp.terminate(nil); return
        }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        if let data = bitmap.representation(using: .png, properties: [:]) {
            do { try data.write(to: URL(fileURLWithPath: path)); print("UI_SNAPSHOT_OK \(path)") }
            catch { fputs("\(error)\n", stderr) }
        }
        print("UI_STATE roots=\(model?.roots.count ?? 0) documents=\(model?.hits.count ?? 0) indexed=\(model?.coverage.indexed ?? 0)")
        if let model { print("UI_SORT \(model.selectedSort.field.rawValue) \(model.selectedSort.direction.rawValue)") }
        if ProcessInfo.processInfo.arguments.contains("--ui-update-settings"),
           let sheet = snapshotWindow, let parent = sheet.sheetParent {
            parent.endSheet(sheet)
            sheet.orderOut(nil)
        }
        NSApp.terminate(nil)
    }
    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated {
            if AppModel.argument("--snapshot") != nil { print("UI_TERMINATING roots=\(model?.roots.count ?? 0) indexing=\(model?.indexProgress != nil)") }
            model?.shutdown()
        }
    }
}
