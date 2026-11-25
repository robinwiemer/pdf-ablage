import SwiftUI
import PDFAblageCore

struct DateEditRequest: Identifiable {
    let id = UUID()
    let file: PDFFile
}
struct BulkDateRequest: Identifiable {
    let id = UUID()
    let folder: FolderNode
}
struct BulkDateProgress {
    var completed: Int
    var total: Int
    var filename: String
}

struct DocumentSortMenu: View {
    @EnvironmentObject private var model: AppModel
    private var field: Binding<DocumentSort.Field> {
        Binding(get: { model.selectedSort.field }, set: { value in
            guard let folder = model.selectedFolder else { return }
            let sort = DocumentSort(field: value, direction: value == .name ? .ascending : .descending)
            Task { await model.saveSort(sort, for: folder) }
        })
    }
    private var direction: Binding<DocumentSort.Direction> {
        Binding(get: { model.selectedSort.direction }, set: { value in
            guard let folder = model.selectedFolder else { return }
            let sort = DocumentSort(field: model.selectedSort.field, direction: value)
            Task { await model.saveSort(sort, for: folder) }
        })
    }
    var body: some View {
        Menu {
            Picker("Sortieren nach", selection: field) {
                ForEach(DocumentSort.Field.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            Divider()
            Picker("Reihenfolge", selection: direction) {
                Text(model.selectedSort.field == .name ? "A–Z" : "Älteste zuerst").tag(DocumentSort.Direction.ascending)
                Text(model.selectedSort.field == .name ? "Z–A" : "Neueste zuerst").tag(DocumentSort.Direction.descending)
            }
            Divider()
            Button("Dokumentdatum ändern …") { if let file = model.selectedHit?.file { model.requestDocumentDate(file) } }.disabled(model.selectedHit == nil)
            Button("Dokumentdaten in PDFs speichern …") { model.requestBulkDocumentDates() }
        } label: { Image(systemName: "arrow.up.arrow.down") }
        .menuStyle(.borderlessButton).fixedSize()
        .help("\(model.selectedSort.field.label) · \(model.selectedSort.directionLabel). Einstellungen gelten für diesen Ordner.")
        .disabled(model.selectedFolder == nil || model.bulkDateProgress != nil)
    }
}

struct DocumentDateDialog: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let request: DateEditRequest
    @ViewState private var date: Date
    @ViewState private var saving = false
    init(request: DateEditRequest) {
        self.request = request
        _date = ViewState(initialValue: request.file.documentDate?.pickerValue ?? DocumentDate(date: Date()).pickerValue)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 17) {
            Text("Dokumentdatum ändern").font(.title3.bold())
            Text(request.file.name).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            DatePicker("Dokumentdatum", selection: $date, displayedComponents: .date)
                .datePickerStyle(.graphical)
                .environment(\.calendar, Calendar(identifier: .gregorian))
                .environment(\.locale, Locale(identifier: "de_DE"))
            Text("Das Datum wird im PDF und in der mitübertragbaren Datumsliste gespeichert.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let error = model.editorError { Text(error).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Spacer()
                Button("Abbrechen") { dismiss() }.keyboardShortcut(.cancelAction).disabled(saving)
                Button(saving ? "Wird gespeichert …" : "Datum speichern") {
                    saving = true
                    Task { if await model.saveDocumentDate(DocumentDate(date: date), for: request.file) { dismiss() }; saving = false }
                }.keyboardShortcut(.defaultAction).disabled(saving)
            }
        }.padding(24).frame(width: 390).interactiveDismissDisabled(saving)
    }
}

struct BulkDocumentDatesDialog: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let request: BulkDateRequest
    @ViewState private var recursive = false
    private var files: [PDFFile] { model.dateCandidates(in: request.folder, recursive: recursive) }
    private var candidates: [PDFFile] { files.filter { $0.documentDate != nil && $0.dateSource == .filename } }
    private var online: Int { candidates.filter { $0.availability != .local }.count }
    private var running: Bool { model.bulkDateProgress != nil }
    var body: some View {
        VStack(alignment: .leading, spacing: 17) {
            Text("Dokumentdaten in PDFs speichern").font(.title3.bold())
            Text(request.folder.url.path).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            if model.bulkDateSummary == nil, !running {
                Toggle("Unterordner einschließen", isOn: $recursive)
                Text("\(candidates.count) PDFs mit erkanntem Datum werden ergänzt.")
                Text("\(files.filter { $0.documentDate == nil }.count) ohne Datum · \(files.filter { $0.dateSource == .pdf || $0.dateSource == .portableCache }.count) bereits gespeichert")
                    .font(.caption).foregroundStyle(.secondary)
                if online > 0 { Label("\(online) PDFs müssen dazu heruntergeladen werden.", systemImage: "icloud.and.arrow.down").font(.caption) }
                Text("Vorhandene Dokumentdaten bleiben erhalten. Geschützte Dateien und PDFs, die sich nicht unverändert ergänzen lassen, werden mit einem Hinweis übersprungen.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if let progress = model.bulkDateProgress {
                ProgressView(value: Double(progress.completed), total: Double(max(1, progress.total)))
                Text(progress.filename).font(.caption).lineLimit(1)
                Text("\(progress.completed) / \(progress.total) PDFs").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            if let summary = model.bulkDateSummary { Text(summary).font(.headline) }
            if !model.bulkDateIssues.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(Array(model.bulkDateIssues.enumerated()), id: \.offset) { item in Text(item.element).font(.caption).textSelection(.enabled) }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.frame(maxHeight: 190)
            }
            HStack {
                Spacer()
                if running {
                    Button("Abbrechen") { model.cancelBulkDocumentDates() }
                } else if model.bulkDateSummary != nil {
                    Button("Fertig") { dismiss() }.keyboardShortcut(.defaultAction)
                } else {
                    Button("Schließen") { dismiss() }.keyboardShortcut(.cancelAction)
                    Button("Dokumentdaten speichern") { model.startBulkDocumentDates(in: request.folder, recursive: recursive) }
                        .keyboardShortcut(.defaultAction).disabled(candidates.isEmpty)
                }
            }
        }.padding(24).frame(width: 480).interactiveDismissDisabled(running)
    }
}
