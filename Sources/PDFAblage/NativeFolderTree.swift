import AppKit
import SwiftUI
import PDFAblageCore

let sidebarDropTypes = [internalFolderType, internalDocumentType, NSPasteboard.PasteboardType.fileURL.rawValue]

// One native outline owns both the drag source and every folder destination.
// Its drop target is an item, independent of nested SwiftUI hit-test regions.
struct NativeFolderTree: NSViewRepresentable {
    @EnvironmentObject private var model: AppModel

    func makeCoordinator() -> Coordinator { Coordinator(model: model) }
    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.autohidesScrollers = true
        let outline = NSOutlineView()
        outline.identifier = NSUserInterfaceItemIdentifier("folder-tree")
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("folder"))
        column.resizingMask = .autoresizingMask
        outline.addTableColumn(column)
        outline.outlineTableColumn = column
        outline.headerView = nil
        outline.rowHeight = 33
        outline.intercellSpacing = NSSize(width: 0, height: 2)
        outline.indentationPerLevel = 13
        outline.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        outline.autoresizesOutlineColumn = false
        outline.style = .sourceList
        outline.backgroundColor = .clear
        outline.allowsMultipleSelection = false
        outline.allowsEmptySelection = true
        outline.registerForDraggedTypes(sidebarDropTypes.map { NSPasteboard.PasteboardType($0) })
        outline.setDraggingSourceOperationMask(.move, forLocal: true)
        outline.setDraggingSourceOperationMask([], forLocal: false)
        outline.draggingDestinationFeedbackStyle = .sourceList
        outline.dataSource = context.coordinator
        outline.delegate = context.coordinator
        let menu = NSMenu()
        menu.delegate = context.coordinator
        outline.menu = menu
        scroll.documentView = outline
        context.coordinator.outline = outline
        context.coordinator.update()
        return scroll
    }
    func updateNSView(_ view: NSScrollView, context: Context) { context.coordinator.update() }

    final class Entry: NSObject {
        let id: String
        var node: FolderNode?
        var name = ""
        var path = ""
        var issue: String?
        var children: [Entry] = []
        init(id: String) { self.id = id }
    }
    private struct RootSnapshot: Equatable {
        let id: UUID
        let name: String
        let path: String
        let issue: String?
        let tree: FolderNode?
    }

    @MainActor
    final class Coordinator: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate, NSMenuDelegate {
        let model: AppModel
        weak var outline: NSOutlineView?
        private var roots: [Entry] = []
        private var entries: [String: Entry] = [:]
        private var snapshot: [RootSnapshot] = []
        private var updating = false
        private var menuEntry: Entry?
        init(model: AppModel) { self.model = model }

        func update() {
            guard let outline else { return }
            updating = true
            defer { updating = false }
            let next = model.roots.map { RootSnapshot(id: $0.id, name: $0.saved.name, path: $0.url?.path ?? $0.saved.lastKnownPath, issue: $0.issue, tree: model.scans[$0.id]?.tree) }
            if next != snapshot {
                var retained: [String: Entry] = [:]
                func entry(_ node: FolderNode) -> Entry {
                    let value = entries[node.id] ?? Entry(id: node.id)
                    value.node = node; value.name = node.name; value.path = node.url.path; value.issue = nil
                    value.children = node.children.map(entry)
                    retained[value.id] = value
                    return value
                }
                roots = next.map { root in
                    if let node = root.tree { return entry(node) }
                    let id = root.id.uuidString + ":"
                    let value = entries[id] ?? Entry(id: id)
                    value.node = nil; value.name = root.name; value.path = root.path; value.issue = root.issue; value.children = []
                    retained[id] = value
                    return value
                }
                entries = retained; snapshot = next
                outline.reloadData()
            }
            func expand(_ value: Entry) {
                let desired = model.expandedIDs.contains(value.id)
                if desired != outline.isItemExpanded(value) {
                    if desired { outline.expandItem(value) } else { outline.collapseItem(value) }
                }
                value.children.forEach(expand)
            }
            roots.forEach(expand)
            let row = model.selectedFolderID.flatMap { entries[$0] }.map { outline.row(forItem: $0) } ?? -1
            if row != outline.selectedRow {
                if row >= 0 { outline.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false); outline.scrollRowToVisible(row) }
                else { outline.deselectAll(nil) }
            }
        }

        func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int { (item as? Entry)?.children.count ?? roots.count }
        func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any { ((item as? Entry)?.children ?? roots)[index] }
        func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool { !((item as? Entry)?.children.isEmpty ?? true) }
        func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
            guard let entry = item as? Entry else { return nil }
            let id = NSUserInterfaceItemIdentifier("folder-cell")
            let cell = outlineView.makeView(withIdentifier: id, owner: self) as? FolderCell ?? FolderCell()
            cell.identifier = id
            cell.configure(entry)
            return cell
        }
        func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool { (item as? Entry)?.node != nil }
        func outlineViewSelectionDidChange(_ notification: Notification) {
            guard !updating, let outline, let entry = outline.item(atRow: outline.selectedRow) as? Entry, entry.node != nil else { return }
            model.selectedFolderID = entry.id
        }
        func outlineViewItemDidExpand(_ notification: Notification) {
            guard !updating, let entry = notification.userInfo?["NSObject"] as? Entry else { return }
            model.expandedIDs.insert(entry.id)
        }
        func outlineViewItemDidCollapse(_ notification: Notification) {
            guard !updating, let entry = notification.userInfo?["NSObject"] as? Entry else { return }
            model.expandedIDs.remove(entry.id)
        }

        func outlineView(_ outlineView: NSOutlineView, pasteboardWriterForItem item: Any) -> NSPasteboardWriting? {
            guard let node = (item as? Entry)?.node, model.activeOperations == 0, let data = try? JSONEncoder().encode(node.id) else { return nil }
            let writer = NSPasteboardItem()
            writer.setData(data, forType: NSPasteboard.PasteboardType(internalFolderType))
            return writer
        }
        func outlineView(_ outlineView: NSOutlineView, validateDrop info: NSDraggingInfo, proposedItem item: Any?, proposedChildIndex index: Int) -> NSDragOperation {
            let pasteboard = info.draggingPasteboard
            if let data = pasteboard.data(forType: NSPasteboard.PasteboardType(internalFolderType)) {
                guard let target = (item as? Entry)?.node, let source = try? JSONDecoder().decode(String.self, from: data),
                      model.canDropFolder(on: target, sourceID: source) else { return [] }
                outlineView.setDropItem(item, dropChildIndex: NSOutlineViewDropOnItemIndex)
                return .move
            }
            let types = pasteboard.types ?? []
            guard types.contains(.fileURL) || types.contains(NSPasteboard.PasteboardType(internalDocumentType)) else { return [] }
            if let item, (item as? Entry)?.node != nil { outlineView.setDropItem(item, dropChildIndex: NSOutlineViewDropOnItemIndex) }
            return types.contains(NSPasteboard.PasteboardType(internalDocumentType)) ? .move : .copy
        }
        func outlineView(_ outlineView: NSOutlineView, acceptDrop info: NSDraggingInfo, item: Any?, childIndex index: Int) -> Bool {
            let pasteboard = info.draggingPasteboard
            // AppKit materializes NSURL objects from the drag pasteboard with
            // the incoming sandbox grant. Preserve those objects for Finder drops.
            let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
            var providers: [NSItemProvider] = []
            for value in pasteboard.pasteboardItems ?? [] {
                if let type = [internalFolderType, internalDocumentType].first(where: { value.data(forType: NSPasteboard.PasteboardType($0)) != nil }),
                   let data = value.data(forType: NSPasteboard.PasteboardType(type)) {
                    let provider = NSItemProvider()
                    provider.registerDataRepresentation(forTypeIdentifier: type, visibility: .ownProcess) { completion in completion(data, nil); return nil }
                    providers.append(provider)
                } else if let raw = value.string(forType: .fileURL), let incoming = URL(string: raw),
                          let url = urls.first(where: { $0.standardizedFileURL.path == incoming.standardizedFileURL.path }) {
                    providers.append(NSItemProvider(object: url as NSURL))
                }
            }
            return model.acceptSidebarDrop(providers, folder: (item as? Entry)?.node)
        }

        func menuNeedsUpdate(_ menu: NSMenu) {
            menu.removeAllItems()
            guard let outline, let entry = outline.item(atRow: outline.clickedRow >= 0 ? outline.clickedRow : outline.selectedRow) as? Entry else { return }
            menuEntry = entry
            func add(_ title: String, _ action: Selector) { let item = NSMenuItem(title: title, action: action, keyEquivalent: ""); item.target = self; menu.addItem(item) }
            if entry.node != nil { add("Neuer Unterordner …", #selector(newFolder)); add("Im Finder anzeigen", #selector(reveal)) }
            if entry.id.hasSuffix(":") {
                if !menu.items.isEmpty { menu.addItem(.separator()) }
                add("Ordner erneut zuordnen …", #selector(reassign)); add("Erneut laden", #selector(reload)); add("Ordner schließen", #selector(close))
            }
        }
        @objc private func newFolder() { if let node = menuEntry?.node { model.requestNewFolder(in: node) } }
        @objc private func reveal() { if let node = menuEntry?.node { model.reveal(node.url) } }
        @objc private func reassign() { if let id = menuEntry?.id.split(separator: ":").first.flatMap({ UUID(uuidString: String($0)) }) { model.openFolders(replacing: id) } }
        @objc private func close() { if let id = menuEntry?.id.split(separator: ":").first.flatMap({ UUID(uuidString: String($0)) }) { model.closeFolder(id) } }
        @objc private func reload() { model.refresh() }
    }

    final class FolderCell: NSTableCellView {
        private let subtitle = NSTextField(labelWithString: "")
        private var warning = false
        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            let icon = NSImageView(), label = NSTextField(labelWithString: "")
            icon.translatesAutoresizingMaskIntoConstraints = false; label.translatesAutoresizingMaskIntoConstraints = false
            label.lineBreakMode = .byTruncatingTail
            let stack = NSStackView(views: [label, subtitle])
            stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 1
            stack.translatesAutoresizingMaskIntoConstraints = false
            subtitle.font = .systemFont(ofSize: 9); subtitle.textColor = .secondaryLabelColor
            addSubview(icon); addSubview(stack)
            imageView = icon; textField = label
            NSLayoutConstraint.activate([
                icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 3), icon.centerYAnchor.constraint(equalTo: centerYAnchor),
                icon.widthAnchor.constraint(equalToConstant: 16), icon.heightAnchor.constraint(equalToConstant: 16),
                stack.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 8), stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
                stack.centerYAnchor.constraint(equalTo: centerYAnchor)
            ])
        }
        convenience init() { self.init(frame: .zero) }
        required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
        func configure(_ entry: Entry) {
            warning = entry.issue != nil
            textField?.stringValue = entry.name
            textField?.font = .systemFont(ofSize: 12, weight: entry.id.hasSuffix(":") ? .medium : .regular)
            textField?.setAccessibilityIdentifier(entry.id)
            subtitle.stringValue = warning ? "Nicht erreichbar" : ""; subtitle.isHidden = !warning
            imageView?.image = NSImage(systemSymbolName: warning ? "folder.badge.questionmark" : "folder", accessibilityDescription: nil)
            toolTip = entry.issue ?? entry.path
            updateColors()
        }
        override var backgroundStyle: NSView.BackgroundStyle { didSet { updateColors() } }
        private func updateColors() {
            imageView?.contentTintColor = backgroundStyle == .emphasized ? .alternateSelectedControlTextColor : warning ? .systemOrange : .controlAccentColor
        }
    }
}
