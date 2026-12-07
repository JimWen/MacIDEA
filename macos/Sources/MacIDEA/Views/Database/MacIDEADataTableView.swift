import AppKit
import SwiftUI

/// Identifies one cell position in `MacIDEADataTableView` by zero-based row and
/// data-column index (excluding the leading `#` row-number column).
struct MacIDEADataCellAddress: Hashable, Sendable {
    let rowIndex: Int
    let columnIndex: Int
}

/// Display model for one cell rendered inside `MacIDEADataTableView`.
struct MacIDEADataGridCell: Equatable, Sendable {
    let text: String
    let editText: String?
    let isNull: Bool
    let isPlaceholder: Bool
    let isModified: Bool

    init(
        text: String,
        editText: String? = nil,
        isNull: Bool = false,
        isPlaceholder: Bool = false,
        isModified: Bool = false
    ) {
        self.text = text
        self.editText = editText
        self.isNull = isNull
        self.isPlaceholder = isPlaceholder
        self.isModified = isModified
    }

    var initialEditText: String {
        if let editText { return editText }
        return (isNull || isPlaceholder) ? "" : text
    }

    static func null(isModified: Bool = false) -> MacIDEADataGridCell {
        MacIDEADataGridCell(text: "NULL", editText: "", isNull: true, isPlaceholder: false, isModified: isModified)
    }
}

/// Display model for one row rendered inside `MacIDEADataTableView`.
struct MacIDEADataGridRow: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case existing
        case inserted
        case deleted
    }

    let rowIndex: Int
    let rowNumberLabel: String
    let kind: Kind
    let cells: [MacIDEADataGridCell]
}

/// Context-menu item shown when right-clicking a row or cell in
/// `MacIDEADataTableView`.
struct MacIDEADataTableContextAction {
    let title: String
    let isSeparator: Bool
    let isEnabled: Bool
    let isDestructive: Bool
    let action: (() -> Void)?

    static let separator = MacIDEADataTableContextAction(
        title: "",
        isSeparator: true,
        isEnabled: false,
        isDestructive: false,
        action: nil
    )

    static func item(
        _ title: String,
        isEnabled: Bool = true,
        isDestructive: Bool = false,
        action: @escaping () -> Void
    ) -> MacIDEADataTableContextAction {
        MacIDEADataTableContextAction(
            title: title,
            isSeparator: false,
            isEnabled: isEnabled,
            isDestructive: isDestructive,
            action: action
        )
    }
}

/// Pure layout and TSV formatting utilities shared by `MacIDEADataTableView`
/// and unit tests.
enum MacIDEADataTableMetrics {
    static let rowNumberColumnIdentifier = NSUserInterfaceItemIdentifier("macidea.dataTable.rowNumber")
    static let dataCellIdentifier = NSUserInterfaceItemIdentifier("macidea.dataTable.dataCell")
    static let rowNumberCellIdentifier = NSUserInterfaceItemIdentifier("macidea.dataTable.rowNumberCell")
    static let rowNumberColumnWidth: CGFloat = 56
    static let minDataColumnWidth: CGFloat = 72
    static let maxDataColumnWidth: CGFloat = 640
    static let defaultMinInitialColumnWidth: CGFloat = 96
    static let defaultMaxInitialColumnWidth: CGFloat = 340
    static let rowHeight: CGFloat = 27
    static let widthSampleRowLimit: Int = 50

    static func dataColumnIdentifier(forIndex index: Int) -> NSUserInterfaceItemIdentifier {
        NSUserInterfaceItemIdentifier("macidea.dataTable.col.\(index)")
    }

    static func dataColumnIndex(from identifier: NSUserInterfaceItemIdentifier) -> Int? {
        let prefix = "macidea.dataTable.col."
        guard identifier.rawValue.hasPrefix(prefix) else { return nil }
        return Int(identifier.rawValue.dropFirst(prefix.count))
    }

    /// Computes a bounded initial width for one column using its header title
    /// and a bounded sample of visible rows.
    static func initialColumnWidth(
        columnTitle: String,
        columnIndex: Int,
        rows: [MacIDEADataGridRow]
    ) -> CGFloat {
        var maxChars = max(columnTitle.count + 3, 6)
        let sampleCount = min(rows.count, widthSampleRowLimit)
        for rowIdx in 0..<sampleCount {
            let cells = rows[rowIdx].cells
            guard cells.indices.contains(columnIndex) else { continue }
            let cell = cells[columnIndex]
            let displayLength = cell.isNull ? 6 : min(cell.text.count, 60)
            if displayLength > maxChars {
                maxChars = displayLength
            }
        }
        let estimated = CGFloat(maxChars) * 7.4 + 24
        return min(max(estimated, defaultMinInitialColumnWidth), defaultMaxInitialColumnWidth)
    }

    /// Formats the selected rows as tab-separated values using the requested
    /// column order (defaulting to natural column index order).
    static func formatTSV(
        rows: [MacIDEADataGridRow],
        selectedRowIndexes: IndexSet,
        columnOrder: [Int]? = nil
    ) -> String {
        let sortedRows = selectedRowIndexes.sorted().filter { rows.indices.contains($0) }
        guard !sortedRows.isEmpty else { return "" }
        return sortedRows.map { rowIndex in
            let cells = rows[rowIndex].cells
            let indices = columnOrder ?? Array(cells.indices)
            return indices.compactMap { colIndex -> String? in
                guard cells.indices.contains(colIndex) else { return nil }
                let cell = cells[colIndex]
                if cell.isNull { return "NULL" }
                if cell.isPlaceholder { return "" }
                return cell.text
                    .replacingOccurrences(of: "\t", with: " ")
                    .replacingOccurrences(of: "\r\n", with: " ")
                    .replacingOccurrences(of: "\n", with: " ")
            }.joined(separator: "\t")
        }.joined(separator: "\n")
    }
}

/// High-performance AppKit recycled `NSTableView` data grid for Database tables
/// and SQL query results.
///
/// Replaces SwiftUI `LazyVStack` per-cell `TextField` grids with cell-view
/// recycling, user-resizable and reorderable columns, native sort indicator
/// arrows, single-cell inline editing on double-click / Enter, multi-row
/// selection, Cmd+C TSV copy, and muted italic `NULL` pill rendering.
struct MacIDEADataTableView: NSViewRepresentable {
    @Environment(\.colorScheme) private var colorScheme

    let columns: [String]
    let rows: [MacIDEADataGridRow]
    let isEditable: Bool
    let sortColumn: String?
    let sortAscending: Bool
    let selectedRows: Set<Int>
    let scrollToColumn: String?
    let onSelectionChange: ((Set<Int>) -> Void)?
    let onSortColumn: ((String, Bool) -> Void)?
    let onCommitEdit: ((Int, Int, String) -> Void)?
    let onFocusCell: ((Int, Int) -> Void)?
    let onDidScrollToColumn: (() -> Void)?
    let contextMenuProvider: ((Int, Int?) -> [MacIDEADataTableContextAction])?

    init(
        columns: [String],
        rows: [MacIDEADataGridRow],
        isEditable: Bool = false,
        sortColumn: String? = nil,
        sortAscending: Bool = true,
        selectedRows: Set<Int> = [],
        scrollToColumn: String? = nil,
        onSelectionChange: ((Set<Int>) -> Void)? = nil,
        onSortColumn: ((String, Bool) -> Void)? = nil,
        onCommitEdit: ((Int, Int, String) -> Void)? = nil,
        onFocusCell: ((Int, Int) -> Void)? = nil,
        onDidScrollToColumn: (() -> Void)? = nil,
        contextMenuProvider: ((Int, Int?) -> [MacIDEADataTableContextAction])? = nil
    ) {
        self.columns = columns
        self.rows = rows
        self.isEditable = isEditable
        self.sortColumn = sortColumn
        self.sortAscending = sortAscending
        self.selectedRows = selectedRows
        self.scrollToColumn = scrollToColumn
        self.onSelectionChange = onSelectionChange
        self.onSortColumn = onSortColumn
        self.onCommitEdit = onCommitEdit
        self.onFocusCell = onFocusCell
        self.onDidScrollToColumn = onDidScrollToColumn
        self.contextMenuProvider = contextMenuProvider
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> NSScrollView {
        let (scrollView, _) = Self.configureScrollAndTable(coordinator: context.coordinator)
        updateCoordinator(context.coordinator, isDark: colorScheme == .dark)
        return scrollView
    }

    /// Creates and wires the production `NSScrollView` + `MacIDEANativeDataTableView`
    /// hierarchy with valid initial sizing and autoresizing masks before attaching
    /// the document view.
    @MainActor
    static func configureScrollAndTable(
        coordinator: Coordinator,
        initialFrame: NSRect = NSRect(x: 0, y: 0, width: 640, height: 320)
    ) -> (NSScrollView, MacIDEANativeDataTableView) {
        let resolvedFrame = NSRect(
            x: initialFrame.origin.x,
            y: initialFrame.origin.y,
            width: max(initialFrame.width, 1),
            height: max(initialFrame.height, 1)
        )
        let scrollView = MacIDEADataScrollView(frame: resolvedFrame)
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = true
        scrollView.coordinator = coordinator

        let contentBounds = scrollView.contentView.bounds
        let tableView = MacIDEANativeDataTableView(frame: contentBounds)
        tableView.style = .plain
        tableView.headerView = NSTableHeaderView()
        tableView.rowHeight = MacIDEADataTableMetrics.rowHeight
        tableView.intercellSpacing = NSSize(width: 0, height: 0)
        tableView.usesAlternatingRowBackgroundColors = false
        tableView.allowsMultipleSelection = true
        tableView.allowsEmptySelection = true
        tableView.allowsColumnResizing = true
        tableView.allowsColumnReordering = true
        tableView.allowsColumnSelection = false
        tableView.columnAutoresizingStyle = .noColumnAutoresizing
        tableView.gridStyleMask = [.solidHorizontalGridLineMask, .solidVerticalGridLineMask]
        tableView.focusRingType = .none

        coordinator.attach(tableView: tableView, scrollView: scrollView)
        tableView.dataSource = coordinator
        tableView.delegate = coordinator
        tableView.target = coordinator
        tableView.doubleAction = #selector(Coordinator.handleDoubleClick(_:))
        tableView.action = #selector(Coordinator.handleSingleClick(_:))
        tableView.coordinator = coordinator

        scrollView.documentView = tableView
        tableView.tile()
        return (scrollView, tableView)
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        updateCoordinator(context.coordinator, isDark: colorScheme == .dark)
    }

    private func updateCoordinator(_ coordinator: Coordinator, isDark: Bool) {
        coordinator.apply(
            columns: columns,
            rows: rows,
            isEditable: isEditable,
            sortColumn: sortColumn,
            sortAscending: sortAscending,
            selectedRows: selectedRows,
            scrollToColumn: scrollToColumn,
            isDark: isDark,
            onSelectionChange: onSelectionChange,
            onSortColumn: onSortColumn,
            onCommitEdit: onCommitEdit,
            onFocusCell: onFocusCell,
            onDidScrollToColumn: onDidScrollToColumn,
            contextMenuProvider: contextMenuProvider
        )
    }

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        weak var tableView: MacIDEANativeDataTableView?
        weak var scrollView: NSScrollView?

        private(set) var columns: [String] = []
        private(set) var rows: [MacIDEADataGridRow] = []
        private(set) var isEditable = false
        private(set) var sortColumn: String?
        private(set) var sortAscending = true
        private(set) var isDark = true
        private(set) var activeFocusColumnIndex: Int = 0
        private(set) var activeEditCell: MacIDEADataCellAddress?

        var onSelectionChange: ((Set<Int>) -> Void)?
        var onSortColumn: ((String, Bool) -> Void)?
        var onCommitEdit: ((Int, Int, String) -> Void)?
        var onFocusCell: ((Int, Int) -> Void)?
        var onDidScrollToColumn: (() -> Void)?
        var contextMenuProvider: ((Int, Int?) -> [MacIDEADataTableContextAction])?

        /// Retained action closures for the currently presented right-click menu.
        private var pendingMenuActions: [Int: () -> Void] = [:]
        private var isSynchronizingSelection = false
        private var hasSampledRowWidths = false

        func attach(tableView: MacIDEANativeDataTableView, scrollView: NSScrollView) {
            self.tableView = tableView
            self.scrollView = scrollView
        }

        func apply(
            columns: [String],
            rows: [MacIDEADataGridRow],
            isEditable: Bool,
            sortColumn: String?,
            sortAscending: Bool,
            selectedRows: Set<Int>,
            scrollToColumn: String?,
            isDark: Bool,
            onSelectionChange: ((Set<Int>) -> Void)?,
            onSortColumn: ((String, Bool) -> Void)?,
            onCommitEdit: ((Int, Int, String) -> Void)?,
            onFocusCell: ((Int, Int) -> Void)?,
            onDidScrollToColumn: (() -> Void)?,
            contextMenuProvider: ((Int, Int?) -> [MacIDEADataTableContextAction])?
        ) {
            self.isEditable = isEditable
            self.onSelectionChange = onSelectionChange
            self.onSortColumn = onSortColumn
            self.onCommitEdit = onCommitEdit
            self.onFocusCell = onFocusCell
            self.onDidScrollToColumn = onDidScrollToColumn
            self.contextMenuProvider = contextMenuProvider

            let columnsChanged = self.columns != columns
            let rowsChanged = self.rows != rows
            let sortChanged = self.sortColumn != sortColumn || self.sortAscending != sortAscending
            let appearanceChanged = self.isDark != isDark

            self.columns = columns
            self.rows = rows
            self.sortColumn = sortColumn
            self.sortAscending = sortAscending
            self.isDark = isDark

            guard let tableView else { return }

            if appearanceChanged || tableView.tableColumns.isEmpty {
                applyThemeAppearance(to: tableView)
            }
            if columnsChanged || tableView.tableColumns.isEmpty {
                rebuildColumns(in: tableView)
                hasSampledRowWidths = !rows.isEmpty
            } else if !hasSampledRowWidths, !rows.isEmpty {
                autoSizeDataColumns(in: tableView)
                hasSampledRowWidths = true
            }
            if sortChanged || columnsChanged {
                applySortIndicator(in: tableView)
            }
            if columnsChanged || rowsChanged || appearanceChanged {
                if activeEditCell != nil {
                    cancelActiveEdit()
                }
                tableView.reloadData()
                updateDocumentGeometry(for: tableView)
            }

            synchronizeSelection(selectedRows, in: tableView)

            if let targetColumn = scrollToColumn,
               let colIdx = columns.firstIndex(of: targetColumn) {
                let targetID = MacIDEADataTableMetrics.dataColumnIdentifier(forIndex: colIdx)
                let visualColumn = tableView.column(withIdentifier: targetID)
                if visualColumn >= 0 {
                    tableView.scrollColumnToVisible(visualColumn)
                }
                DispatchQueue.main.async { [weak self] in
                    self?.onDidScrollToColumn?()
                }
            }
        }

        private func autoSizeDataColumns(in tableView: MacIDEANativeDataTableView) {
            for col in tableView.tableColumns {
                guard let idx = MacIDEADataTableMetrics.dataColumnIndex(from: col.identifier),
                      columns.indices.contains(idx) else { continue }
                col.width = MacIDEADataTableMetrics.initialColumnWidth(
                    columnTitle: columns[idx],
                    columnIndex: idx,
                    rows: rows
                )
            }
        }

        func updateDocumentGeometry() {
            guard let tableView else { return }
            updateDocumentGeometry(for: tableView)
        }

        private func updateDocumentGeometry(for tableView: MacIDEANativeDataTableView) {
            let totalColumnsWidth = tableView.tableColumns.reduce(CGFloat(0)) { partial, col in
                partial + col.width + tableView.intercellSpacing.width
            }
            let minContentWidth = scrollView?.contentSize.width ?? 0
            let minContentHeight = scrollView?.contentSize.height ?? 0
            let rowsHeight = CGFloat(rows.count) * (tableView.rowHeight + tableView.intercellSpacing.height)
            let targetWidth = max(totalColumnsWidth, minContentWidth, 1)
            let targetHeight = max(rowsHeight, minContentHeight, 1)
            if abs(tableView.frame.size.width - targetWidth) > 0.5
                || abs(tableView.frame.size.height - targetHeight) > 0.5 {
                tableView.setFrameSize(NSSize(width: targetWidth, height: targetHeight))
            }
            tableView.tile()
        }

        private func applyThemeAppearance(to tableView: MacIDEANativeDataTableView) {
            let editorBg = MacIDEATheme.nsColor(.editor, isDark: isDark)
            let dividerColor = MacIDEATheme.nsColor(.divider, isDark: isDark)
            tableView.backgroundColor = editorBg
            tableView.gridColor = dividerColor
            scrollView?.backgroundColor = editorBg
        }

        private func rebuildColumns(in tableView: MacIDEANativeDataTableView) {
            for existing in tableView.tableColumns {
                tableView.removeTableColumn(existing)
            }

            let indexColumn = NSTableColumn(identifier: MacIDEADataTableMetrics.rowNumberColumnIdentifier)
            indexColumn.title = "#"
            indexColumn.headerToolTip = "Select or deselect all rows on this page"
            indexColumn.width = MacIDEADataTableMetrics.rowNumberColumnWidth
            indexColumn.minWidth = 44
            indexColumn.maxWidth = 96
            indexColumn.resizingMask = .userResizingMask
            indexColumn.headerCell.alignment = .center
            tableView.addTableColumn(indexColumn)

            for (idx, name) in columns.enumerated() {
                let col = NSTableColumn(identifier: MacIDEADataTableMetrics.dataColumnIdentifier(forIndex: idx))
                col.title = name
                col.minWidth = MacIDEADataTableMetrics.minDataColumnWidth
                col.maxWidth = MacIDEADataTableMetrics.maxDataColumnWidth
                col.resizingMask = .userResizingMask
                col.width = MacIDEADataTableMetrics.initialColumnWidth(
                    columnTitle: name,
                    columnIndex: idx,
                    rows: rows
                )
                tableView.addTableColumn(col)
            }
        }

        private func applySortIndicator(in tableView: MacIDEANativeDataTableView) {
            var matchedColumn: NSTableColumn?
            for column in tableView.tableColumns {
                if let colIdx = MacIDEADataTableMetrics.dataColumnIndex(from: column.identifier),
                   columns.indices.contains(colIdx),
                   columns[colIdx] == sortColumn {
                    let indicatorImage = sortAscending
                        ? (NSImage(named: NSImage.Name("NSAscendingSortIndicator"))
                            ?? NSImage(systemSymbolName: "chevron.up", accessibilityDescription: "Ascending"))
                        : (NSImage(named: NSImage.Name("NSDescendingSortIndicator"))
                            ?? NSImage(systemSymbolName: "chevron.down", accessibilityDescription: "Descending"))
                    tableView.setIndicatorImage(indicatorImage, in: column)
                    matchedColumn = column
                } else {
                    tableView.setIndicatorImage(nil, in: column)
                }
            }
            tableView.highlightedTableColumn = matchedColumn
        }

        private func synchronizeSelection(_ desired: Set<Int>, in tableView: MacIDEANativeDataTableView) {
            let validIndexes = IndexSet(desired.filter { rows.indices.contains($0) })
            guard tableView.selectedRowIndexes != validIndexes else { return }
            isSynchronizingSelection = true
            tableView.selectRowIndexes(validIndexes, byExtendingSelection: false)
            isSynchronizingSelection = false
        }

        // MARK: - NSTableViewDataSource

        func numberOfRows(in _: NSTableView) -> Int {
            rows.count
        }

        // MARK: - NSTableViewDelegate

        func tableView(
            _ tableView: NSTableView,
            viewFor tableColumn: NSTableColumn?,
            row: Int
        ) -> NSView? {
            guard let tableColumn, rows.indices.contains(row) else { return nil }
            let gridRow = rows[row]

            if tableColumn.identifier == MacIDEADataTableMetrics.rowNumberColumnIdentifier {
                let view = (tableView.makeView(
                    withIdentifier: MacIDEADataTableMetrics.rowNumberCellIdentifier,
                    owner: self
                ) as? MacIDEADataRowNumberCellView) ?? MacIDEADataRowNumberCellView(
                    identifier: MacIDEADataTableMetrics.rowNumberCellIdentifier
                )
                view.configure(
                    label: gridRow.rowNumberLabel,
                    kind: gridRow.kind,
                    isDark: isDark
                )
                return view
            }

            guard let colIdx = MacIDEADataTableMetrics.dataColumnIndex(from: tableColumn.identifier) else {
                return nil
            }
            let cell = gridRow.cells.indices.contains(colIdx)
                ? gridRow.cells[colIdx]
                : MacIDEADataGridCell.null()

            let view = (tableView.makeView(
                withIdentifier: MacIDEADataTableMetrics.dataCellIdentifier,
                owner: self
            ) as? MacIDEADataCellView) ?? MacIDEADataCellView(
                identifier: MacIDEADataTableMetrics.dataCellIdentifier
            )
            view.configure(
                cell: cell,
                rowKind: gridRow.kind,
                isDark: isDark
            )
            return view
        }

        func tableView(
            _ tableView: NSTableView,
            shouldReorderColumn columnIndex: Int,
            toColumn newColumnIndex: Int
        ) -> Bool {
            // Keep the leading `#` row-number column anchored at index 0.
            guard tableView.tableColumns.indices.contains(columnIndex) else { return false }
            if tableView.tableColumns[columnIndex].identifier == MacIDEADataTableMetrics.rowNumberColumnIdentifier {
                return false
            }
            return newColumnIndex > 0
        }

        func tableViewColumnDidResize(_ notification: Notification) {
            updateDocumentGeometry()
        }

        func tableView(_ tableView: NSTableView, didClick tableColumn: NSTableColumn) {
            if tableColumn.identifier == MacIDEADataTableMetrics.rowNumberColumnIdentifier {
                toggleSelectAllRows(in: tableView)
                return
            }
            guard let colIdx = MacIDEADataTableMetrics.dataColumnIndex(from: tableColumn.identifier),
                  columns.indices.contains(colIdx) else {
                return
            }
            let columnName = columns[colIdx]
            let nextAscending = (sortColumn == columnName) ? !sortAscending : true
            sortColumn = columnName
            sortAscending = nextAscending
            if let nativeTable = tableView as? MacIDEANativeDataTableView {
                applySortIndicator(in: nativeTable)
            }
            onSortColumn?(columnName, nextAscending)
        }

        private func toggleSelectAllRows(in tableView: NSTableView) {
            let selectable = IndexSet(rows.indices.filter { rows[$0].kind == .existing })
            guard !selectable.isEmpty else { return }
            let nextSelection: IndexSet = (tableView.selectedRowIndexes == selectable) ? IndexSet() : selectable
            isSynchronizingSelection = true
            tableView.selectRowIndexes(nextSelection, byExtendingSelection: false)
            isSynchronizingSelection = false
            onSelectionChange?(Set(nextSelection))
        }

        func tableViewSelectionDidChange(_ notification: Notification) {
            guard !isSynchronizingSelection, let tableView else { return }
            let selected = Set(tableView.selectedRowIndexes.filter {
                rows.indices.contains($0) && rows[$0].kind == .existing
            })
            onSelectionChange?(selected)
        }

        // MARK: - Click, Inline Editing & Copy

        @objc func handleSingleClick(_ sender: Any?) {
            guard let tableView else { return }
            let row = tableView.clickedRow
            let col = tableView.clickedColumn
            guard row >= 0, col >= 0,
                  tableView.tableColumns.indices.contains(col),
                  let dataColIdx = MacIDEADataTableMetrics.dataColumnIndex(
                      from: tableView.tableColumns[col].identifier
                  ) else {
                return
            }
            activeFocusColumnIndex = dataColIdx
            onFocusCell?(row, dataColIdx)
        }

        @objc func handleDoubleClick(_ sender: Any?) {
            guard let tableView else { return }
            let row = tableView.clickedRow
            let col = tableView.clickedColumn
            guard row >= 0, col >= 0 else { return }
            beginInlineEdit(atRow: row, visualColumn: col)
        }

        /// Activates single-cell inline editing for `(row, visualColumn)` when
        /// editing is enabled and the row is not marked for deletion.
        @discardableResult
        func beginInlineEdit(atRow row: Int, visualColumn: Int) -> Bool {
            guard isEditable,
                  let tableView,
                  rows.indices.contains(row),
                  rows[row].kind != .deleted,
                  tableView.tableColumns.indices.contains(visualColumn),
                  let dataColIdx = MacIDEADataTableMetrics.dataColumnIndex(
                      from: tableView.tableColumns[visualColumn].identifier
                  ),
                  rows[row].cells.indices.contains(dataColIdx) else {
                return false
            }

            cancelActiveEdit()

            let cell = rows[row].cells[dataColIdx]
            let initialValue = cell.initialEditText
            activeFocusColumnIndex = dataColIdx
            activeEditCell = MacIDEADataCellAddress(rowIndex: row, columnIndex: dataColIdx)

            guard let cellView = tableView.view(
                atColumn: visualColumn,
                row: row,
                makeIfNecessary: true
            ) as? MacIDEADataCellView else {
                activeEditCell = nil
                return false
            }

            cellView.beginEditing(
                initialText: initialValue,
                isDark: isDark,
                onCommit: { [weak self] committedValue in
                    guard let self else { return }
                    let edited = self.activeEditCell
                    self.activeEditCell = nil
                    if let edited {
                        self.onCommitEdit?(edited.rowIndex, edited.columnIndex, committedValue)
                    }
                },
                onCancel: { [weak self] in
                    guard let self else { return }
                    self.activeEditCell = nil
                    self.reloadCell(row: row, visualColumn: visualColumn)
                }
            )
            return true
        }

        /// Starts inline editing on the currently selected row and focused
        /// column (triggered by Return/Enter).
        @discardableResult
        func beginInlineEditForSelectedRow() -> Bool {
            guard isEditable, let tableView else { return false }
            let row = tableView.selectedRow
            guard row >= 0 else { return false }
            let targetID = MacIDEADataTableMetrics.dataColumnIdentifier(forIndex: activeFocusColumnIndex)
            var visualCol = tableView.column(withIdentifier: targetID)
            if visualCol < 0, tableView.tableColumns.count > 1 {
                visualCol = 1
            }
            return beginInlineEdit(atRow: row, visualColumn: visualCol)
        }

        func cancelActiveEdit() {
            guard let active = activeEditCell, let tableView else { return }
            activeEditCell = nil
            let targetID = MacIDEADataTableMetrics.dataColumnIdentifier(forIndex: active.columnIndex)
            let visualCol = tableView.column(withIdentifier: targetID)
            if visualCol >= 0,
               let cellView = tableView.view(atColumn: visualCol, row: active.rowIndex, makeIfNecessary: false) as? MacIDEADataCellView {
                cellView.endEditingWithoutCommit()
            }
        }

        private func reloadCell(row: Int, visualColumn: Int) {
            guard let tableView,
                  rows.indices.contains(row),
                  tableView.tableColumns.indices.contains(visualColumn) else { return }
            tableView.reloadData(
                forRowIndexes: IndexSet(integer: row),
                columnIndexes: IndexSet(integer: visualColumn)
            )
        }

        /// Returns the current visual order of data column indices after any
        /// user column reordering.
        func visualDataColumnOrder() -> [Int] {
            guard let tableView else { return Array(columns.indices) }
            return tableView.tableColumns.compactMap {
                MacIDEADataTableMetrics.dataColumnIndex(from: $0.identifier)
            }
        }

        /// Formats the currently selected rows as TSV in current visual column
        /// order.
        func selectedRowsTSV() -> String {
            guard let tableView else { return "" }
            return MacIDEADataTableMetrics.formatTSV(
                rows: rows,
                selectedRowIndexes: tableView.selectedRowIndexes,
                columnOrder: visualDataColumnOrder()
            )
        }

        /// Copies selected rows as TSV to the system pasteboard.
        @discardableResult
        func copySelectedRowsToPasteboard(_ pasteboard: NSPasteboard = .general) -> Bool {
            let tsv = selectedRowsTSV()
            guard !tsv.isEmpty else { return false }
            pasteboard.clearContents()
            return pasteboard.setString(tsv, forType: .string)
        }

        func buildContextMenu(forRow row: Int, visualColumn: Int) -> NSMenu? {
            guard rows.indices.contains(row),
                  let provider = contextMenuProvider else { return nil }
            let dataColIdx: Int?
            if let tableView, tableView.tableColumns.indices.contains(visualColumn) {
                dataColIdx = MacIDEADataTableMetrics.dataColumnIndex(
                    from: tableView.tableColumns[visualColumn].identifier
                )
            } else {
                dataColIdx = nil
            }
            let actions = provider(row, dataColIdx)
            guard !actions.isEmpty else { return nil }

            let menu = NSMenu()
            menu.autoenablesItems = false
            pendingMenuActions.removeAll()
            for (tag, itemSpec) in actions.enumerated() {
                if itemSpec.isSeparator {
                    menu.addItem(.separator())
                    continue
                }
                let menuItem = NSMenuItem(
                    title: itemSpec.title,
                    action: #selector(handleContextMenuAction(_:)),
                    keyEquivalent: ""
                )
                menuItem.target = self
                menuItem.tag = tag
                menuItem.isEnabled = itemSpec.isEnabled
                if let action = itemSpec.action {
                    pendingMenuActions[tag] = action
                }
                menu.addItem(menuItem)
            }
            return menu
        }

        @objc private func handleContextMenuAction(_ sender: NSMenuItem) {
            pendingMenuActions[sender.tag]?()
        }
    }
}

/// Custom `NSScrollView` subclass that keeps the attached data table
/// content-sized across viewport resizes without truncating scroll ranges.
@MainActor
final class MacIDEADataScrollView: NSScrollView {
    weak var coordinator: MacIDEADataTableView.Coordinator?

    override func resizeSubviews(withOldSize oldSize: NSSize) {
        super.resizeSubviews(withOldSize: oldSize)
        coordinator?.updateDocumentGeometry()
    }

    override func layout() {
        super.layout()
        coordinator?.updateDocumentGeometry()
    }
}

/// Custom `NSTableView` subclass enabling Cmd+C TSV copy, Enter-to-edit on the
/// selected row, and right-click context menus.
@MainActor
final class MacIDEANativeDataTableView: NSTableView {
    weak var coordinator: MacIDEADataTableView.Coordinator?

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags == .command, event.charactersIgnoringModifiers?.lowercased() == "c" {
            if coordinator?.copySelectedRowsToPasteboard() == true {
                return
            }
        }
        // Return (36) or Numpad Enter (76) starts single-cell inline edit.
        if flags.isEmpty, (event.keyCode == 36 || event.keyCode == 76) {
            if coordinator?.beginInlineEditForSelectedRow() == true {
                return
            }
        }
        super.keyDown(with: event)
    }

    @objc func copy(_ sender: Any?) {
        _ = coordinator?.copySelectedRowsToPasteboard()
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let point = convert(event.locationInWindow, from: nil)
        let row = self.row(at: point)
        let col = self.column(at: point)
        guard row >= 0 else { return super.menu(for: event) }
        if !isRowSelected(row) {
            selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        }
        return coordinator?.buildContextMenu(forRow: row, visualColumn: col) ?? super.menu(for: event)
    }
}

/// Recycled cell view for the leading `#` row-number column.
@MainActor
private final class MacIDEADataRowNumberCellView: NSTableCellView {
    private let labelField: NSTextField

    init(identifier: NSUserInterfaceItemIdentifier) {
        self.labelField = NSTextField(labelWithString: "")
        super.init(frame: .zero)
        self.identifier = identifier
        wantsLayer = true

        labelField.font = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .regular)
        labelField.alignment = .right
        labelField.lineBreakMode = .byTruncatingTail
        labelField.translatesAutoresizingMaskIntoConstraints = false
        addSubview(labelField)

        NSLayoutConstraint.activate([
            labelField.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            labelField.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            labelField.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(label: String, kind: MacIDEADataGridRow.Kind, isDark: Bool) {
        labelField.stringValue = label
        switch kind {
        case .inserted:
            labelField.textColor = MacIDEATheme.nsColor(.success, isDark: isDark)
            layer?.backgroundColor = MacIDEATheme.nsColor(.success, isDark: isDark).withAlphaComponent(0.12).cgColor
        case .deleted:
            labelField.textColor = MacIDEATheme.nsColor(.error, isDark: isDark).withAlphaComponent(0.75)
            layer?.backgroundColor = MacIDEATheme.nsColor(.error, isDark: isDark).withAlphaComponent(0.08).cgColor
        case .existing:
            labelField.textColor = MacIDEATheme.nsColor(.secondaryText, isDark: isDark)
            layer?.backgroundColor = MacIDEATheme.nsColor(.toolHeader, isDark: isDark).cgColor
        }
    }
}

/// Recycled cell view for data columns with crisp muted italic `NULL` pill
/// rendering and on-demand single-cell inline editing.
@MainActor
final class MacIDEADataCellView: NSTableCellView, NSTextFieldDelegate {
    private let valueField: NSTextField
    private let nullPillView: NSView
    private let nullLabel: NSTextField

    private var onCommit: ((String) -> Void)?
    private var onCancel: (() -> Void)?
    private var isInlineEditing = false
    private var didCancelEdit = false
    private var initialEditText = ""
    private var didModifyText = false

    private static let regularFont = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
    private static let nullFont: NSFont = {
        let base = NSFont.monospacedSystemFont(ofSize: 10.5, weight: .medium)
        return NSFontManager.shared.convert(base, toHaveTrait: .italicFontMask)
    }()

    init(identifier: NSUserInterfaceItemIdentifier) {
        self.valueField = NSTextField(frame: .zero)
        self.nullPillView = NSView(frame: .zero)
        self.nullLabel = NSTextField(labelWithString: "NULL")
        super.init(frame: .zero)
        self.identifier = identifier
        wantsLayer = true

        valueField.isBordered = false
        valueField.drawsBackground = false
        valueField.isEditable = false
        valueField.isSelectable = false
        valueField.focusRingType = .none
        valueField.font = Self.regularFont
        valueField.lineBreakMode = .byTruncatingTail
        valueField.usesSingleLineMode = true
        valueField.cell?.isScrollable = true
        valueField.cell?.wraps = false
        valueField.delegate = self
        valueField.translatesAutoresizingMaskIntoConstraints = false
        addSubview(valueField)

        nullPillView.wantsLayer = true
        nullPillView.layer?.cornerRadius = 4
        nullPillView.translatesAutoresizingMaskIntoConstraints = false
        nullLabel.font = Self.nullFont
        nullLabel.translatesAutoresizingMaskIntoConstraints = false
        nullPillView.addSubview(nullLabel)
        addSubview(nullPillView)

        NSLayoutConstraint.activate([
            valueField.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 7),
            valueField.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -7),
            valueField.centerYAnchor.constraint(equalTo: centerYAnchor),

            nullPillView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 7),
            nullPillView.centerYAnchor.constraint(equalTo: centerYAnchor),
            nullLabel.leadingAnchor.constraint(equalTo: nullPillView.leadingAnchor, constant: 5),
            nullLabel.trailingAnchor.constraint(equalTo: nullPillView.trailingAnchor, constant: -5),
            nullLabel.topAnchor.constraint(equalTo: nullPillView.topAnchor, constant: 1.5),
            nullLabel.bottomAnchor.constraint(equalTo: nullPillView.bottomAnchor, constant: -1.5)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    var displayedText: String {
        nullPillView.isHidden ? valueField.stringValue : "NULL"
    }

    var isShowingNullPill: Bool {
        !nullPillView.isHidden
    }

    var isCurrentlyEditing: Bool {
        isInlineEditing
    }

    func configure(
        cell: MacIDEADataGridCell,
        rowKind: MacIDEADataGridRow.Kind,
        isDark: Bool
    ) {
        endEditingWithoutCommit()

        let primaryText = MacIDEATheme.nsColor(.primaryText, isDark: isDark)
        let secondaryText = MacIDEATheme.nsColor(.secondaryText, isDark: isDark)
        let warningColor = MacIDEATheme.nsColor(.warning, isDark: isDark)
        let successColor = MacIDEATheme.nsColor(.success, isDark: isDark)
        let errorColor = MacIDEATheme.nsColor(.error, isDark: isDark)

        alphaValue = rowKind == .deleted ? 0.45 : 1.0

        if cell.isModified {
            layer?.backgroundColor = warningColor.withAlphaComponent(0.14).cgColor
        } else if rowKind == .inserted {
            layer?.backgroundColor = successColor.withAlphaComponent(0.08).cgColor
        } else if rowKind == .deleted {
            layer?.backgroundColor = errorColor.withAlphaComponent(0.06).cgColor
        } else {
            layer?.backgroundColor = NSColor.clear.cgColor
        }

        if cell.isNull {
            valueField.isHidden = true
            valueField.stringValue = ""
            nullPillView.isHidden = false
            nullLabel.textColor = secondaryText.withAlphaComponent(0.88)
            nullPillView.layer?.backgroundColor = secondaryText.withAlphaComponent(isDark ? 0.14 : 0.10).cgColor
        } else {
            nullPillView.isHidden = true
            valueField.isHidden = false
            valueField.stringValue = cell.text
            valueField.textColor = cell.isPlaceholder
                ? secondaryText.withAlphaComponent(0.65)
                : primaryText
        }
    }

    func beginEditing(
        initialText: String,
        isDark: Bool,
        onCommit: @escaping (String) -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.onCommit = onCommit
        self.onCancel = onCancel
        self.isInlineEditing = true
        self.didCancelEdit = false
        self.initialEditText = initialText
        self.didModifyText = false

        nullPillView.isHidden = true
        valueField.isHidden = false
        valueField.stringValue = initialText
        valueField.textColor = MacIDEATheme.nsColor(.primaryText, isDark: isDark)
        valueField.isEditable = true
        valueField.isSelectable = true
        valueField.drawsBackground = true
        valueField.backgroundColor = MacIDEATheme.nsColor(.editor, isDark: isDark)
        layer?.borderWidth = 1.5
        layer?.borderColor = MacIDEATheme.nsColor(.accent, isDark: isDark).cgColor

        window?.makeFirstResponder(valueField)
        valueField.currentEditor()?.selectAll(nil)
    }

    func endEditingWithoutCommit() {
        isInlineEditing = false
        didCancelEdit = false
        initialEditText = ""
        didModifyText = false
        onCommit = nil
        onCancel = nil
        valueField.isEditable = false
        valueField.isSelectable = false
        valueField.drawsBackground = false
        layer?.borderWidth = 0
        layer?.borderColor = nil
    }

    /// Commits the current inline text value programmatically or when the user
    /// presses Return / ends focus. Opening a NULL, placeholder, or existing
    /// cell and ending editing without changing its text cancels cleanly rather
    /// than firing a spurious commit.
    func commitInlineEdit() {
        guard isInlineEditing else { return }
        let value = valueField.stringValue
        if !didModifyText && value == initialEditText {
            let cancelHandler = onCancel
            endEditingWithoutCommit()
            cancelHandler?()
            return
        }
        let commitHandler = onCommit
        endEditingWithoutCommit()
        commitHandler?(value)
    }

    func controlTextDidChange(_ obj: Notification) {
        if isInlineEditing {
            didModifyText = true
        }
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        guard isInlineEditing else { return }
        if didCancelEdit {
            let cancelHandler = onCancel
            endEditingWithoutCommit()
            cancelHandler?()
            return
        }
        commitInlineEdit()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            didCancelEdit = true
            window?.makeFirstResponder(superview)
            return true
        }
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            commitInlineEdit()
            return true
        }
        return false
    }
}
