import SwiftUI
import AppKit
import Quartz
import UniformTypeIdentifiers
import Domain
import ArchiveKit

/// Subclass of NSTableView that forwards Return/Enter, Backspace/Cmd+Up, Escape, and Spacebar Quick Look,
/// and participates in the macOS `QLPreviewPanel` responder chain (D11).
final class ArchiveEntryNSTableView: NSTableView {
    var onActivateSelection: (() -> Void)?
    var onNavigateUp: (() -> Void)?
    var onClearSearch: (() -> Bool)?
    var onToggleQuickLook: (() -> Void)?
    weak var quickLookBridge: QuickLookPanelBridge?

    override func keyDown(with event: NSEvent) {
        let keyCode = event.keyCode
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)

        // Spacebar (49) without modifiers -> toggle Quick Look preview (D11)
        if keyCode == 49 && modifiers.isDisjoint(with: [.command, .control, .option]) {
            onToggleQuickLook?()
            return
        }
        // Escape (53) -> clear active search query if searching
        if keyCode == 53, onClearSearch?() == true {
            return
        }
        // Return (36) or Enter (76) -> enter selected folder or open nested archive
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

    // MARK: - QLPreviewPanelController Responder Chain (D11)

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool {
        true
    }

    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = quickLookBridge
        panel.delegate = quickLookBridge
        panel.reloadData()
    }

    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        quickLookBridge?.cleanupCurrentItem()
        panel.dataSource = nil
        panel.delegate = nil
    }
}

private final class PromiseCompletionBox: @unchecked Sendable {
    private let handler: (Error?) -> Void
    init(_ handler: @escaping (Error?) -> Void) {
        self.handler = handler
    }
    func finish(_ error: Error?) {
        handler(error)
    }
}

/// Bridges `NSFilePromiseProviderDelegate` on a background queue cleanly under Swift 6 strict concurrency.
private final class DragOutPromiseDelegate: NSObject, NSFilePromiseProviderDelegate, @unchecked Sendable {
    private let engine: SevenZipEngine
    private let archiveURL: URL
    private let listing: ArchiveListing
    private let getCachedPassword: @Sendable () async -> String?
    private let requestPassword: @Sendable (_ entryPath: String?, _ wasWrong: Bool) async -> String?
    private let onBusyChanged: @Sendable (Bool, String?) -> Void
    private let queue: OperationQueue
    private let resolver = DragOutPathResolver()

    init(
        engine: SevenZipEngine,
        archiveURL: URL,
        listing: ArchiveListing,
        getCachedPassword: @escaping @Sendable () async -> String?,
        requestPassword: @escaping @Sendable (_ entryPath: String?, _ wasWrong: Bool) async -> String?,
        onBusyChanged: @escaping @Sendable (Bool, String?) -> Void
    ) {
        self.engine = engine
        self.archiveURL = archiveURL
        self.listing = listing
        self.getCachedPassword = getCachedPassword
        self.requestPassword = requestPassword
        self.onBusyChanged = onBusyChanged
        let opQueue = OperationQueue()
        opQueue.name = "com.wszf.Linglong.DragOutQueue"
        opQueue.qualityOfService = .userInitiated
        self.queue = opQueue
    }

    func operationQueue(for filePromiseProvider: NSFilePromiseProvider) -> OperationQueue {
        queue
    }

    func filePromiseProvider(_ filePromiseProvider: NSFilePromiseProvider, fileNameForType fileType: String) -> String {
        if let entry = filePromiseProvider.userInfo as? ArchiveEntry {
            return resolver.promisedFileName(for: entry)
        }
        return "extracted_item"
    }

    func filePromiseProvider(
        _ filePromiseProvider: NSFilePromiseProvider,
        writePromiseTo url: URL,
        completionHandler: @escaping (Error?) -> Void
    ) {
        guard let entry = filePromiseProvider.userInfo as? ArchiveEntry else {
            completionHandler(ArchiveError.ioError("无效的拖出条目"))
            return
        }

        let engine = self.engine
        let archiveURL = self.archiveURL
        let listing = self.listing
        let getCachedPassword = self.getCachedPassword
        let requestPassword = self.requestPassword
        let onBusyChanged = self.onBusyChanged

        let completion = PromiseCompletionBox(completionHandler)
        onBusyChanged(true, entry.name)

        Task {
            defer { onBusyChanged(false, nil) }

            var currentPassword = await getCachedPassword()
            var attemptedWrong = false

            while true {
                do {
                    try await engine.extractEntryForPromise(
                        archiveURL: archiveURL,
                        listing: listing,
                        entry: entry,
                        promisedURL: url,
                        password: currentPassword
                    )
                    completion.finish(nil)
                    return
                } catch let error as ArchiveError {
                    switch error {
                    case .passwordRequired(let failedEntry), .wrongPassword(let failedEntry):
                        let isWrong = (currentPassword != nil) || attemptedWrong
                        if let newPassword = await requestPassword(failedEntry ?? entry.path, isWrong) {
                            currentPassword = newPassword
                            attemptedWrong = true
                            continue
                        } else {
                            completion.finish(ArchiveError.cancelled)
                            return
                        }
                    default:
                        completion.finish(error)
                        return
                    }
                } catch {
                    completion.finish(error)
                    return
                }
            }
        }
    }
}

/// AppKit view-based NSTableView for multi-column, multi-select, drag-out archive listing.
struct EntryTableView: NSViewRepresentable {
    let entries: [ArchiveEntry]
    @Binding var selectedPaths: Set<String>
    @Binding var sortKey: EntrySortKey
    @Binding var sortAscending: Bool
    let session: ArchiveSession
    var showRelativePathHint: Bool = false
    let onActivateEntry: (ArchiveEntry) -> Void
    let onNavigateUp: () -> Void
    var onClearSearch: () -> Void = {}
    var onToggleQuickLook: () -> Void = {}

    fileprivate static let nameColID = NSUserInterfaceItemIdentifier("name")
    private static let sizeColID = NSUserInterfaceItemIdentifier("size")
    private static let packedColID = NSUserInterfaceItemIdentifier("packedSize")
    private static let modifiedColID = NSUserInterfaceItemIdentifier("modified")

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = AutoFittingTableScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = true
        scrollView.backgroundColor = LinglongNSColors.windowBackground

        let tableView = ArchiveEntryNSTableView()
        tableView.style = .plain
        tableView.backgroundColor = LinglongNSColors.windowBackground
        tableView.usesAlternatingRowBackgroundColors = false
        tableView.allowsMultipleSelection = true
        tableView.allowsEmptySelection = true
        tableView.allowsColumnReordering = true
        tableView.allowsColumnResizing = true
        tableView.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        tableView.rowHeight = 34
        tableView.intercellSpacing = NSSize(width: 8, height: 0)
        // Enable drag-out copy to Finder / external apps
        tableView.setDraggingSourceOperationMask(.copy, forLocal: false)

        let nameCol = NSTableColumn(identifier: Self.nameColID)
        nameCol.title = "名称"
        nameCol.width = 260
        nameCol.minWidth = 140
        nameCol.resizingMask = [.autoresizingMask, .userResizingMask]
        nameCol.sortDescriptorPrototype = NSSortDescriptor(key: EntrySortKey.name.rawValue, ascending: true)

        let sizeCol = NSTableColumn(identifier: Self.sizeColID)
        sizeCol.title = "原始大小"
        sizeCol.width = 88
        sizeCol.minWidth = 76
        sizeCol.resizingMask = .userResizingMask
        sizeCol.headerCell.alignment = .right
        sizeCol.sortDescriptorPrototype = NSSortDescriptor(key: EntrySortKey.size.rawValue, ascending: true)

        let packedCol = NSTableColumn(identifier: Self.packedColID)
        packedCol.title = "压缩后大小"
        packedCol.width = 96
        packedCol.minWidth = 84
        packedCol.resizingMask = .userResizingMask
        packedCol.headerCell.alignment = .right
        packedCol.sortDescriptorPrototype = NSSortDescriptor(key: EntrySortKey.packedSize.rawValue, ascending: true)

        let modCol = NSTableColumn(identifier: Self.modifiedColID)
        modCol.title = "修改时间"
        modCol.width = 150
        modCol.minWidth = 138
        modCol.resizingMask = .userResizingMask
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
        tableView.onClearSearch = { [weak coordinator = context.coordinator] in
            guard let coordinator, coordinator.parent.showRelativePathHint else { return false }
            coordinator.parent.onClearSearch()
            return true
        }
        tableView.quickLookBridge = session.quickLookBridge
        tableView.onToggleQuickLook = { [weak coordinator = context.coordinator] in
            coordinator?.parent.onToggleQuickLook()
        }

        context.coordinator.tableView = tableView
        scrollView.documentView = tableView
        context.coordinator.updateData(entries: entries, selectedPaths: selectedPaths)
        return scrollView
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.updateData(entries: entries, selectedPaths: selectedPaths)
        if let autoScroll = nsView as? AutoFittingTableScrollView {
            autoScroll.fitFlexibleColumnIfNeeded()
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        var parent: EntryTableView
        weak var tableView: NSTableView?

        private var entries: [ArchiveEntry] = []
        private var lastShowRelativePathHint = false
        private var isProgrammaticSelection = false
        private var activePromiseDelegates: [DragOutPromiseDelegate] = []
        private let dragOutResolver = DragOutPathResolver()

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
            let dataChanged = (newEntries != entries) || (parent.showRelativePathHint != lastShowRelativePathHint)
            if dataChanged {
                self.entries = newEntries
                self.lastShowRelativePathHint = parent.showRelativePathHint
                isProgrammaticSelection = true
                tableView.reloadData()
                isProgrammaticSelection = false
            }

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

        func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> (any NSPasteboardWriting)? {
            guard row >= 0, row < entries.count else { return nil }
            let entry = entries[row]
            let session = parent.session
            guard let engine = session.engine,
                  let archiveURL = session.archiveURL,
                  let listing = session.listing else {
                return nil
            }

            let promiseDelegate = DragOutPromiseDelegate(
                engine: engine,
                archiveURL: archiveURL,
                listing: listing,
                getCachedPassword: { @MainActor [weak session] in
                    session?.cachedPassword
                },
                requestPassword: { @MainActor [weak session] entryPath, wasWrong in
                    guard let session, let handler = session.requestPasswordForDragOut else {
                        return nil
                    }
                    let pw = await handler(entryPath, wasWrong)
                    if let pw {
                        session.cachedPassword = pw
                    }
                    return pw
                },
                onBusyChanged: { [weak session] busy, name in
                    Task { @MainActor [weak session] in
                        session?.setDragOutBusy(busy, itemName: name)
                    }
                }
            )
            // Keep delegate alive while drag session / promise executes (bounded ring)
            activePromiseDelegates.append(promiseDelegate)
            if activePromiseDelegates.count > 64 {
                activePromiseDelegates.removeFirst(activePromiseDelegates.count - 64)
            }

            let fileType = dragOutResolver.promisedUTTypeIdentifier(for: entry)
            let provider = NSFilePromiseProvider(fileType: fileType, delegate: promiseDelegate)
            provider.userInfo = entry
            return provider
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

        func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
            let rowView = LinglongTableRowView()
            rowView.horizontalInset = 8
            rowView.verticalInset = 1.5
            rowView.cornerRadius = 7
            rowView.showsBottomHairline = true
            rowView.hairlineInset = 10
            return rowView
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
            cell.configure(entry: entry, showRelativePathHint: parent.showRelativePathHint)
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
                tf.font = .monospacedDigitSystemFont(ofSize: 12.5, weight: .regular)
                cell.addSubview(tf)
                cell.textField = tf
                NSLayoutConstraint.activate([
                    tf.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 6),
                    tf.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -8),
                    tf.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                ])
            }
            cell.textField?.stringValue = text
            cell.textField?.alignment = alignment
            cell.textField?.textColor = secondary ? LinglongNSColors.textTertiary : LinglongNSColors.textPrimary
            return cell
        }
    }
}

private final class NameCellView: NSTableCellView {
    private let iconImageView = NSImageView()
    private let titleField = NSTextField(labelWithString: "")
    private let badgeStack = NSStackView()
    private let nestedBadge = LinglongBadgePill(title: "嵌套")
    private let encryptedBadge = LinglongBadgePill(title: "已加密")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        iconImageView.translatesAutoresizingMaskIntoConstraints = false
        iconImageView.imageScaling = .scaleProportionallyDown

        titleField.translatesAutoresizingMaskIntoConstraints = false
        titleField.lineBreakMode = .byTruncatingMiddle
        titleField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        titleField.setContentHuggingPriority(.defaultHigh, for: .horizontal)

        badgeStack.translatesAutoresizingMaskIntoConstraints = false
        badgeStack.orientation = .horizontal
        badgeStack.spacing = 6
        badgeStack.alignment = .centerY
        badgeStack.addArrangedSubview(nestedBadge)
        badgeStack.addArrangedSubview(encryptedBadge)
        badgeStack.setContentHuggingPriority(.required, for: .horizontal)
        badgeStack.setContentCompressionResistancePriority(.required, for: .horizontal)

        addSubview(iconImageView)
        addSubview(titleField)
        addSubview(badgeStack)
        self.imageView = iconImageView
        self.textField = titleField

        NSLayoutConstraint.activate([
            iconImageView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            iconImageView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconImageView.widthAnchor.constraint(equalToConstant: 20),
            iconImageView.heightAnchor.constraint(equalToConstant: 20),

            titleField.leadingAnchor.constraint(equalTo: iconImageView.trailingAnchor, constant: 9),
            titleField.centerYAnchor.constraint(equalTo: centerYAnchor),

            badgeStack.leadingAnchor.constraint(equalTo: titleField.trailingAnchor, constant: 8),
            badgeStack.centerYAnchor.constraint(equalTo: centerYAnchor),
            badgeStack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -8),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(entry: ArchiveEntry, showRelativePathHint: Bool = false) {
        if showRelativePathHint && !entry.parentPath.isEmpty {
            let attr = NSMutableAttributedString(
                string: entry.name,
                attributes: [
                    .font: NSFont.systemFont(ofSize: 13),
                    .foregroundColor: LinglongNSColors.textPrimary,
                ]
            )
            attr.append(NSAttributedString(
                string: "  (\(entry.parentPath))",
                attributes: [
                    .font: NSFont.systemFont(ofSize: 11),
                    .foregroundColor: LinglongNSColors.textSecondary,
                ]
            ))
            titleField.attributedStringValue = attr
        } else {
            titleField.stringValue = entry.name
            titleField.textColor = LinglongNSColors.textPrimary
            titleField.font = NSFont.systemFont(ofSize: 13)
        }

        let isNested = !entry.isDirectory && NestedArchiveManager.isOpenableNestedArchive(entry: entry)
        nestedBadge.isHidden = !isNested
        encryptedBadge.isHidden = !entry.encrypted

        if entry.isSymbolicLink {
            let linkImage = NSImage(systemSymbolName: "link", accessibilityDescription: "符号链接")
            linkImage?.isTemplate = true
            iconImageView.image = linkImage
            iconImageView.contentTintColor = LinglongNSColors.copper
        } else {
            let iconKind: LinglongIconKind = entry.encrypted && !entry.isDirectory && !isNested
                ? .encrypted
                : LinglongIconKind.forEntry(entry)
            iconImageView.image = LinglongNSIconRenderer.templateImage(for: iconKind, size: 20)
            iconImageView.contentTintColor = (entry.isDirectory || isNested)
                ? LinglongNSColors.copper
                : LinglongNSColors.textSecondary
        }
    }
}

private final class LinglongBadgePill: NSView {
    private let label = NSTextField(labelWithString: "")

    init(title: String) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true

        label.translatesAutoresizingMaskIntoConstraints = false
        label.stringValue = title
        label.font = .systemFont(ofSize: 10, weight: .medium)
        label.textColor = LinglongNSColors.copperDeep
        label.alignment = .center
        addSubview(label)

        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            label.topAnchor.constraint(equalTo: topAnchor, constant: 2),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func draw(_ dirtyRect: NSRect) {
        let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let path = NSBezierPath(roundedRect: rect, xRadius: rect.height / 2, yRadius: rect.height / 2)
        LinglongNSColors.copperWash.setFill()
        path.fill()
        LinglongNSColors.copperBorder.setStroke()
        path.lineWidth = 0.65
        path.stroke()
    }
}

/// Scroll view that fits the flexible `name` column to the visible clip-view width on initial layout
/// and whenever the container width changes, without overriding manual user column resizing.
private final class AutoFittingTableScrollView: NSScrollView {
    private var lastFittedWidth: CGFloat = 0
    private var isFittingColumns = false

    override func layout() {
        super.layout()
        fitFlexibleColumnIfNeeded()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        fitFlexibleColumnIfNeeded()
    }

    func fitFlexibleColumnIfNeeded() {
        guard !isFittingColumns, let tableView = documentView as? NSTableView else { return }
        let availableWidth = contentView.bounds.width
        guard availableWidth > 1, abs(availableWidth - lastFittedWidth) > 0.5 else { return }

        isFittingColumns = true
        defer { isFittingColumns = false }
        lastFittedWidth = availableWidth

        guard let nameCol = tableView.tableColumn(withIdentifier: EntryTableView.nameColID) else {
            tableView.sizeToFit()
            return
        }
        let spacing = tableView.intercellSpacing.width
        let otherColumnsWidth = tableView.tableColumns
            .filter { $0 !== nameCol }
            .reduce(CGFloat(0)) { $0 + $1.width + spacing }
        let targetNameWidth = max(nameCol.minWidth, floor(availableWidth - otherColumnsWidth - spacing))
        if abs(nameCol.width - targetNameWidth) > 0.5 {
            nameCol.width = targetNameWidth
        }
        tableView.tile()
    }
}
