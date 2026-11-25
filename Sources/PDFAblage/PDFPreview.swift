import SwiftUI
import AppKit
import PDFKit
import UniformTypeIdentifiers
import PDFAblageCore

@MainActor
final class PreviewController: ObservableObject {
    @Published var document: PDFDocument?
    @Published var loading = false
    @Published var error: String?
    @Published var currentPage = 1
    @Published var pageCount = 0
    @Published var locked = false
    weak var pdfView: PDFView?
    private var generation = UUID()

    func load(_ file: PDFFile?) async {
        let token = UUID(); generation = token
        document = nil; error = nil; currentPage = 1; pageCount = 0; locked = false
        guard let file else { loading = false; return }
        loading = true
        let coordinator = NSFileCoordinator()
        let task = Task.detached(priority: .userInitiated) {
            try CoordinatedRead.perform(url: file.url, coordinator: coordinator) { url in
                try Task.checkCancellation()
                return try Data(contentsOf: url)
            }
        }
        do {
            let data = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel(); coordinator.cancel() }
            guard !Task.isCancelled, generation == token else { return }
            guard let pdf = PDFDocument(data: data) else { throw AblageError.unreadablePDF }
            document = pdf; pageCount = pdf.pageCount; locked = pdf.isLocked; loading = false
        } catch {
            guard !Task.isCancelled, generation == token else { return }
            self.error = error.localizedDescription; loading = false
        }
    }

    func unlock(_ password: String) -> Bool {
        guard let document, document.unlock(withPassword: password) else { return false }
        locked = false; pageCount = document.pageCount
        objectWillChange.send()
        return true
    }
    func zoomIn() { pdfView?.zoomIn(nil) }
    func zoomOut() { pdfView?.zoomOut(nil) }
    func fit() { pdfView?.autoScales = true }
    func previous() { pdfView?.goToPreviousPage(nil) }
    func next() { pdfView?.goToNextPage(nil) }
    func printDocument() {
        guard let document else { return }
        document.printOperation(for: NSPrintInfo.shared, scalingMode: .pageScaleToFit, autoRotate: true)?.run()
    }
}

private struct PDFCanvas: NSViewRepresentable {
    @ObservedObject var controller: PreviewController
    let targetPage: Int?
    let query: String

    func makeCoordinator() -> Coordinator { Coordinator(controller: controller) }
    func makeNSView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.displayDirection = .vertical
        view.displaysPageBreaks = true
        view.backgroundColor = .underPageBackgroundColor
        controller.pdfView = view
        context.coordinator.observer = NotificationCenter.default.addObserver(forName: .PDFViewPageChanged, object: view, queue: .main) { [weak view, weak controller] _ in
            Task { @MainActor in
                guard let page = view?.currentPage, let document = view?.document else { return }
                let number = document.index(for: page) + 1
                if controller?.currentPage != number { controller?.currentPage = number }
            }
        }
        return view
    }
    func updateNSView(_ view: PDFView, context: Context) {
        let documentChanged = view.document !== controller.document
        if documentChanged { view.document = controller.document; view.autoScales = true }
        controller.pdfView = view
        let requestKey = "\(targetPage ?? 0):\(query):\(controller.locked)"
        if documentChanged || context.coordinator.requestKey != requestKey {
            context.coordinator.requestKey = requestKey
            if let document = view.document, let page = document.page(at: min(max(0, targetPage ?? 0), max(0, document.pageCount - 1))) {
                view.go(to: page)
                if !query.isEmpty, let text = page.string,
                   let range = text.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]),
                   let selection = page.selection(for: NSRange(range, in: text)) {
                    selection.color = NSColor.systemYellow.withAlphaComponent(0.45)
                    view.highlightedSelections = [selection]
                } else { view.highlightedSelections = [] }
            }
        }
    }
    static func dismantleNSView(_ view: PDFView, coordinator: Coordinator) {
        if let observer = coordinator.observer { NotificationCenter.default.removeObserver(observer) }
        view.document = nil
    }
    final class Coordinator {
        var observer: NSObjectProtocol?
        var requestKey = ""
        init(controller: PreviewController) {}
        deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }
    }
}

struct PDFPreviewPane: View {
    @EnvironmentObject private var model: AppModel
    @StateObject private var controller = PreviewController()
    @ViewState private var password = ""
    @ViewState private var invalidPassword = false
    @ViewState private var dropTargeted = false

    private var file: PDFFile? { model.selectedHit?.file }
    private var loadKey: String { file.map { $0.id + ":" + $0.fingerprint } ?? "empty" }

    var body: some View {
        VStack(spacing: 0) {
            if let file {
                HStack(spacing: 14) {
                    Image(systemName: "doc.richtext").foregroundStyle(.tint)
                    Text(file.name).font(.headline).lineLimit(1).help(file.name)
                    Spacer(minLength: 8)
                    Button { controller.printDocument() } label: { Image(systemName: "printer") }
                        .help("PDF drucken").disabled(controller.document == nil || controller.locked)
                    Menu {
                        Button("Dokumentdatum ändern …") { model.requestDocumentDate(file) }
                        Button("Im Finder anzeigen") { model.reveal(file.url) }
                        Button("Mit Standard-App öffnen") { NSWorkspace.shared.open(file.url) }
                        Divider()
                        Button("Umbenennen …") { model.requestRename(file) }
                        Button("Verschieben …") { model.movingFile = file }
                    } label: { Image(systemName: "ellipsis.circle") }.menuStyle(.borderlessButton).fixedSize()
                }
                .buttonStyle(.borderless).padding(.horizontal, 18).frame(height: 51)
                Divider()
                ZStack {
                    if controller.loading {
                        VStack(spacing: 14) {
                            ProgressView()
                            Text("PDF wird geladen …").font(.headline)
                            Text("Online-Dateien werden von OneDrive bereitgestellt.").font(.caption).foregroundStyle(.secondary)
                            Button("Abbrechen") { model.selectedDocumentID = nil }
                        }.frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else if let error = controller.error {
                        ContentUnavailableView {
                            Label("PDF nicht verfügbar", systemImage: "doc.badge.ellipsis")
                        } description: { Text(error) } actions: {
                            Button("Erneut laden") { Task { await controller.load(file) } }
                            Button("Im Finder anzeigen") { model.reveal(file.url) }
                        }
                    } else if controller.locked {
                        VStack(spacing: 16) {
                            Image(systemName: "lock.doc").font(.system(size: 40)).foregroundStyle(.secondary)
                            Text("Passwortgeschütztes PDF").font(.title3.bold())
                            SecureField("Passwort", text: $password).textFieldStyle(.roundedBorder).frame(width: 240).onSubmit(unlock)
                            if invalidPassword { Text("Das Passwort ist nicht korrekt.").foregroundStyle(.red).font(.caption) }
                            Button("PDF öffnen", action: unlock).buttonStyle(.borderedProminent)
                        }.frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        PDFCanvas(controller: controller, targetPage: model.selectedHit?.page, query: model.query)
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
                Divider()
                HStack(spacing: 12) {
                    Button { controller.previous() } label: { Image(systemName: "chevron.up") }.help("Vorherige Seite").disabled(controller.currentPage <= 1)
                    Text("\(controller.currentPage) / \(controller.pageCount)").font(.caption.monospacedDigit()).frame(minWidth: 55)
                    Button { controller.next() } label: { Image(systemName: "chevron.down") }.help("Nächste Seite").disabled(controller.currentPage >= controller.pageCount)
                    Spacer()
                    Button { controller.zoomOut() } label: { Image(systemName: "minus.magnifyingglass") }.help("Verkleinern")
                    Button { controller.fit() } label: { Image(systemName: "arrow.up.left.and.arrow.down.right") }.help("An Fenster anpassen")
                    Button { controller.zoomIn() } label: { Image(systemName: "plus.magnifyingglass") }.help("Vergrößern")
                }
                .buttonStyle(.borderless).disabled(controller.document == nil || controller.locked)
                .padding(.horizontal, 18).frame(height: 40)
            } else {
                ContentUnavailableView("PDF-Vorschau", systemImage: "doc.text.magnifyingglass", description: Text("Wähle ein PDF aus der Dokumentliste aus."))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .textBackgroundColor))
        .overlay { if dropTargeted { RoundedRectangle(cornerRadius: 8).stroke(Color.accentColor, lineWidth: 3).padding(4).allowsHitTesting(false) } }
        .onDrop(of: [internalDocumentType, UTType.fileURL.identifier], isTargeted: $dropTargeted) { model.acceptDrop($0, folder: model.selectedFolder) }
        .task(id: loadKey) { password = ""; invalidPassword = false; await controller.load(file) }
        .onReceive(NotificationCenter.default.publisher(for: .printCurrentPDF)) { _ in controller.printDocument() }
    }
    private func unlock() { invalidPassword = !controller.unlock(password); if !invalidPassword { password = "" } }
}

actor ThumbnailCache {
    static let shared = ThumbnailCache()
    private let images = NSCache<NSString, NSImage>()
    init() { images.countLimit = 180 }
    func image(for file: PDFFile) -> NSImage? {
        let key = (file.url.path + file.fingerprint) as NSString
        if let image = images.object(forKey: key) { return image }
        guard FileMetadata.availability(at: file.url) == .local, !Task.isCancelled else { return nil }
        let image = try? CoordinatedRead.perform(url: file.url) { url -> NSImage? in
            guard FileMetadata.availability(at: url) == .local, !Task.isCancelled,
                  let document = PDFDocument(url: url), !document.isLocked, let page = document.page(at: 0) else { return nil }
            return page.thumbnail(of: NSSize(width: 88, height: 116), for: .cropBox)
        }
        if let image { images.setObject(image, forKey: key) }
        return image
    }
}

extension Notification.Name {
    static let printCurrentPDF = Notification.Name("PDFAblage.printCurrentPDF")
    static let focusPDFSearch = Notification.Name("PDFAblage.focusSearch")
}
