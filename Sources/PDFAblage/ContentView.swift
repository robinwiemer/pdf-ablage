import SwiftUI
import AppKit
import UniformTypeIdentifiers
import PDFAblageCore

struct ContentView: View {
    @EnvironmentObject private var model: AppModel
    @ViewState private var searchPresented = false
    @ViewState private var columnVisibility: NavigationSplitViewVisibility = .all

    var body: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            FolderSidebar()
                .navigationSplitViewColumnWidth(min: 210, ideal: 245, max: 400)
        } content: {
            DocumentColumn()
                .navigationSplitViewColumnWidth(min: 285, ideal: 340, max: 600)
        } detail: {
            PDFPreviewPane().frame(minWidth: 360)
        }
        .navigationSplitViewStyle(.balanced)
        .navigationTitle("PDF-Ablage")
        .searchable(text: $model.query, isPresented: $searchPresented, prompt: "Dateiname oder PDF-Inhalt")
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button { model.openFolders() } label: { Label("Ordner öffnen", systemImage: "folder") }.help("Ordner öffnen (⌘O)")
                Button { model.requestNewFolder() } label: { Label("Neuer Ordner", systemImage: "folder.badge.plus") }
                    .help("Unterordner anlegen (⇧⌘N)").disabled(model.selectedFolder == nil)
            }
        }
        .sheet(item: $model.nameRequest) { request in NameDialog(request: request).environmentObject(model) }
        .sheet(item: $model.movingFile) { file in MoveDialog(file: file).environmentObject(model) }
        .sheet(item: $model.dateRequest) { request in DocumentDateDialog(request: request).environmentObject(model) }
        .sheet(item: $model.bulkDateRequest) { request in BulkDocumentDatesDialog(request: request).environmentObject(model) }
        .alert(item: $model.notice) { notice in Alert(title: Text(notice.title), message: Text(notice.message), dismissButton: .default(Text("OK"))) }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in model.scheduleRefresh() }
        .onReceive(NotificationCenter.default.publisher(for: .focusPDFSearch)) { _ in searchPresented = true }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in model.shutdown() }
    }
}

private struct FolderSidebar: View {
    @EnvironmentObject private var model: AppModel
    @ViewState private var dropTargeted = false
    private let externalTypes = [UTType.fileURL.identifier, internalDocumentType]

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("ORDNER").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
                Spacer()
                if model.isScanning { ProgressView().controlSize(.mini) }
            }.padding(.horizontal, 17).padding(.top, 16).padding(.bottom, 9)
                .onDrop(of: externalTypes, isTargeted: $dropTargeted) { model.acceptSidebarDrop($0) }
            NativeFolderTree().frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            Button { model.openFolders() } label: {
                VStack(spacing: 6) {
                    Label("Ordner öffnen", systemImage: "plus.circle").font(.system(size: 12, weight: .medium))
                    Text("oder in die Ordnerleiste ziehen").font(.system(size: 10)).foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity).padding(.vertical, 15)
            }
            .buttonStyle(.plain)
            .onDrop(of: externalTypes, isTargeted: $dropTargeted) { model.acceptSidebarDrop($0) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(dropTargeted ? Color.accentColor.opacity(0.10) : Color(nsColor: .windowBackgroundColor))
    }
}

private struct DocumentColumn: View {
    @EnvironmentObject private var model: AppModel
    @ViewState private var dropTargeted = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(model.query.isEmpty ? model.selectedFolder?.name ?? "Dokumente" : "Suchergebnisse").font(.headline).lineLimit(1)
                    Text("\(model.hits.count) PDF\(model.hits.count == 1 ? "" : "s")").font(.caption).foregroundStyle(.secondary)
                    Text("\(model.selectedSort.field.label) · \(model.selectedSort.directionLabel)").font(.system(size: 9)).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                if model.isSearching { ProgressView().controlSize(.small) }
                DocumentSortMenu()
            }.padding(.horizontal, 16).frame(height: 60)
            if !model.query.isEmpty {
                Picker("Suchbereich", selection: $model.searchAllFolders) {
                    Text("Dieser Ordner").tag(false)
                    Text("Alle Ordner").tag(true)
                }.pickerStyle(.segmented).padding(.horizontal, 12).padding(.bottom, 10)
            }
            Divider()
            if model.roots.isEmpty {
                ContentUnavailableView {
                    Label("Deine PDFs.\nDeine Ordner.", systemImage: "folder.badge.plus")
                } description: {
                    Text("Öffne einen bestehenden Ordner, um seine PDFs zu lesen und zu organisieren.")
                } actions: {
                    Button("Ordner öffnen …") { model.openFolders() }.buttonStyle(.borderedProminent)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if model.hits.isEmpty {
                ContentUnavailableView {
                    Label(model.query.isEmpty ? "Keine PDFs in diesem Ordner" : "Keine Treffer", systemImage: model.query.isEmpty ? "doc" : "magnifyingglass")
                } description: {
                    Text(model.query.isEmpty ? "Wähle einen Unterordner oder ziehe PDFs hierher, um sie in diesen Ordner zu kopieren." : "Suche auch in allen geöffneten Ordnern oder vervollständige den Suchindex.")
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(selection: $model.selectedDocumentID) {
                    ForEach(model.hits) { hit in
                        DocumentRow(hit: hit)
                            .simultaneousGesture(TapGesture().onEnded { model.selectedDocumentID = hit.id })
                            .onDrag { model.dragProvider(for: hit.file) }
                            .contextMenu {
                                Button("Dokumentdatum ändern …") { model.requestDocumentDate(hit.file) }
                                Button("Umbenennen …") { model.requestRename(hit.file) }
                                Button("Verschieben …") { model.movingFile = hit.file }
                                Divider()
                                Button("Im Finder anzeigen") { model.reveal(hit.file.url) }
                                Button("Mit Standard-App öffnen") { NSWorkspace.shared.open(hit.file.url) }
                            }
                            .tag(hit.id)
                    }
                }.listStyle(.inset).scrollContentBackground(.hidden)
            }
            Spacer(minLength: 0)
            IndexStatusView()
        }
        .background(Color(nsColor: .textBackgroundColor))
        .overlay { if dropTargeted { RoundedRectangle(cornerRadius: 6).stroke(Color.accentColor, lineWidth: 3).padding(3).allowsHitTesting(false) } }
        .onDrop(of: [internalDocumentType, UTType.fileURL.identifier], isTargeted: $dropTargeted) { model.acceptDrop($0, folder: model.selectedFolder) }
    }
}

private struct DocumentRow: View {
    let hit: SearchHit
    @ViewState private var thumbnail: NSImage?
    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 3).fill(.white).shadow(color: .black.opacity(0.12), radius: 2, y: 1)
                if let thumbnail { Image(nsImage: thumbnail).resizable().scaledToFit() }
                else { Image(systemName: "doc.text").font(.system(size: 24, weight: .ultraLight)).foregroundStyle(.gray) }
            }.frame(width: 37, height: 49).padding(.vertical, 3)
            VStack(alignment: .leading, spacing: 5) {
                Text(hit.file.name).font(.system(size: 12, weight: .medium)).lineLimit(2)
                HStack(spacing: 5) {
                    if hit.file.availability == .onlineOnly { Image(systemName: "icloud.and.arrow.down").help("Nur online verfügbar") }
                    Text(hit.file.documentDate?.displayValue ?? "Ohne Dokumentdatum")
                        .help(hit.file.dateSource?.label ?? "Datum über das Kontextmenü ergänzen")
                    Text("·")
                    Text(hit.page.map { "Seite \($0 + 1)" } ?? ByteCountFormatter.string(fromByteCount: hit.file.byteCount, countStyle: .file))
                }.font(.system(size: 10)).foregroundStyle(.secondary)
                if !hit.excerpt.isEmpty { Text(hit.excerpt.replacingOccurrences(of: "\n", with: " ")).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(2) }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .help(hit.file.url.path)
        .task(id: hit.file.fingerprint + hit.file.availability.rawValue) { thumbnail = await ThumbnailCache.shared.image(for: hit.file) }
    }
}

private struct IndexStatusView: View {
    @EnvironmentObject private var model: AppModel
    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            if let issue = model.sortStorageIssue {
                Text("Ordnerdaten nicht vollständig gespeichert").font(.caption).foregroundStyle(.orange)
                Text(issue).font(.caption2).foregroundStyle(.secondary).lineLimit(3).help(issue)
                Button("Erneut im Ordner speichern") { Task { await model.saveSort(model.selectedSort) } }.font(.caption)
            }
            if let progress = model.indexProgress {
                HStack {
                    Label("Suchindex wird erstellt", systemImage: "text.viewfinder").font(.caption.weight(.medium))
                    Spacer()
                    Button { model.cancelIndexing() } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }.buttonStyle(.plain).help("Indexierung abbrechen")
                }
                ProgressView(value: Double(progress.completed), total: Double(max(1, progress.total)))
                Text(progress.file).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                Text("\(progress.completed) / \(progress.total) PDFs" + (progress.pages > 0 ? " · Seite \(progress.page) / \(progress.pages)" : ""))
                    .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
            } else if model.coverage.total > 0 || model.folderWarningCount > 0 {
                HStack(alignment: .top) {
                    Image(systemName: model.coverage.indexed == model.coverage.total ? "checkmark.circle" : "text.magnifyingglass").foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("\(model.coverage.indexed) von \(model.coverage.total) PDFs durchsuchbar").font(.caption)
                        if model.coverage.online > 0 { Text("\(model.coverage.online) PDFs noch online").font(.caption2).foregroundStyle(.secondary) }
                        if model.coverage.failed > 0 || model.folderWarningCount > 0 {
                            Button("\(model.coverage.failed) Fehler · Hinweise anzeigen") { model.showIndexErrors() }.buttonStyle(.link).font(.caption2)
                        }
                    }
                }
                if model.coverage.indexed < model.coverage.total {
                    Button("Ordner vollständig indexieren") { model.startIndexing(includeOnline: true) }
                        .font(.caption).help("Lädt noch benötigte PDFs im Suchbereich herunter und führt die Texterkennung aus.")
                }
            }
            if model.activeOperations > 0 {
                HStack { ProgressView().controlSize(.mini); Text("Dateien werden verarbeitet …").font(.caption2) }
            } else if let message = model.operationMessage {
                Text(message).font(.caption2).foregroundStyle(.secondary).lineLimit(2)
            }
            if !model.query.isEmpty { Text("Inhalte: bis zu 1.000 Dokumenttreffer").font(.system(size: 9)).foregroundStyle(.tertiary) }
        }
        .padding(model.coverage.total > 0 || model.folderWarningCount > 0 || model.indexProgress != nil || model.operationMessage != nil || model.activeOperations > 0 || model.sortStorageIssue != nil ? 13 : 0)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor))
        .overlay(alignment: .top) { Divider() }
    }
}

private struct NameDialog: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let request: NameRequest
    @ViewState private var name: String
    @ViewState private var saving = false
    @FocusState private var focused: Bool
    init(request: NameRequest) { self.request = request; _name = ViewState(initialValue: request.initialName) }
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(request.title).font(.title3.bold())
            TextField("Name", text: $name).textFieldStyle(.roundedBorder).focused($focused)
            if let error = model.editorError { Text(error).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Spacer()
                Button("Abbrechen") { dismiss() }.keyboardShortcut(.cancelAction).disabled(saving)
                Button(saving ? "Wird gespeichert …" : "Speichern") {
                    saving = true
                    Task { if await model.commitName(name, request: request) { dismiss() }; saving = false }
                }.keyboardShortcut(.defaultAction).disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || saving)
            }
        }.padding(24).frame(width: 380).onAppear { focused = true }
    }
}

private struct MoveDialog: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let file: PDFFile
    @ViewState private var destination: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("PDF verschieben").font(.title3.bold())
            Text(file.name).foregroundStyle(.secondary).lineLimit(2)
            List(selection: $destination) {
                ForEach(model.roots) { root in
                    if let tree = model.scans[root.id]?.tree {
                        OutlineGroup([tree], children: \.outlineChildren) { node in Label(node.name, systemImage: "folder").tag(node.id) }
                    }
                }
            }.frame(height: 260).border(Color(nsColor: .separatorColor))
            HStack {
                Spacer()
                Button("Abbrechen") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Verschieben") {
                    if let destination { Task { await model.move(file, to: destination); dismiss() } }
                }.keyboardShortcut(.defaultAction).disabled(destination == nil)
            }
        }.padding(24).frame(width: 430)
    }
}

extension FolderNode {
    var outlineChildren: [FolderNode]? { children.isEmpty ? nil : children }
}
