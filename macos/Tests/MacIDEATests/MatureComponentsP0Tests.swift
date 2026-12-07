import AppKit
import Foundation
import MacIDEADatabaseModule
import MacIDEAGitModule
import SwiftUI
import Testing
@testable import MacIDEA

@Suite("Mature Components P0 Upgrades")
struct MatureComponentsP0Tests {

    // MARK: - P0-1: Rust Core Histogram Diff & Multi-Span Intraline Word Diff

    @Test
    func rustCoreComputeDiffHandlesOverTenThousandLinesAndMultiSpanIntraline() throws {
        let oldLines = (1...12_000).map { "let item_\($0) = compute(alpha, \($0));" }
        var newLines = oldLines
        newLines[5_999] = "let item_6000 = transform(alpha, 99999);"

        let payload = try #require(
            RustCoreBridge().computeDiff(
                oldText: oldLines.joined(separator: "\n"),
                newText: newLines.joined(separator: "\n"),
                includeIntraline: true
            )
        )
        #expect(!payload.truncated)
        #expect(payload.hunks.count == 1)

        let changedRow = try #require(payload.rows.first { $0.kind == "changed" })
        #expect(changedRow.oldLine == 6_000)
        #expect(changedRow.newLine == 6_000)

        let leftText = try #require(changedRow.left)
        let rightText = try #require(changedRow.right)
        let leftSpans = (changedRow.leftChanges ?? []).map { range -> String in
            let swiftRange = Range(range.nsRange, in: leftText)!
            return String(leftText[swiftRange])
        }
        let rightSpans = (changedRow.rightChanges ?? []).map { range -> String in
            let swiftRange = Range(range.nsRange, in: rightText)!
            return String(rightText[swiftRange])
        }
        #expect(leftSpans == ["compute", "6000"])
        #expect(rightSpans == ["transform", "99999"])
    }

    @Test
    func intralineDiffHighlighterProducesDisjointSpansAndHandlesSurrogatePairs() throws {
        let oldLine = "let label = \"🚀 alpha(first, second)\";"
        let newLine = "let label = \"🚀 beta(first, third)\";"

        let ranges = IntralineDiffHighlighter.changedUTF16Ranges(oldLine: oldLine, newLine: newLine)
        #expect(ranges.left.count == 2)
        #expect(ranges.right.count == 2)

        let leftWords = try ranges.left.map { range -> String in
            let r = try #require(Range(range, in: oldLine))
            return String(oldLine[r])
        }
        let rightWords = try ranges.right.map { range -> String in
            let r = try #require(Range(range, in: newLine))
            return String(newLine[r])
        }
        #expect(leftWords == ["alpha", "second"])
        #expect(rightWords == ["beta", "third"])

        let base = DiffSyntaxHighlighter.styled(
            oldLine,
            comparing: nil,
            fileExtension: "swift",
            side: .left,
            highlightsWords: false
        )
        let highlighted = IntralineDiffHighlighter.applyWordHighlights(
            to: base,
            text: oldLine,
            comparing: newLine,
            side: .left
        )
        var highlightedSegments: [String] = []
        for run in highlighted.runs {
            if run.backgroundColor != nil {
                highlightedSegments.append(String(highlighted[run.range].characters))
            }
        }
        #expect(highlightedSegments == ["alpha", "second"])
    }

    @Test
    func cachedWordHighlightsNeverComputeSynchronouslyUntilPrecomputed() {
        IntralineDiffHighlighter.clearCache()
        let oldLine = "let uniqueCacheCheckA = run(first, second);"
        let newLine = "let uniqueCacheCheckB = run(first, third);"

        // Before background precomputation, cache-only lookup returns nil (no synchronous FFI).
        #expect(IntralineDiffHighlighter.cachedUTF16Ranges(oldLine: oldLine, newLine: newLine) == nil)
        let base = AttributedString(oldLine)
        let beforePrecompute = IntralineDiffHighlighter.applyCachedWordHighlights(
            to: base,
            text: oldLine,
            comparing: newLine,
            side: .left
        )
        #expect(beforePrecompute.runs.allSatisfy { $0.backgroundColor == nil })

        // Batched off-render precompute populates cache in one round-trip.
        let updated = IntralineDiffHighlighter.precomputeBatch(pairs: [
            IntralineDiffHighlighter.LinePair(oldLine: oldLine, newLine: newLine)
        ])
        #expect(updated)
        let afterPrecompute = IntralineDiffHighlighter.applyCachedWordHighlights(
            to: base,
            text: oldLine,
            comparing: newLine,
            side: .left
        )
        let segments = afterPrecompute.runs.compactMap { run -> String? in
            run.backgroundColor != nil ? String(afterPrecompute[run.range].characters) : nil
        }
        #expect(segments == ["uniqueCacheCheckA", "second"])
    }

    @Test
    func intralinePrecomputeChunksBatchesAndEnforcesCacheCapacity() {
        IntralineDiffHighlighter.clearCache()
        let pairCount = IntralineDiffHighlighter.maxBatchSize + 40
        let pairs = (0..<pairCount).map { idx in
            IntralineDiffHighlighter.LinePair(
                oldLine: "let chunkTest_\(idx) = oldVal(\(idx));",
                newLine: "let chunkTest_\(idx) = newVal(\(idx));"
            )
        }
        #expect(IntralineDiffHighlighter.precomputeBatch(pairs: pairs))
        #expect(IntralineDiffHighlighter.cachedEntryCount == pairCount)
        #expect(IntralineDiffHighlighter.cachedEntryCount <= IntralineDiffHighlighter.cacheCapacity)
        // Verify both first and last chunk items are cached with accurate ranges.
        #expect(IntralineDiffHighlighter.cachedUTF16Ranges(
            oldLine: pairs[0].oldLine,
            newLine: pairs[0].newLine
        )?.left.count == 1)
        #expect(IntralineDiffHighlighter.cachedUTF16Ranges(
            oldLine: pairs[pairCount - 1].oldLine,
            newLine: pairs[pairCount - 1].newLine
        )?.right.count == 1)
    }

    @Test
    func intralineDiscoveryIgnoresCollapsedIndexShiftAndFindsSubsequentChangedRows() {
        IntralineDiffHighlighter.clearCache()
        let unchangedContext = (1...20).map { line in
            DiffRow(
                oldLine: line,
                newLine: line,
                left: "context line \(line)",
                right: "context line \(line)",
                kind: .context,
                sequence: line
            )
        }
        let changedRow = DiffRow(
            oldLine: 21,
            newLine: 21,
            left: "let collapsedBeforeA = compute(one, two);",
            right: "let collapsedBeforeB = compute(one, three);",
            kind: .changed,
            sequence: 21
        )
        let allRows = unchangedContext + [changedRow]
        let displayRows = DiffCollapse.plan(rows: allRows, expandedRegionIDs: [], pinnedRowIDs: [])
        // Even if a caller passes the uncollapsed full-length `kinds` array, the
        // changed row after a `.collapsed` band must still be discovered.
        let uncollapsedKinds = allRows.map(\.kind)
        #expect(displayRows.count < uncollapsedKinds.count)

        let firstMissing = IntralineDiffHighlighter.firstUncachedChangedPair(
            in: displayRows,
            kinds: uncollapsedKinds
        )
        #expect(firstMissing == IntralineDiffHighlighter.LinePair(
            oldLine: "let collapsedBeforeA = compute(one, two);",
            newLine: "let collapsedBeforeB = compute(one, three);"
        ))

        let allMissing = IntralineDiffHighlighter.uncachedChangedPairs(
            in: displayRows,
            kinds: uncollapsedKinds
        )
        #expect(allMissing.count == 1)
    }

    @Test
    func diffSplitHorizontalScrollMetricsCoversWiderOverflowWhenSplitterIsAsymmetric() {
        // Total viewport = 1000, gutter = 34, available = 966, single-side content = 683.
        // Left dragged wide (700) fits cleanly, while right (266) overflows by 417pt.
        let wideLeft = DiffSplitHorizontalScrollMetrics(
            leftViewportWidth: 700,
            rightViewportWidth: 266,
            totalContentWidth: 1_400,
            gutterWidth: 34
        )
        #expect(wideLeft.leftMaximumOffset == 0)
        #expect(wideLeft.rightMaximumOffset == 417)
        #expect(wideLeft.maximumHorizontalOffset == 417)
        #expect(wideLeft.governingViewportWidth == 266)
        #expect(wideLeft.governingContentWidth == 683)

        // Left dragged narrow (266) overflows by 417pt while right (700) fits cleanly.
        let narrowLeft = DiffSplitHorizontalScrollMetrics(
            leftViewportWidth: 266,
            rightViewportWidth: 700,
            totalContentWidth: 1_400,
            gutterWidth: 34
        )
        #expect(narrowLeft.leftMaximumOffset == 417)
        #expect(narrowLeft.rightMaximumOffset == 0)
        #expect(narrowLeft.maximumHorizontalOffset == 417)
        #expect(narrowLeft.governingViewportWidth == 266)
        #expect(narrowLeft.governingContentWidth == 683)
    }

    // MARK: - P0-7: DiffTransitionOverlay Asymmetric Split Geometry

    @Test
    func diffTransitionOverlayGeometryFollowsDraggedAsymmetricPaneWidths() throws {
        let addition = DiffSplitLayout.Transition(
            id: "add-1",
            kind: .addition,
            leftRange: 48...48,
            rightRange: 48...96
        )
        let removal = DiffSplitLayout.Transition(
            id: "rem-1",
            kind: .removal,
            leftRange: 120...168,
            rightRange: 168...168
        )

        // Asymmetric drag: left pane dragged narrow (260pt) out of 1000pt viewport.
        let narrowLeft = DiffTransitionOverlayGeometry(
            leftPaneWidth: 260,
            rightPaneWidth: 706,
            contentHeight: 300,
            gutterWidth: 34
        )
        #expect(narrowLeft.totalWidth == 1_000)
        #expect(narrowLeft.gutterStartX == 260)
        #expect(narrowLeft.gutterEndX == 294)
        #expect(narrowLeft.markerOffsetX == 260)

        let addSpan = try #require(narrowLeft.insertionRuleSpan(for: addition))
        #expect(addSpan.fromX == 0)
        #expect(addSpan.toX == 260)

        let remSpan = try #require(narrowLeft.insertionRuleSpan(for: removal))
        #expect(remSpan.fromX == 294)
        #expect(remSpan.toX == 1_000)

        // Asymmetric drag in the opposite direction: left pane dragged wide (640pt).
        let wideLeft = DiffTransitionOverlayGeometry(
            leftPaneWidth: 640,
            rightPaneWidth: 326,
            contentHeight: 300,
            gutterWidth: 34
        )
        #expect(wideLeft.gutterStartX == 640)
        #expect(wideLeft.gutterEndX == 674)
        #expect(wideLeft.markerOffsetX == 640)

        let wideAddSpan = try #require(wideLeft.insertionRuleSpan(for: addition))
        #expect(wideAddSpan.toX == 640)

        let wideRemSpan = try #require(wideLeft.insertionRuleSpan(for: removal))
        #expect(wideRemSpan.fromX == 674)
        #expect(wideRemSpan.toX == 1_000)
    }

    // MARK: - P0-4: Native AppKit Recycled MacIDEADataTableView

    @MainActor
    private func makeDataTableHarness(
        columns: [String],
        rows: [MacIDEADataGridRow],
        isEditable: Bool = true,
        sortColumn: String? = nil,
        sortAscending: Bool = true,
        initialFrame: NSRect = NSRect(x: 0, y: 0, width: 800, height: 400),
        onSelectionChange: ((Set<Int>) -> Void)? = nil,
        onSortColumn: ((String, Bool) -> Void)? = nil,
        onCommitEdit: ((Int, Int, String) -> Void)? = nil
    ) -> (NSScrollView, MacIDEANativeDataTableView, MacIDEADataTableView.Coordinator) {
        let coordinator = MacIDEADataTableView.Coordinator()
        let (scrollView, tableView) = MacIDEADataTableView.configureScrollAndTable(
            coordinator: coordinator,
            initialFrame: initialFrame
        )

        coordinator.apply(
            columns: columns,
            rows: rows,
            isEditable: isEditable,
            sortColumn: sortColumn,
            sortAscending: sortAscending,
            selectedRows: [],
            scrollToColumn: nil,
            isDark: true,
            onSelectionChange: onSelectionChange,
            onSortColumn: onSortColumn,
            onCommitEdit: onCommitEdit,
            onFocusCell: nil,
            onDidScrollToColumn: nil,
            contextMenuProvider: nil
        )
        return (scrollView, tableView, coordinator)
    }

    @Test
    @MainActor
    func dataTableSizesDocumentViewFromColumnsAndRowsEvenFromZeroInitialFrame() {
        let rows = (0..<20).map { idx in
            MacIDEADataGridRow(
                rowIndex: idx,
                rowNumberLabel: "\(idx + 1)",
                kind: .existing,
                cells: [
                    MacIDEADataGridCell(text: "\(idx + 1)"),
                    MacIDEADataGridCell(text: "record-\(idx)")
                ]
            )
        }
        let (scrollView, tableView, coordinator) = makeDataTableHarness(
            columns: ["id", "title"],
            rows: rows,
            initialFrame: .zero
        )
        let expectedMinWidth = MacIDEADataTableMetrics.rowNumberColumnWidth
            + MacIDEADataTableMetrics.defaultMinInitialColumnWidth * 2
        let expectedMinHeight = CGFloat(rows.count) * MacIDEADataTableMetrics.rowHeight
        #expect(tableView.frame.width >= expectedMinWidth)
        #expect(tableView.frame.height >= expectedMinHeight)

        // Shrinking the scroll view below content size must preserve full scroll ranges.
        scrollView.setFrameSize(NSSize(width: 120, height: 100))
        scrollView.layoutSubtreeIfNeeded()
        #expect(tableView.frame.width >= expectedMinWidth)
        #expect(tableView.frame.height >= expectedMinHeight)

        // Expanding the scroll view past content size fills the visible viewport below the header view.
        scrollView.setFrameSize(NSSize(width: 900, height: 700))
        scrollView.layoutSubtreeIfNeeded()
        let headerHeight = tableView.headerView?.frame.height ?? 0
        #expect(tableView.frame.width >= scrollView.contentSize.width)
        #expect(tableView.frame.height >= scrollView.contentSize.height - headerHeight)

        // User dragging a column wider must expand the document width to match.
        scrollView.setFrameSize(NSSize(width: 200, height: 200))
        scrollView.layoutSubtreeIfNeeded()
        let widthBeforeColumnDrag = tableView.frame.width
        tableView.tableColumns[2].width += 240
        coordinator.tableViewColumnDidResize(
            Notification(name: NSTableView.columnDidResizeNotification, object: tableView)
        )
        #expect(tableView.frame.width >= widthBeforeColumnDrag + 239)
    }

    @Test
    @MainActor
    func dataTableUsesCellRecyclingNullPillsAndPreservesUserResizedColumns() throws {
        let columns = ["id", "email", "notes"]
        let rows: [MacIDEADataGridRow] = (0..<120).map { idx in
            MacIDEADataGridRow(
                rowIndex: idx,
                rowNumberLabel: "\(idx + 1)",
                kind: .existing,
                cells: [
                    MacIDEADataGridCell(text: "\(idx + 1)"),
                    MacIDEADataGridCell(text: "user\(idx)@example.com"),
                    idx % 2 == 0
                        ? .null()
                        : MacIDEADataGridCell(text: "\"\"", editText: "")
                ]
            )
        }

        let (_, tableView, coordinator) = makeDataTableHarness(columns: columns, rows: rows)

        // Row-number column + 3 data columns, all user-resizable.
        #expect(tableView.tableColumns.count == 4)
        #expect(tableView.allowsColumnResizing)
        #expect(tableView.allowsColumnReordering)
        for col in tableView.tableColumns {
            #expect(col.resizingMask == .userResizingMask)
        }
        // Row-number column cannot be reordered; data columns can reorder past index 0.
        #expect(!coordinator.tableView(tableView, shouldReorderColumn: 0, toColumn: 1))
        #expect(!coordinator.tableView(tableView, shouldReorderColumn: 2, toColumn: 0))
        #expect(coordinator.tableView(tableView, shouldReorderColumn: 2, toColumn: 1))

        // Initial column width is bounded within [defaultMinInitialColumnWidth, defaultMaxInitialColumnWidth].
        let emailColumn = tableView.tableColumns[2]
        #expect(emailColumn.width >= MacIDEADataTableMetrics.defaultMinInitialColumnWidth)
        #expect(emailColumn.width <= MacIDEADataTableMetrics.defaultMaxInitialColumnWidth)

        // User resizes email column to 275pt; updating rows must preserve the resized width.
        emailColumn.width = 275
        coordinator.apply(
            columns: columns,
            rows: Array(rows.prefix(10)),
            isEditable: true,
            sortColumn: nil,
            sortAscending: true,
            selectedRows: [],
            scrollToColumn: nil,
            isDark: true,
            onSelectionChange: nil,
            onSortColumn: nil,
            onCommitEdit: nil,
            onFocusCell: nil,
            onDidScrollToColumn: nil,
            contextMenuProvider: nil
        )
        #expect(tableView.tableColumns[2].width == 275)

        // Cell views carry recycling identifiers and render NULL pill vs empty string accurately.
        let nullCell = try #require(
            coordinator.tableView(tableView, viewFor: tableView.tableColumns[3], row: 0) as? MacIDEADataCellView
        )
        #expect(nullCell.identifier == MacIDEADataTableMetrics.dataCellIdentifier)
        #expect(nullCell.isShowingNullPill)
        #expect(!nullCell.isCurrentlyEditing)

        let emptyStringCell = try #require(
            coordinator.tableView(tableView, viewFor: tableView.tableColumns[3], row: 1) as? MacIDEADataCellView
        )
        #expect(!emptyStringCell.isShowingNullPill)
        #expect(emptyStringCell.displayedText == "\"\"")
    }

    @Test
    @MainActor
    func dataTableColumnHeaderClickTogglesNativeSortIndicatorAndCallback() {
        var sortEvents: [(String, Bool)] = []
        let rows = [
            MacIDEADataGridRow(
                rowIndex: 0,
                rowNumberLabel: "1",
                kind: .existing,
                cells: [MacIDEADataGridCell(text: "1"), MacIDEADataGridCell(text: "Ada")]
            )
        ]
        let (_, tableView, coordinator) = makeDataTableHarness(
            columns: ["id", "name"],
            rows: rows,
            onSortColumn: { column, ascending in
                sortEvents.append((column, ascending))
            }
        )

        let nameColumn = tableView.tableColumns[2]
        coordinator.tableView(tableView, didClick: nameColumn)
        #expect(sortEvents.count == 1)
        #expect(sortEvents[0].0 == "name")
        #expect(sortEvents[0].1 == true)
        #expect(tableView.highlightedTableColumn === nameColumn)
        #expect(tableView.indicatorImage(in: nameColumn) != nil)

        // Clicking the same column header again flips to descending.
        coordinator.tableView(tableView, didClick: nameColumn)
        #expect(sortEvents.count == 2)
        #expect(sortEvents[1].0 == "name")
        #expect(sortEvents[1].1 == false)

        // Clicking `#` row-number column toggles select-all / deselect-all without firing a sort event.
        var selectionSnapshots: [Set<Int>] = []
        coordinator.onSelectionChange = { selectionSnapshots.append($0) }
        coordinator.tableView(tableView, didClick: tableView.tableColumns[0])
        #expect(sortEvents.count == 2)
        #expect(tableView.selectedRowIndexes == IndexSet(integer: 0))
        #expect(selectionSnapshots.last == [0])

        // Clicking `#` again deselects all rows.
        coordinator.tableView(tableView, didClick: tableView.tableColumns[0])
        #expect(tableView.selectedRowIndexes.isEmpty)
        #expect(selectionSnapshots.last == [])
    }

    @Test
    @MainActor
    func dataTableSupportsSingleActiveInlineEditAndRejectsReadOnlyOrDeletedRows() throws {
        var committed: [(Int, Int, String)] = []
        let rows = [
            MacIDEADataGridRow(
                rowIndex: 0,
                rowNumberLabel: "1",
                kind: .existing,
                cells: [MacIDEADataGridCell(text: "10"), MacIDEADataGridCell(text: "Alice")]
            ),
            MacIDEADataGridRow(
                rowIndex: 1,
                rowNumberLabel: "2",
                kind: .deleted,
                cells: [MacIDEADataGridCell(text: "11"), MacIDEADataGridCell(text: "Deleted")]
            )
        ]

        // Read-only grid rejects inline edit.
        let (_, readOnlyTable, readOnlyCoordinator) = makeDataTableHarness(
            columns: ["id", "name"],
            rows: rows,
            isEditable: false,
            onCommitEdit: { committed.append(($0, $1, $2)) }
        )
        readOnlyTable.layoutSubtreeIfNeeded()
        #expect(!readOnlyCoordinator.beginInlineEdit(atRow: 0, visualColumn: 2))
        #expect(committed.isEmpty)

        // Editable grid starts a single inline editor on existing row, rejects deleted row.
        let (_, tableView, coordinator) = makeDataTableHarness(
            columns: ["id", "name"],
            rows: rows,
            isEditable: true,
            onCommitEdit: { committed.append(($0, $1, $2)) }
        )
        tableView.layoutSubtreeIfNeeded()
        #expect(!coordinator.beginInlineEdit(atRow: 1, visualColumn: 2))
        #expect(coordinator.beginInlineEdit(atRow: 0, visualColumn: 2))
        #expect(coordinator.activeEditCell == MacIDEADataCellAddress(rowIndex: 0, columnIndex: 1))

        let cellView = try #require(
            tableView.view(atColumn: 2, row: 0, makeIfNecessary: false) as? MacIDEADataCellView
        )
        #expect(cellView.isCurrentlyEditing)

        // Simulate user typing into the active NSTextField and committing.
        let field = try #require(cellView.subviews.compactMap { $0 as? NSTextField }.first)
        field.stringValue = "Alice Updated"
        cellView.commitInlineEdit()

        #expect(!cellView.isCurrentlyEditing)
        #expect(coordinator.activeEditCell == nil)
        #expect(committed.count == 1)
        #expect(committed[0].0 == 0)
        #expect(committed[0].1 == 1)
        #expect(committed[0].2 == "Alice Updated")
    }

    @Test
    @MainActor
    func dataTableNoOpEditPreservesNullAndColumnDefaultsWithoutCorruptingValues() throws {
        var committed: [(Int, Int, String)] = []
        let rows = [
            MacIDEADataGridRow(
                rowIndex: 0,
                rowNumberLabel: "1",
                kind: .existing,
                cells: [
                    MacIDEADataGridCell(text: "1"),
                    .null()
                ]
            ),
            MacIDEADataGridRow(
                rowIndex: 1,
                rowNumberLabel: "+",
                kind: .inserted,
                cells: [
                    MacIDEADataGridCell(text: "Default", isPlaceholder: true),
                    MacIDEADataGridCell(text: "Default", isPlaceholder: true)
                ]
            )
        ]

        let (_, tableView, coordinator) = makeDataTableHarness(
            columns: ["id", "bio"],
            rows: rows,
            isEditable: true,
            onCommitEdit: { committed.append(($0, $1, $2)) }
        )
        tableView.layoutSubtreeIfNeeded()

        // Open NULL cell and accept without typing -> must NOT commit empty string.
        #expect(coordinator.beginInlineEdit(atRow: 0, visualColumn: 2))
        let nullCellView = try #require(
            tableView.view(atColumn: 2, row: 0, makeIfNecessary: false) as? MacIDEADataCellView
        )
        nullCellView.commitInlineEdit()
        #expect(committed.isEmpty)

        // Open inserted row "Default" placeholder and accept without typing -> must NOT commit empty string.
        #expect(coordinator.beginInlineEdit(atRow: 1, visualColumn: 1))
        let defaultCellView = try #require(
            tableView.view(atColumn: 1, row: 1, makeIfNecessary: false) as? MacIDEADataCellView
        )
        defaultCellView.commitInlineEdit()
        #expect(committed.isEmpty)
    }

    @Test
    func queryResultSelectionStaysPinnedToUnderlyingRecordsAcrossSorting() {
        let columns = ["id", "name"]
        let rows: [DatabaseRow] = [
            ["id": .integer(30), "name": .string("Charlie")],
            ["id": .integer(10), "name": .string("Alice")],
            ["id": .integer(20), "name": .string("Bob")]
        ]

        // Initially unsorted: Charlie is at visual index 0 (source index 0).
        let unsorted = DatabaseQueryResultSelectionModel.orderedSourceIndices(
            rows: rows,
            columns: columns,
            sortColumn: nil,
            sortAscending: true
        )
        let selectedSource = DatabaseQueryResultSelectionModel.sourceSelection(
            fromVisualSelection: [0],
            orderedSourceIndices: unsorted
        )
        #expect(selectedSource == [0])

        // Sort ascending by id -> Alice (1), Bob (2), Charlie (0).
        // Charlie's selection must follow source row 0 to visual index 2!
        let ascendingByID = DatabaseQueryResultSelectionModel.orderedSourceIndices(
            rows: rows,
            columns: columns,
            sortColumn: "id",
            sortAscending: true
        )
        #expect(ascendingByID == [1, 2, 0])
        let visualAfterSort = DatabaseQueryResultSelectionModel.visualSelection(
            fromSourceSelection: selectedSource,
            orderedSourceIndices: ascendingByID
        )
        #expect(visualAfterSort == [2])
        #expect(rows[ascendingByID[2]]["name"] == .string("Charlie"))
    }

    @Test
    @MainActor
    func dataTableCopiesSelectedRowsAsTSVRespectingVisualColumnOrder() {
        let rows = [
            MacIDEADataGridRow(
                rowIndex: 0,
                rowNumberLabel: "1",
                kind: .existing,
                cells: [
                    MacIDEADataGridCell(text: "1"),
                    MacIDEADataGridCell(text: "Alpha"),
                    .null()
                ]
            ),
            MacIDEADataGridRow(
                rowIndex: 1,
                rowNumberLabel: "2",
                kind: .existing,
                cells: [
                    MacIDEADataGridCell(text: "2"),
                    MacIDEADataGridCell(text: "Beta"),
                    MacIDEADataGridCell(text: "line1\nline2")
                ]
            ),
            MacIDEADataGridRow(
                rowIndex: 2,
                rowNumberLabel: "3",
                kind: .existing,
                cells: [
                    MacIDEADataGridCell(text: "3"),
                    MacIDEADataGridCell(text: "Gamma\tTab"),
                    MacIDEADataGridCell(text: "ok")
                ]
            )
        ]

        let (_, tableView, coordinator) = makeDataTableHarness(
            columns: ["id", "name", "note"],
            rows: rows
        )
        tableView.selectRowIndexes(IndexSet([0, 2]), byExtendingSelection: false)
        #expect(coordinator.selectedRowsTSV() == "1\tAlpha\tNULL\n3\tGamma Tab\tok")

        // Reorder visual columns: move "note" (index 3) before "name" (index 2).
        tableView.moveColumn(3, toColumn: 2)
        #expect(coordinator.selectedRowsTSV() == "1\tNULL\tAlpha\n3\tok\tGamma Tab")
    }

    // MARK: - P0-5: Dead MarkdownPreview Highlight.js Asset Cleanup

    @Test
    func markdownPreviewBundleExcludesRemovedHighlightJSAssets() throws {
        let directoryURL = try #require(MarkdownPreviewResources.directoryURL)
        #expect(!FileManager.default.fileExists(
            atPath: directoryURL.appendingPathComponent("vendor/highlight.min.js").path
        ))
        #expect(!FileManager.default.fileExists(
            atPath: directoryURL.appendingPathComponent("vendor/highlight-LICENSE").path
        ))
    }
}
