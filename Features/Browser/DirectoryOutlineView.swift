import SwiftUI
import AppKit
import Domain

/// AppKit view-based NSOutlineView for the archive directory hierarchy.
struct DirectoryOutlineView: NSViewRepresentable {
    let rootTitle: String
    let rootNodes: [ArchiveNode]
    @Binding var selectedDirectoryPath: String

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = true
        scrollView.backgroundColor = LinglongNSColors.sidebarBackground

        let outlineView = NSOutlineView()
        outlineView.headerView = nil
        outlineView.style = .plain
        outlineView.backgroundColor = LinglongNSColors.sidebarBackground
        outlineView.rowHeight = 30
        outlineView.intercellSpacing = NSSize(width: 4, height: 2)
        outlineView.indentationPerLevel = 16
        outlineView.floatsGroupRows = false
        outlineView.allowsMultipleSelection = false
        outlineView.allowsEmptySelection = false

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("folder"))
        column.title = "目录"
        outlineView.addTableColumn(column)
        outlineView.outlineTableColumn = column

        outlineView.dataSource = context.coordinator
        outlineView.delegate = context.coordinator
        context.coordinator.outlineView = outlineView

        scrollView.documentView = outlineView
        context.coordinator.rebuildTree(rootTitle: rootTitle, rootNodes: rootNodes, selectedPath: selectedDirectoryPath)
        return scrollView
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.rebuildIfNeeded(
            rootTitle: rootTitle,
            rootNodes: rootNodes,
            selectedPath: selectedDirectoryPath
        )
    }

    final class FolderItem: NSObject {
        let path: String
        let title: String
        let children: [FolderItem]
        let isRoot: Bool

        init(path: String, title: String, children: [FolderItem], isRoot: Bool = false) {
            self.path = path
            self.title = title
            self.children = children
            self.isRoot = isRoot
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate {
        var parent: DirectoryOutlineView
        weak var outlineView: NSOutlineView?

        private var rootItem: FolderItem?
        private var lastRootTitle: String = ""
        private var lastRootNodes: [ArchiveNode] = []
        private var isProgrammaticSelection = false

        init(parent: DirectoryOutlineView) {
            self.parent = parent
        }

        func rebuildIfNeeded(rootTitle: String, rootNodes: [ArchiveNode], selectedPath: String) {
            if rootTitle != lastRootTitle || rootNodes != lastRootNodes {
                rebuildTree(rootTitle: rootTitle, rootNodes: rootNodes, selectedPath: selectedPath)
            } else {
                syncSelection(selectedPath)
            }
        }

        func rebuildTree(rootTitle: String, rootNodes: [ArchiveNode], selectedPath: String) {
            lastRootTitle = rootTitle
            lastRootNodes = rootNodes

            func convert(_ nodes: [ArchiveNode]) -> [FolderItem] {
                nodes.compactMap { node in
                    guard node.isDirectory else { return nil }
                    return FolderItem(
                        path: node.path,
                        title: node.name,
                        children: convert(node.children),
                        isRoot: false
                    )
                }
            }

            let root = FolderItem(
                path: "",
                title: rootTitle,
                children: convert(rootNodes),
                isRoot: true
            )
            self.rootItem = root

            guard let outlineView else { return }
            isProgrammaticSelection = true
            outlineView.reloadData()
            outlineView.expandItem(root, expandChildren: false)
            isProgrammaticSelection = false
            syncSelection(selectedPath)
        }

        private func syncSelection(_ path: String) {
            guard let outlineView, let rootItem else { return }
            guard let target = findItem(path: path, in: rootItem, expandParents: true, outlineView: outlineView) else {
                return
            }
            let row = outlineView.row(forItem: target)
            guard row >= 0, outlineView.selectedRow != row else { return }
            isProgrammaticSelection = true
            outlineView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            outlineView.scrollRowToVisible(row)
            isProgrammaticSelection = false
        }

        private func findItem(
            path: String,
            in current: FolderItem,
            expandParents: Bool,
            outlineView: NSOutlineView
        ) -> FolderItem? {
            if current.path == path {
                return current
            }
            for child in current.children {
                if path == child.path || path.hasPrefix(child.path + "/") {
                    if expandParents {
                        outlineView.expandItem(current)
                    }
                    if let found = findItem(path: path, in: child, expandParents: expandParents, outlineView: outlineView) {
                        return found
                    }
                }
            }
            return nil
        }

        func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
            if item == nil {
                return rootItem == nil ? 0 : 1
            }
            guard let folder = item as? FolderItem else { return 0 }
            return folder.children.count
        }

        func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
            if item == nil, let rootItem {
                return rootItem
            }
            let folder = item as! FolderItem
            return folder.children[index]
        }

        func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
            guard let folder = item as? FolderItem else { return false }
            return !folder.children.isEmpty
        }

        func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? {
            let rowView = LinglongTableRowView()
            rowView.horizontalInset = 7
            rowView.verticalInset = 1
            rowView.cornerRadius = 7
            rowView.showsBottomHairline = false
            return rowView
        }

        func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
            guard let folder = item as? FolderItem else { return nil }
            let identifier = NSUserInterfaceItemIdentifier("FolderCell")
            let cell: NSTableCellView
            if let existing = outlineView.makeView(withIdentifier: identifier, owner: self) as? NSTableCellView {
                cell = existing
            } else {
                cell = NSTableCellView()
                cell.identifier = identifier

                let iconView = NSImageView()
                iconView.translatesAutoresizingMaskIntoConstraints = false
                iconView.imageScaling = .scaleProportionallyDown

                let textField = NSTextField(labelWithString: "")
                textField.translatesAutoresizingMaskIntoConstraints = false
                textField.lineBreakMode = .byTruncatingTail

                cell.addSubview(iconView)
                cell.addSubview(textField)
                cell.imageView = iconView
                cell.textField = textField

                NSLayoutConstraint.activate([
                    iconView.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4),
                    iconView.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                    iconView.widthAnchor.constraint(equalToConstant: 18),
                    iconView.heightAnchor.constraint(equalToConstant: 18),
                    textField.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 7),
                    textField.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -8),
                    textField.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                ])
            }

            cell.textField?.stringValue = folder.title
            cell.textField?.font = .systemFont(ofSize: 13, weight: folder.isRoot ? .medium : .regular)
            cell.textField?.textColor = LinglongNSColors.textPrimary
            cell.imageView?.image = LinglongNSIconRenderer.templateImage(for: .folder, size: 18)
            cell.imageView?.contentTintColor = LinglongNSColors.copper
            return cell
        }

        func outlineViewSelectionDidChange(_ notification: Notification) {
            guard !isProgrammaticSelection, let outlineView else { return }
            let row = outlineView.selectedRow
            guard row >= 0, let folder = outlineView.item(atRow: row) as? FolderItem else { return }
            if parent.selectedDirectoryPath != folder.path {
                parent.selectedDirectoryPath = folder.path
            }
        }
    }
}
