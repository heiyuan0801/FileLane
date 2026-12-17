import AppKit
import SwiftUI
import UniformTypeIdentifiers
import FileLaneCore

/// Reuses native rows and keeps the model selection stable across reorders.
struct FileTable: NSViewRepresentable {
    let items: [FileItem]
    @Binding var selection: Set<URL>
    let sort: SortKey
    let ascending: Bool
    let differences: [URL: Difference]
    let compact: Bool
    let showParent: Bool
    let focusToken: Int
    let onFocus: () -> Void
    let onOpen: (FileItem) -> Void
    let onSort: (SortKey) -> Void
    let onQuickLook: () -> Void
    let onRename: () -> Void
    let menu: () -> NSMenu
    let onDropFiles: ([URL], Bool) -> Void
    var readOnly = false

    // A narrow split pane always shows the sorted value next to the name.
    var visibleColumns: Set<SortKey> {
        if compact { return [.name, sort == .name ? .size : sort] }
        return [.name, sort.isDate ? sort : .modified, sort == .fileExtension ? .fileExtension : .kind, .size]
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder

        let table = BrowserTable()
        table.style = .inset
        table.rowSizeStyle = .custom
        table.intercellSpacing = NSSize(width: 8, height: 2)
        table.allowsColumnReordering = false
        table.allowsMultipleSelection = true
        table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        table.setAccessibilityLabel(tr("文件列表"))
        if !readOnly { table.registerForDraggedTypes([.fileURL]) }
        table.setDraggingSourceOperationMask([.copy, .move, .generic], forLocal: true)
        table.setDraggingSourceOperationMask(.copy, forLocal: false)

        let columns: [(SortKey, CGFloat, CGFloat)] = [
            (.name, 280, 100), (.modified, 153, 110), (.created, 153, 110), (.accessed, 153, 110),
            (.kind, AppLanguage.active == .english ? 139 : 112, 70), (.fileExtension, 110, 72), (.size, 90, 64)
        ]
        for (key, width, minWidth) in columns {
            let column = NSTableColumn(identifier: .init(key.rawValue))
            column.title = key.title
            column.isHidden = !visibleColumns.contains(key)
            column.minWidth = minWidth
            column.width = width
            column.resizingMask = key == .name ? [.autoresizingMask, .userResizingMask] : .userResizingMask
            column.sortDescriptorPrototype = NSSortDescriptor(key: key.rawValue, ascending: key.defaultAscending)
            if key == .size { column.headerCell.alignment = .right }
            table.addTableColumn(column)
        }

        let coordinator = context.coordinator
        table.dataSource = coordinator
        table.delegate = coordinator
        table.target = coordinator
        table.doubleAction = #selector(Coordinator.openRow(_:))
        scroll.documentView = table
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let table = scroll.documentView as? BrowserTable else { return }
        context.coordinator.apply(self, to: table)
    }

    @MainActor
    final class Coordinator: NSObject, NSTableViewDelegate, NSTableViewDataSource {
        fileprivate var owner: FileTable
        private var updating = false
        private var firstUpdate = true
        private var displayedSelection = Set<URL>()
        private let dateFormatter: DateFormatter = {
            let formatter = DateFormatter()
            formatter.locale = AppLanguage.active.locale
            formatter.dateFormat = AppLanguage.active == .english ? "MM/dd/yyyy HH:mm" : "yyyy-MM-dd HH:mm"
            return formatter
        }()

        init(_ owner: FileTable) {
            self.owner = owner
        }

        func apply(_ value: FileTable, to table: NSTableView) {
            updating = true
            defer {
                updating = false
                firstUpdate = false
            }

            let old = owner
            owner = value
            let itemsChanged = firstUpdate || old.items != value.items
            let heightChanged = firstUpdate || old.showParent != value.showParent
            if heightChanged {
                table.rowHeight = value.showParent ? 46 : 32
            }
            if firstUpdate || old.visibleColumns != value.visibleColumns {
                let visible = value.visibleColumns
                for column in table.tableColumns {
                    guard let key = SortKey(rawValue: column.identifier.rawValue) else { continue }
                    column.isHidden = !visible.contains(key)
                }
                table.sizeToFit()
            }
            let current = table.sortDescriptors.first
            if current?.key != value.sort.rawValue || current?.ascending != value.ascending {
                table.sortDescriptors = [NSSortDescriptor(key: value.sort.rawValue, ascending: value.ascending)]
            }

            let selectionChanged = displayedSelection != value.selection
            let previousRows = table.selectedRowIndexes
            if itemsChanged || heightChanged {
                table.reloadData()
            } else if old.differences != value.differences, !value.items.isEmpty {
                let visible = table.rows(in: table.visibleRect)
                if visible.length > 0 {
                    table.reloadData(forRowIndexes: IndexSet(integersIn: visible.location..<NSMaxRange(visible)),
                                     columnIndexes: [0])
                }
            }
            if itemsChanged || heightChanged || selectionChanged {
                let selected = value.selection
                var indexes = IndexSet()
                if !selected.isEmpty {
                    for (row, item) in value.items.enumerated() where selected.contains(item.url) {
                        indexes.insert(row)
                        if indexes.count == selected.count { break }
                    }
                }
                displayedSelection = selected
                if indexes != table.selectedRowIndexes {
                    table.selectRowIndexes(indexes, byExtendingSelection: false)
                }
                if let first = indexes.first, selectionChanged || previousRows != indexes {
                    table.scrollRowToVisible(first)
                } else if itemsChanged, indexes.isEmpty, !value.items.isEmpty,
                          old.items.first?.url.deletingLastPathComponent() != value.items.first?.url.deletingLastPathComponent() {
                    table.scrollRowToVisible(0)
                }
            }
            if old.focusToken != value.focusToken {
                DispatchQueue.main.async { [weak table] in
                    guard let table, let window = table.window else { return }
                    window.makeFirstResponder(table)
                }
            }
        }

        func numberOfRows(in tableView: NSTableView) -> Int { owner.items.count }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard let id = tableColumn?.identifier, let key = SortKey(rawValue: id.rawValue),
                  owner.items.indices.contains(row) else { return nil }
            let item = owner.items[row]
            let cell = tableView.makeView(withIdentifier: id, owner: nil) as? FileCell ?? FileCell(column: key)
            switch key {
            case .name:
                cell.configure(item, showParent: owner.showParent, difference: owner.differences[item.url])
            case .kind:
                cell.textField?.stringValue = item.kind
            case .size:
                cell.textField?.stringValue = item.size.map(fileBytes) ?? "—"
            case .fileExtension:
                cell.textField?.stringValue = item.fileExtension.isEmpty ? "—" : item.fileExtension
            case .modified, .created, .accessed:
                cell.textField?.stringValue = item.date(for: key).map { dateFormatter.string(from: $0) } ?? "—"
            }
            if key != .name { cell.toolTip = cell.textField?.stringValue }
            return cell
        }

        func tableView(_ tableView: NSTableView, typeSelectStringFor tableColumn: NSTableColumn?, row: Int) -> String? {
            guard owner.items.indices.contains(row) else { return nil }
            return owner.items[row].name
        }

        func tableViewSelectionDidChange(_ notification: Notification) {
            guard !updating, let table = notification.object as? NSTableView else { return }
            let items = owner.items
            displayedSelection = Set(table.selectedRowIndexes.compactMap { items.indices.contains($0) ? items[$0].url : nil })
            owner.selection = displayedSelection
        }

        func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
            guard !updating, let raw = tableView.sortDescriptors.first?.key, let key = SortKey(rawValue: raw) else { return }
            owner.onFocus()
            owner.onSort(key)
        }

        @objc func openRow(_ table: NSTableView) {
            let row = table.clickedRow
            guard owner.items.indices.contains(row) else { return }
            owner.onOpen(owner.items[row])
        }

        func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
            guard !owner.readOnly, owner.items.indices.contains(row) else { return nil }
            return owner.items[row].url as NSURL
        }

        func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int,
                       proposedDropOperation dropOperation: NSTableView.DropOperation) -> NSDragOperation {
            guard info.draggingSource as? NSTableView !== tableView,
                  info.draggingPasteboard.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
            else { return [] }
            tableView.setDropRow(-1, dropOperation: .on)
            return offeredOperation(info)
        }

        private func offeredOperation(_ info: NSDraggingInfo) -> NSDragOperation {
            guard !owner.readOnly else { return [] }
            let allowed = info.draggingSourceOperationMask
            if NSEvent.modifierFlags.contains(.command) {
                if allowed.contains(.move) { return .move }
                return allowed.contains(.generic) ? .generic : []
            }
            return allowed.contains(.copy) ? .copy : []
        }

        func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int,
                       dropOperation: NSTableView.DropOperation) -> Bool {
            let operation = offeredOperation(info)
            guard !operation.isEmpty, let urls = info.draggingPasteboard.readObjects(forClasses: [NSURL.self],
                        options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty else { return false }
            owner.onFocus()
            owner.onDropFiles(urls, operation != .copy)
            return true
        }
    }
}

private final class BrowserTable: NSTableView {
    private var owner: FileTable? { (delegate as? FileTable.Coordinator)?.owner }

    override func mouseDown(with event: NSEvent) {
        owner?.onFocus()
        super.mouseDown(with: event)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        window?.makeFirstResponder(self)
        owner?.onFocus()
        let row = row(at: convert(event.locationInWindow, from: nil))
        if row < 0 {
            deselectAll(nil)
        } else if !selectedRowIndexes.contains(row) {
            selectRowIndexes([row], byExtendingSelection: false)
        }
        return owner?.menu()
    }

    override func keyDown(with event: NSEvent) {
        owner?.onFocus()
        guard let owner, !selectedRowIndexes.isEmpty,
              event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty else {
            return super.keyDown(with: event)
        }
        switch event.keyCode {
        case 49: if !event.isARepeat { owner.onQuickLook() }
        case 36, 76: if !event.isARepeat { owner.onRename() }
        default: super.keyDown(with: event)
        }
    }
}

private final class FileCell: NSTableCellView {
    private let parentPath = NSTextField(labelWithString: "")
    private let marker = NSImageView()

    init(column: SortKey) {
        super.init(frame: .zero)
        identifier = .init(column.rawValue)
        let title = NSTextField(labelWithString: "")
        title.font = column == .name ? .systemFont(ofSize: 13) : .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        title.textColor = column == .name ? .labelColor : .secondaryLabelColor
        title.lineBreakMode = column == .name ? .byTruncatingMiddle : .byTruncatingTail
        title.alignment = column == .size ? .right : .left
        addSubview(title)
        textField = title
        if column == .name {
            let icon = NSImageView()
            icon.imageScaling = .scaleProportionallyUpOrDown
            addSubview(icon)
            imageView = icon
            parentPath.lineBreakMode = .byTruncatingMiddle
            parentPath.font = .systemFont(ofSize: 11)
            parentPath.textColor = .secondaryLabelColor
            addSubview(parentPath)
            addSubview(marker)
        }
    }

    required init?(coder: NSCoder) { nil }

    func configure(_ item: FileItem, showParent: Bool, difference: Difference?) {
        textField?.stringValue = item.name
        parentPath.isHidden = !showParent
        if showParent { parentPath.stringValue = item.url.deletingLastPathComponent().path }
        let ext = item.url.pathExtension
        if item.url.isFileURL && (ext.lowercased() == "app" || item.isSymlink) {
            imageView?.image = NSWorkspace.shared.icon(forFile: item.url.path)
        } else {
            let type: UTType = item.isDirectory ? .folder : UTType(filenameExtension: ext) ?? .data
            imageView?.image = NSWorkspace.shared.icon(for: type)
        }
        switch difference {
        case .onlyHere:
            marker.image = NSImage(systemSymbolName: "plus.circle.fill", accessibilityDescription: tr("仅在此侧"))
            marker.contentTintColor = .systemBlue
        case .different:
            marker.image = NSImage(systemSymbolName: "arrow.left.arrow.right.circle.fill", accessibilityDescription: tr("元数据不同"))
            marker.contentTintColor = .systemOrange
        case .same, nil:
            marker.image = nil
        }
        toolTip = item.url.path
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let center = floor(bounds.midY)
        let left: CGFloat = imageView == nil ? 0 : 30
        let right: CGFloat = marker.image == nil ? 0 : 21
        let width = max(0, bounds.width - left - right)
        imageView?.frame = NSRect(x: 1, y: center - 11, width: 22, height: 22)
        marker.frame = NSRect(x: bounds.width - 17, y: center - 8, width: 16, height: 16)
        let stacked = imageView != nil && !parentPath.isHidden
        let offset: CGFloat = isFlipped ? 1 : -1
        textField?.frame = NSRect(x: left, y: center - 9 - (stacked ? 8 * offset : 0), width: width, height: 18)
        if stacked {
            parentPath.frame = NSRect(x: left, y: center - 7 + 9 * offset, width: width, height: 15)
        }
    }
}
