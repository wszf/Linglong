import SwiftUI
import AppKit
import UniformTypeIdentifiers
import Domain

/// Subclass of NSTableView that forwards Return/Enter and Backspace/Cmd+Up for keyboard navigation.
final class ArchiveEntryNSTableView: NSTableView {
    var onActivateSelection: (() -> Void)?
    var onNavigateUp: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        let keyCode = event.keyCode
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)

        // Return (36) or Enter (76) -> enter selected folder
        if keyCode == 36 || keyCode == 76 {
            onActivateSelection?()
            return
        }
        // Backspace (51) or Cmd+Up (126) -> navigate to parent folder
        if keyCode == 51 || (keyCode == 126 && modifiers.contains(.command)) {
            onNavigateUp?()
            return
        }
        super.keyDown(with: event)
    }
}

/// AppKit view-based NSTableView for multi-column, multi-select, high-performance archive listing.
struct EntryTableView: NSViewRepresentable {
    let entries: [ArchiveEntry]
    @Binding var selectedPaths: Set<String>
    @Binding var sortKey: EntrySortKey
    @Binding var sortAscending: Bool
    let onActivateEntry: (ArchiveEntry) -> Void
    let onNavigateUp: () -> Void

    private static let nameColID = NSUserInterfaceItemIdentifier("name")
    private static let sizeColID = NSUserInterfaceItemIdentifier("size")
    private static let packedColID = NSUserInterfaceItemIdentifier("packedSize")
    private static let modifiedColID = NSUserInterfaceItemIdentifier("modified")

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder

        let tableView = ArchiveEntryNSTableView()
        tableView.usesAlternatingRowBackgroundColors = true
        tableView.allowsMultipleSelection = true
        tableView.allowsEmptySelection = true
        tableView.allowsColumnReordering = true
        tableView.allowsColumnResizing = true
        tableView.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        tableView.rowHeight = 24
        tableView.intercellSpacing = NSSize(width: 8, height: 2)

        let nameCol = NSTableColumn(identifier: Self.nameColID)
        nameCol.title = "名称"
        nameCol.width = 300
        nameCol.minWidth = 140
        nameCol.sortDescriptorPrototype = NSSortDescriptor(key: EntrySortKey.name.rawValue, ascending: true)

        let sizeCol = NSTableColumn(identifier: Self.sizeColID)
        sizeCol.title = "原始大小"
        sizeCol.width = 100
        sizeCol.minWidth = 75
        sizeCol.headerCell.alignment = .right
        sizeCol.sortDescriptorPrototype = NSSortDescriptor(key: EntrySortKey.size.rawValue, ascending: true)

        let packedCol = NSTableColumn(identifier: Self.packedColID)
        packedCol.title = "压缩后大小"
        packedCol.width = 105
        packedCol.minWidth = 80
        packedCol.headerCell.alignment = .right
        packedCol.sortDescriptorPrototype = NSSortDescriptor(key: EntrySortKey.packedSize.rawValue, ascending: true)

        let modCol = NSTableColumn(identifier: Self.modifiedColID)
        modCol.title = "修改时间"
        modCol.width = 155
        modCol.minWidth = 120
        modCol.sortDescriptorPrototype = NSSortDescriptor(key: EntrySortKey.modified.rawValue, ascending: true)

        tableView.addTableColumn(nameCol)
        tableView.addTableColumn(sizeCol)
        tableView.addTableColumn(packedCol)
        tableView.addTableColumn(modCol)

        tableView.dataSource = context.coordinator
        tableView.delegate = context.coordinator
        tableView.target = context.coordinator
        tableView.doubleAction = #selector(Coordinator.handleDoubleClick(_:))
        tableView.onActivateSelection = { [weak coordinator = context.coordinator] in
            coordinator?.activateCurrentSelection()
        }
        tableView.onNavigateUp = { [weak coordinator = context.coordinator] in
            coordinator?.parent.onNavigateUp()
        }

        context.coordinator.tableView = tableView
        scrollView.documentView = tableView
        context.coordinator.updateData(entries: entries, selectedPaths: selectedPaths)
        return scrollView
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.updateData(entries: entries, selectedPaths: selectedPaths)
    }

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        var parent: EntryTableView
        weak var tableView: NSTableView?

        private var entries: [ArchiveEntry] = []
        private var isProgrammaticSelection = false

        private let byteFormatter: ByteCountFormatter = {
            let f = ByteCountFormatter()
            f.countStyle = .file
            return f
        }()

        private let dateFormatter: DateFormatter = {
            let f = DateFormatter()
            f.dateFormat = "yyyy-MM-dd HH:mm"
            return f
        }()

        init(parent: EntryTableView) {
            self.parent = parent
        }

        func updateData(entries newEntries: [ArchiveEntry], selectedPaths: Set<String>) {
            guard let tableView else { return }
            let dataChanged = (newEntries != entries)
            if dataChanged {
                self.entries = newEntries
                isProgrammaticSelection = true
                tableView.reloadData()
                isProgrammaticSelection = false
            }

            // Sync selection from SwiftUI binding
            var targetIndexes = IndexSet()
            for (idx, entry) in entries.enumerated() where selectedPaths.contains(entry.path) {
                targetIndexes.insert(idx)
            }
            if tableView.selectedRowIndexes != targetIndexes {
                isProgrammaticSelection = true
                tableView.selectRowIndexes(targetIndexes, byExtendingSelection: false)
                isProgrammaticSelection = false
            }
        }

        @objc func handleDoubleClick(_ sender: Any?) {
            activateCurrentSelection()
        }

        func activateCurrentSelection() {
            guard let tableView else { return }
            let row = tableView.clickedRow >= 0 ? tableView.clickedRow : tableView.selectedRow
            guard row >= 0, row < entries.count else { return }
            parent.onActivateEntry(entries[row])
        }

        func numberOfRows(in tableView: NSTableView) -> Int {
            entries.count
        }

        func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
            guard let first = tableView.sortDescriptors.first,
                  let keyStr = first.key,
                  let key = EntrySortKey(rawValue: keyStr) else { return }
            parent.sortKey = key
            parent.sortAscending = first.ascending
        }

        func tableViewSelectionDidChange(_ notification: Notification) {
            guard !isProgrammaticSelection, let tableView else { return }
            let paths = Set(tableView.selectedRowIndexes.compactMap { idx -> String? in
                guard idx >= 0, idx < entries.count else { return nil }
                return entries[idx].path
            })
            if parent.selectedPaths != paths {
                parent.selectedPaths = paths
            }
        }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard row >= 0, row < entries.count, let colID = tableColumn?.identifier else { return nil }
            let entry = entries[row]

            switch colID {
            case EntryTableView.nameColID:
                return makeNameCell(tableView: tableView, entry: entry)
            case EntryTableView.sizeColID:
                let text = entry.isDirectory ? "—" : byteFormatter.string(fromByteCount: Int64(min(entry.uncompressedSize, UInt64(Int64.max))))
                return makeTextCell(tableView: tableView, identifier: "SizeCell", text: text, alignment: .right, secondary: entry.isDirectory)
            case EntryTableView.packedColID:
                let text: String
                let isDash: Bool
                if entry.isDirectory {
                    text = "—"
                    isDash = true
                } else if let packed = entry.packedSize {
                    text = byteFormatter.string(fromByteCount: Int64(min(packed, UInt64(Int64.max))))
                    isDash = false
                } else {
                    // Solid 7z / RAR5 subsequent entries have nil packedSize -> display "—" instead of "0 B"
                    text = "—"
                    isDash = true
                }
                return makeTextCell(tableView: tableView, identifier: "PackedCell", text: text, alignment: .right, secondary: isDash)
            case EntryTableView.modifiedColID:
                let text = entry.modified.map { dateFormatter.string(from: $0) } ?? "—"
                return makeTextCell(tableView: tableView, identifier: "ModifiedCell", text: text, alignment: .left, secondary: entry.modified == nil)
            default:
                return nil
            }
        }

        private func makeNameCell(tableView: NSTableView, entry: ArchiveEntry) -> NSView {
            let id = NSUserInterfaceItemIdentifier("NameCell")
            let cell: NameCellView
            if let existing = tableView.makeView(withIdentifier: id, owner: self) as? NameCellView {
                cell = existing
            } else {
                cell = NameCellView()
                cell.identifier = id
            }
            cell.configure(entry: entry)
            return cell
        }

        private func makeTextCell(
            tableView: NSTableView,
            identifier: String,
            text: String,
            alignment: NSTextAlignment,
            secondary: Bool
        ) -> NSView {
            let id = NSUserInterfaceItemIdentifier(identifier)
            let cell: NSTableCellView
            if let existing = tableView.makeView(withIdentifier: id, owner: self) as? NSTableCellView {
                cell = existing
            } else {
                cell = NSTableCellView()
                cell.identifier = id
                let tf = NSTextField(labelWithString: "")
                tf.translatesAutoresizingMaskIntoConstraints = false
                tf.lineBreakMode = .byTruncatingTail
                tf.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
                cell.addSubview(tf)
                cell.textField = tf
                NSLayoutConstraint.activate([
                    tf.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4),
                    tf.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
                    tf.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                ])
            }
            cell.textField?.stringValue = text
            cell.textField?.alignment = alignment
            cell.textField?.textColor = secondary ? .secondaryLabelColor : .labelColor
            return cell
        }
    }
}

private final class NameCellView: NSTableCellView {
    private let iconImageView = NSImageView()
    private let lockImageView = NSImageView()
    private let titleField = NSTextField(labelWithString: "")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        iconImageView.translatesAutoresizingMaskIntoConstraints = false
        iconImageView.imageScaling = .scaleProportionallyDown

        titleField.translatesAutoresizingMaskIntoConstraints = false
        titleField.lineBreakMode = .byTruncatingMiddle

        lockImageView.translatesAutoresizingMaskIntoConstraints = false
        lockImageView.image = NSImage(systemSymbolName: "lock.fill", accessibilityDescription: "已加密")
        lockImageView.contentTintColor = .systemOrange
        lockImageView.imageScaling = .scaleProportionallyDown

        addSubview(iconImageView)
        addSubview(titleField)
        addSubview(lockImageView)
        self.imageView = iconImageView
        self.textField = titleField

        NSLayoutConstraint.activate([
            iconImageView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            iconImageView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconImageView.widthAnchor.constraint(equalToConstant: 16),
            iconImageView.heightAnchor.constraint(equalToConstant: 16),

            titleField.leadingAnchor.constraint(equalTo: iconImageView.trailingAnchor, constant: 6),
            titleField.centerYAnchor.constraint(equalTo: centerYAnchor),
            titleField.trailingAnchor.constraint(lessThanOrEqualTo: lockImageView.leadingAnchor, constant: -6),

            lockImageView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            lockImageView.centerYAnchor.constraint(equalTo: centerYAnchor),
            lockImageView.widthAnchor.constraint(equalToConstant: 12),
            lockImageView.heightAnchor.constraint(equalToConstant: 12),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(entry: ArchiveEntry) {
        titleField.stringValue = entry.name
        lockImageView.isHidden = !entry.encrypted

        if entry.isDirectory {
            iconImageView.image = NSWorkspace.shared.icon(for: .folder)
        } else if entry.isSymbolicLink {
            iconImageView.image = NSImage(systemSymbolName: "link", accessibilityDescription: "符号链接")
        } else {
            let ext = (entry.name as NSString).pathExtension
            if !ext.isEmpty, let utType = UTType(filenameExtension: ext) {
                iconImageView.image = NSWorkspace.shared.icon(for: utType)
            } else {
                iconImageView.image = NSWorkspace.shared.icon(for: .data)
            }
        }
    }
}
