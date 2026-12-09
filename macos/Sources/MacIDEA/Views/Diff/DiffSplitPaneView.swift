import AppKit
import SwiftUI
import MacIDEAGitModule

/// Pure horizontal scroll bounds for asymmetric left/right diff pane widths so
/// dragging the splitter in either direction never locks out horizontal
/// scrolling on the narrower pane.
struct DiffSplitHorizontalScrollMetrics: Equatable {
    let leftViewportWidth: CGFloat
    let rightViewportWidth: CGFloat
    let leftContentWidth: CGFloat
    let rightContentWidth: CGFloat

    init(
        leftViewportWidth: CGFloat,
        rightViewportWidth: CGFloat,
        totalContentWidth: CGFloat,
        gutterWidth: CGFloat = DiffLayoutMetrics.centerGutterWidth
    ) {
        let clampedLeft = max(0, leftViewportWidth)
        let clampedRight = max(0, rightViewportWidth)
        let singleSideWidth = max(0, (totalContentWidth - gutterWidth) / 2)
        self.leftViewportWidth = clampedLeft
        self.rightViewportWidth = clampedRight
        self.leftContentWidth = max(clampedLeft, singleSideWidth)
        self.rightContentWidth = max(clampedRight, singleSideWidth)
    }

    var leftMaximumOffset: CGFloat { max(0, leftContentWidth - leftViewportWidth) }
    var rightMaximumOffset: CGFloat { max(0, rightContentWidth - rightViewportWidth) }
    var maximumHorizontalOffset: CGFloat { max(leftMaximumOffset, rightMaximumOffset) }

    /// Viewport width of whichever pane currently governs the larger scroll range.
    var governingViewportWidth: CGFloat {
        rightMaximumOffset > leftMaximumOffset ? rightViewportWidth : leftViewportWidth
    }

    /// Content width of whichever pane currently governs the larger scroll range.
    var governingContentWidth: CGFloat {
        rightMaximumOffset > leftMaximumOffset ? rightContentWidth : leftContentWidth
    }
}

/// IDEA-style side-by-side diff whose two code panes advance independently.
/// One-sided changes therefore never manufacture blank source rows; their
/// height difference is explained by the curved transition in the gutter.
struct DiffSplitPaneView<RowOverlay: View>: View {
    let displayRows: [DiffDisplayRow]
    let kinds: [DiffRowKind]
    let fileExtension: String
    let contentWidth: CGFloat
    let viewportWidth: CGFloat
    let minimumHeight: CGFloat
    let highlightsWords: Bool
    let selectedRowIDs: Set<DiffRowID>
    let searchMatchIDs: Set<DiffRowID>
    let currentSearchMatchID: DiffRowID?
    let onExpand: (DiffCollapsedRegion) -> Void
    let rowOverlay: (DiffRow, DiffSide) -> RowOverlay

    @State private var leftPaneWidth: CGFloat?
    @State private var paneDragStart: CGFloat = 0
    @State private var intralineRevision: UInt64 = 0

    init(
        displayRows: [DiffDisplayRow],
        kinds: [DiffRowKind],
        fileExtension: String,
        contentWidth: CGFloat,
        viewportWidth: CGFloat,
        minimumHeight: CGFloat,
        highlightsWords: Bool = true,
        selectedRowIDs: Set<DiffRowID> = [],
        searchMatchIDs: Set<DiffRowID> = [],
        currentSearchMatchID: DiffRowID? = nil,
        onExpand: @escaping (DiffCollapsedRegion) -> Void,
        @ViewBuilder rowOverlay: @escaping (DiffRow, DiffSide) -> RowOverlay
    ) {
        self.displayRows = displayRows
        self.kinds = kinds
        self.fileExtension = fileExtension
        self.contentWidth = contentWidth
        self.viewportWidth = viewportWidth
        self.minimumHeight = minimumHeight
        self.highlightsWords = highlightsWords
        self.selectedRowIDs = selectedRowIDs
        self.searchMatchIDs = searchMatchIDs
        self.currentSearchMatchID = currentSearchMatchID
        self.onExpand = onExpand
        self.rowOverlay = rowOverlay
    }

    var body: some View {
        let layout = DiffSplitLayout.plan(displayRows: displayRows, kinds: kinds)
        let gutterWidth = DiffLayoutMetrics.centerGutterWidth
        let availablePaneWidth = max(0, viewportWidth - gutterWidth)
        let paneViewportWidth = max(
            0,
            min(availablePaneWidth, leftPaneWidth ?? availablePaneWidth / 2)
        )
        let rightPaneViewportWidth = max(0, availablePaneWidth - paneViewportWidth)
        let scrollMetrics = DiffSplitHorizontalScrollMetrics(
            leftViewportWidth: paneViewportWidth,
            rightViewportWidth: rightPaneViewportWidth,
            totalContentWidth: contentWidth,
            gutterWidth: gutterWidth
        )
        let height = max(layout.contentHeight, minimumHeight)

        DiffHorizontalOffsetLayer(
            viewportWidth: viewportWidth,
            paneViewportWidth: scrollMetrics.governingViewportWidth,
            contentWidth: scrollMetrics.governingContentWidth,
            height: height
        ) { horizontalOffset in
            ZStack(alignment: .topLeading) {
                HStack(alignment: .top, spacing: 0) {
                    sideViewport(
                        layout.leftItems,
                        side: .left,
                        viewportWidth: paneViewportWidth,
                        contentWidth: scrollMetrics.leftContentWidth,
                        height: height,
                        horizontalOffset: min(horizontalOffset, scrollMetrics.leftMaximumOffset)
                    )
                    centerGutter
                    sideViewport(
                        layout.rightItems,
                        side: .right,
                        viewportWidth: rightPaneViewportWidth,
                        contentWidth: scrollMetrics.rightContentWidth,
                        height: height,
                        horizontalOffset: min(horizontalOffset, scrollMetrics.rightMaximumOffset)
                    )
                }

                DiffTransitionOverlay(
                    transitions: layout.transitions,
                    leftPaneWidth: paneViewportWidth,
                    rightPaneWidth: rightPaneViewportWidth,
                    contentHeight: height
                )
            }
        }
        .overlay(alignment: .topLeading) {
            SplitHandleView(
                axis: .horizontal,
                showsIdleDivider: false,
                onDragStarted: {
                    paneDragStart = paneViewportWidth
                },
                onDragChanged: { translation in
                    leftPaneWidth = min(
                        max(paneDragStart + translation, 220),
                        max(220, availablePaneWidth - 220)
                    )
                },
                onDragEnded: { translation in
                    leftPaneWidth = min(
                        max(paneDragStart + translation, 220),
                        max(220, availablePaneWidth - 220)
                    )
                }
            )
            .offset(x: paneViewportWidth + gutterWidth / 2 - SplitHandleView.thickness / 2)
            .frame(height: minimumHeight)
        }
        .frame(width: viewportWidth, height: minimumHeight, alignment: .topLeading)
        .task(id: intralineTaskKey) {
            guard highlightsWords, intralineTaskKey.firstUncached != nil else { return }
            let uncached = IntralineDiffHighlighter.uncachedChangedPairs(
                in: displayRows,
                kinds: kinds
            )
            guard !uncached.isEmpty else { return }
            let updated = await Task.detached(priority: .userInitiated) {
                IntralineDiffHighlighter.precomputeBatch(pairs: uncached)
            }.value
            if updated, !Task.isCancelled {
                intralineRevision &+= 1
            }
        }
    }

    private struct IntralinePrecomputeKey: Equatable {
        let highlightsWords: Bool
        let firstUncached: IntralineDiffHighlighter.LinePair?
    }

    private var intralineTaskKey: IntralinePrecomputeKey {
        guard highlightsWords else {
            return IntralinePrecomputeKey(highlightsWords: false, firstUncached: nil)
        }
        return IntralinePrecomputeKey(
            highlightsWords: true,
            firstUncached: IntralineDiffHighlighter.firstUncachedChangedPair(
                in: displayRows,
                kinds: kinds
            )
        )
    }

    private func sideViewport(
        _ items: [DiffSplitLayout.Item],
        side: DiffSide,
        viewportWidth: CGFloat,
        contentWidth: CGFloat,
        height: CGFloat,
        horizontalOffset: CGFloat
    ) -> some View {
        sideColumn(items, side: side, width: contentWidth)
            .offset(x: -horizontalOffset)
            .frame(width: viewportWidth, height: height, alignment: .topLeading)
            .clipped()
            .background(MacIDEATheme.editor)
    }

    private var centerGutter: some View {
        MacIDEATheme.window
            .overlay(alignment: .leading) {
                Rectangle().fill(MacIDEATheme.divider).frame(width: 1)
            }
            .overlay(alignment: .trailing) {
                Rectangle().fill(MacIDEATheme.divider).frame(width: 1)
            }
            .frame(width: DiffLayoutMetrics.centerGutterWidth)
            .frame(maxHeight: .infinity)
    }

    private func sideColumn(
        _ items: [DiffSplitLayout.Item],
        side: DiffSide,
        width: CGFloat
    ) -> some View {
        LazyVStack(spacing: 0) {
            ForEach(items) { item in
                sideItem(item, side: side, width: width)
            }
        }
        .frame(width: width, alignment: .topLeading)
    }

    @ViewBuilder
    private func sideItem(
        _ item: DiffSplitLayout.Item,
        side: DiffSide,
        width: CGFloat
    ) -> some View {
        switch item.displayRow {
        case let .collapsed(region):
            DiffCollapsedBandView(region: region, contentWidth: width) {
                onExpand(region)
            }

        case let .row(row, _):
            let cell = DiffSideRowView(
                row: row,
                kind: item.kind,
                side: side,
                fileExtension: fileExtension,
                highlightsWords: highlightsWords,
                intralineRevision: (highlightsWords && item.kind == .changed) ? intralineRevision : 0,
                isSelectedDifference: selectedRowIDs.contains(row.id),
                isSearchMatch: searchMatchIDs.contains(row.id),
                isCurrentSearchMatch: currentSearchMatchID == row.id
            )
            .equatable()
            .frame(width: width)
            .overlay(alignment: .topTrailing) {
                rowOverlay(row, side)
            }

            if item.isScrollAnchor {
                cell.id(row.id)
            } else {
                cell
            }
        }
    }
}

/// Owns the high-frequency horizontal scroll state below the diff layout
/// owner. Updating the offset therefore does not re-evaluate
/// `DiffSplitLayout.plan` or the pane-resizing state in `DiffSplitPaneView`.
private struct DiffHorizontalOffsetLayer<Content: View>: View {
    let viewportWidth: CGFloat
    let paneViewportWidth: CGFloat
    let contentWidth: CGFloat
    let height: CGFloat
    let content: (CGFloat) -> Content

    @State private var horizontalOffset: CGFloat = 0
    @State private var wheelScheduler = MacIDEADragUpdateScheduler()

    init(
        viewportWidth: CGFloat,
        paneViewportWidth: CGFloat,
        contentWidth: CGFloat,
        height: CGFloat,
        @ViewBuilder content: @escaping (CGFloat) -> Content
    ) {
        self.viewportWidth = viewportWidth
        self.paneViewportWidth = paneViewportWidth
        self.contentWidth = contentWidth
        self.height = height
        self.content = content
    }

    private var maximumHorizontalOffset: CGFloat {
        max(0, contentWidth - paneViewportWidth)
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            ScrollView(.vertical) {
                content(horizontalOffset)
                    .frame(width: viewportWidth, height: height, alignment: .topLeading)
                    .textSelection(.enabled)
            }
            .macideaScrollViewChrome(hideHorizontal: true)

            DiffHorizontalScroller(
                offset: $horizontalOffset,
                viewportWidth: paneViewportWidth,
                contentWidth: contentWidth
            )
        }
        .background {
            DiffHorizontalScrollWheelMonitor { delta in
                // Wheel deltas are incremental, so accumulate onto the in-flight
                // target rather than the last applied offset. minimumChange: 0
                // keeps sub-point wheel steps from being swallowed by the
                // deadband, matching the pre-scheduler behavior.
                let pendingOffset = wheelScheduler.pendingValue ?? horizontalOffset
                wheelScheduler.submit(
                    min(max(pendingOffset + delta, 0), maximumHorizontalOffset),
                    minimumChange: 0
                ) { nextOffset in
                    horizontalOffset = nextOffset
                }
            }
        }
        .onChange(of: maximumHorizontalOffset) { newMaximum in
            wheelScheduler.cancel()
            horizontalOffset = min(horizontalOffset, newMaximum)
        }
        .onDisappear { wheelScheduler.cancel() }
    }
}

extension DiffSplitPaneView where RowOverlay == EmptyView {
    init(
        displayRows: [DiffDisplayRow],
        kinds: [DiffRowKind],
        fileExtension: String,
        contentWidth: CGFloat,
        viewportWidth: CGFloat,
        minimumHeight: CGFloat,
        highlightsWords: Bool = true,
        selectedRowIDs: Set<DiffRowID> = [],
        searchMatchIDs: Set<DiffRowID> = [],
        currentSearchMatchID: DiffRowID? = nil,
        onExpand: @escaping (DiffCollapsedRegion) -> Void
    ) {
        self.init(
            displayRows: displayRows,
            kinds: kinds,
            fileExtension: fileExtension,
            contentWidth: contentWidth,
            viewportWidth: viewportWidth,
            minimumHeight: minimumHeight,
            highlightsWords: highlightsWords,
            selectedRowIDs: selectedRowIDs,
            searchMatchIDs: searchMatchIDs,
            currentSearchMatchID: currentSearchMatchID,
            onExpand: onExpand,
            rowOverlay: { _, _ in EmptyView() }
        )
    }
}

private struct DiffSideRowView: View, Equatable {
    let row: DiffRow
    let kind: DiffRowKind
    let side: DiffSide
    let fileExtension: String
    let highlightsWords: Bool
    let intralineRevision: UInt64
    let isSelectedDifference: Bool
    let isSearchMatch: Bool
    let isCurrentSearchMatch: Bool

    static func == (lhs: DiffSideRowView, rhs: DiffSideRowView) -> Bool {
        let sameSide: Bool
        switch (lhs.side, rhs.side) {
        case (.left, .left), (.right, .right):
            sameSide = true
        default:
            sameSide = false
        }

        return lhs.row.id == rhs.row.id
            && lhs.row.oldLine == rhs.row.oldLine
            && lhs.row.newLine == rhs.row.newLine
            && lhs.row.left == rhs.row.left
            && lhs.row.rightText == rhs.row.rightText
            && lhs.row.kind == rhs.row.kind
            && lhs.kind == rhs.kind
            && sameSide
            && lhs.fileExtension == rhs.fileExtension
            && lhs.highlightsWords == rhs.highlightsWords
            && lhs.intralineRevision == rhs.intralineRevision
            && lhs.isSelectedDifference == rhs.isSelectedDifference
            && lhs.isSearchMatch == rhs.isSearchMatch
            && lhs.isCurrentSearchMatch == rhs.isCurrentSearchMatch
    }

    var body: some View {
        if kind == .information {
            HStack(spacing: 8) {
                Image(systemName: "line.3.horizontal.decrease")
                    .font(.system(size: 10))
                Text(row.left ?? "")
                    .font(.system(size: 11.5, design: .monospaced))
                    .lineLimit(1)
                Spacer()
            }
            .foregroundStyle(MacIDEATheme.diffInformationText)
            .padding(.horizontal, 12)
            .frame(height: DiffLayoutMetrics.informationRowHeight)
            .frame(maxWidth: .infinity)
            .background(MacIDEATheme.diffInformationBackground)
            .overlay(searchMatchOverlay)
        } else {
            HStack(spacing: 0) {
                Text(lineNumber.map(String.init) ?? "")
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(lineNumberColor)
                    .frame(width: DiffLayoutMetrics.lineNumberColumnWidth, alignment: .trailing)
                    .padding(.trailing, DiffLayoutMetrics.lineNumberTrailingPadding)
                    .frame(maxHeight: .infinity)
                    .background(MacIDEATheme.window.opacity(0.62))

                Rectangle()
                    .fill(changeMarkerColor)
                    .frame(width: DiffLayoutMetrics.changeMarkerWidth)

                Text(styledLine)
                .font(.system(size: DiffLayoutMetrics.textFontSize, design: .monospaced))
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, DiffLayoutMetrics.textHorizontalPadding)
            }
            .frame(height: DiffLayoutMetrics.rowHeight)
            .frame(maxWidth: .infinity)
            .background(backgroundColor)
            .overlay(alignment: .leading) {
                if isSelectedDifference {
                    Rectangle().fill(MacIDEATheme.accent).frame(width: 2)
                }
            }
            .overlay(searchMatchOverlay)
        }
    }

    private var styledLine: AttributedString {
        let base = DiffSyntaxHighlighter.styled(
            text,
            comparing: nil,
            fileExtension: fileExtension,
            side: side,
            highlightsWords: false
        )
        guard highlightsWords, kind == .changed else { return base }
        return IntralineDiffHighlighter.applyCachedWordHighlights(
            to: base,
            text: text,
            comparing: otherText,
            side: side
        )
    }

    private var text: String {
        switch side {
        case .left: row.left ?? ""
        case .right: row.rightText ?? ""
        }
    }

    private var otherText: String? {
        switch side {
        case .left: row.rightText
        case .right: row.left
        }
    }

    private var lineNumber: Int? {
        switch side {
        case .left: row.oldLine
        case .right: row.newLine
        }
    }

    private var backgroundColor: Color {
        let selectionBoost = isSelectedDifference ? 0.04 : 0
        let searchBoost = isSearchMatch ? 0.04 : 0
        switch kind {
        case .changed:
            return side == .left
                ? MacIDEATheme.error.opacity(0.22 + selectionBoost + searchBoost)
                : MacIDEATheme.success.opacity(0.24 + selectionBoost + searchBoost)
        case .removal where side == .left:
            return MacIDEATheme.error.opacity(0.27 + selectionBoost + searchBoost)
        case .addition where side == .right:
            return MacIDEATheme.success.opacity(0.27 + selectionBoost + searchBoost)
        default:
            return .clear
        }
    }

    private var changeMarkerColor: Color {
        switch kind {
        case .addition where side == .right:
            return MacIDEATheme.success.opacity(0.72)
        case .removal where side == .left:
            return MacIDEATheme.error.opacity(0.72)
        case .changed:
            return side == .left
                ? MacIDEATheme.error.opacity(0.64)
                : MacIDEATheme.success.opacity(0.64)
        default:
            return .clear
        }
    }

    private var lineNumberColor: Color {
        switch kind {
        case .addition where side == .right: MacIDEATheme.success.opacity(0.75)
        case .removal where side == .left: MacIDEATheme.error.opacity(0.74)
        default: MacIDEATheme.secondaryText.opacity(0.78)
        }
    }

    @ViewBuilder
    private var searchMatchOverlay: some View {
        if isCurrentSearchMatch {
            Rectangle().stroke(Color.yellow.opacity(0.88), lineWidth: 1)
        }
    }
}

struct DiffTransitionOverlayGeometry: Equatable {
    let leftPaneWidth: CGFloat
    let gutterWidth: CGFloat
    let rightPaneWidth: CGFloat
    let contentHeight: CGFloat

    init(
        leftPaneWidth: CGFloat,
        rightPaneWidth: CGFloat,
        contentHeight: CGFloat,
        gutterWidth: CGFloat = DiffLayoutMetrics.centerGutterWidth
    ) {
        self.leftPaneWidth = max(0, leftPaneWidth)
        self.rightPaneWidth = max(0, rightPaneWidth)
        self.contentHeight = max(0, contentHeight)
        self.gutterWidth = max(0, gutterWidth)
    }

    var totalWidth: CGFloat { leftPaneWidth + gutterWidth + rightPaneWidth }
    var gutterStartX: CGFloat { leftPaneWidth }
    var gutterEndX: CGFloat { leftPaneWidth + gutterWidth }
    var markerOffsetX: CGFloat { leftPaneWidth }

    func insertionRuleSpan(for transition: DiffSplitLayout.Transition) -> (fromX: CGFloat, toX: CGFloat)? {
        if transition.isAddition {
            return (0, gutterStartX)
        }
        if transition.isRemoval {
            return (gutterEndX, totalWidth)
        }
        return nil
    }
}

struct DiffTransitionOverlay: View {
    let transitions: [DiffSplitLayout.Transition]
    let leftPaneWidth: CGFloat
    let rightPaneWidth: CGFloat
    let contentHeight: CGFloat

    var geometry: DiffTransitionOverlayGeometry {
        DiffTransitionOverlayGeometry(
            leftPaneWidth: leftPaneWidth,
            rightPaneWidth: rightPaneWidth,
            contentHeight: contentHeight
        )
    }

    var body: some View {
        let layoutGeometry = geometry

        ZStack(alignment: .topLeading) {
            DiffSplitConnectorCanvasView(
                transitions: transitions,
                geometry: layoutGeometry,
                contentHeight: contentHeight
            )

            ForEach(transitions) { transition in
                Image(systemName: transitionSymbol(transition))
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(transitionColor(transition).opacity(0.88))
                    .frame(width: layoutGeometry.gutterWidth, height: 14)
                    .offset(x: layoutGeometry.markerOffsetX, y: transitionMarkerY(transition) - 7)
            }
        }
        .frame(width: layoutGeometry.totalWidth, height: contentHeight, alignment: .topLeading)
        .allowsHitTesting(false)
    }

    private func transitionColor(_ transition: DiffSplitLayout.Transition) -> Color {
        if transition.isRemoval { return MacIDEATheme.error }
        return MacIDEATheme.success
    }

    private func transitionSymbol(_ transition: DiffSplitLayout.Transition) -> String {
        if transition.isAddition { return "chevron.right" }
        if transition.isRemoval { return "chevron.left" }
        return "arrow.left.arrow.right"
    }

    private func transitionMarkerY(_ transition: DiffSplitLayout.Transition) -> CGFloat {
        if transition.isAddition { return transition.leftRange.lowerBound }
        if transition.isRemoval { return transition.rightRange.lowerBound }
        return min(
            (transition.leftRange.lowerBound + transition.leftRange.upperBound) / 2,
            (transition.rightRange.lowerBound + transition.rightRange.upperBound) / 2
        )
    }
}

private struct DiffSplitConnectorCanvasView: NSViewRepresentable {
    let transitions: [DiffSplitLayout.Transition]
    let geometry: DiffTransitionOverlayGeometry
    let contentHeight: CGFloat

    func makeNSView(context: Context) -> DiffSplitConnectorCanvasNSView {
        let view = DiffSplitConnectorCanvasNSView()
        view.update(transitions: transitions, geometry: geometry, contentHeight: contentHeight)
        return view
    }

    func updateNSView(_ nsView: DiffSplitConnectorCanvasNSView, context: Context) {
        nsView.update(transitions: transitions, geometry: geometry, contentHeight: contentHeight)
    }
}

private final class DiffSplitConnectorCanvasNSView: NSView {
    private var transitions: [DiffSplitLayout.Transition] = []
    private var layoutGeometry: DiffTransitionOverlayGeometry?
    private var contentHeight: CGFloat = 0

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }

    func update(
        transitions: [DiffSplitLayout.Transition],
        geometry: DiffTransitionOverlayGeometry,
        contentHeight: CGFloat
    ) {
        self.transitions = transitions
        self.layoutGeometry = geometry
        self.contentHeight = contentHeight
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext,
              let layoutGeometry else { return }

        effectiveAppearance.performAsCurrentDrawingAppearance {
            context.saveGState()
            context.setLineCap(.round)
            context.setLineJoin(.round)

            for transition in transitions {
                let nsColor = NSColor(transition.isRemoval ? MacIDEATheme.error : MacIDEATheme.success)
                let path = connectorPath(
                    transition,
                    leftX: layoutGeometry.gutterStartX,
                    rightX: layoutGeometry.gutterEndX
                )
                context.addPath(path)
                context.setFillColor(nsColor.withAlphaComponent(0.18).cgColor)
                context.fillPath()

                context.addPath(path)
                context.setStrokeColor(nsColor.withAlphaComponent(0.50).cgColor)
                context.setLineWidth(1)
                context.strokePath()

                if let ruleSpan = layoutGeometry.insertionRuleSpan(for: transition) {
                    let y = transition.isAddition
                        ? transition.leftRange.lowerBound
                        : transition.rightRange.lowerBound
                    let clampedY = max(0.5, min(contentHeight - 0.5, y))
                    let ruleColor = NSColor(transition.isAddition ? MacIDEATheme.success : MacIDEATheme.error)
                    context.beginPath()
                    context.move(to: CGPoint(x: ruleSpan.fromX + 4, y: clampedY))
                    context.addLine(to: CGPoint(x: ruleSpan.toX, y: clampedY))
                    context.setStrokeColor(ruleColor.withAlphaComponent(0.66).cgColor)
                    context.setLineWidth(1)
                    context.strokePath()
                }
            }

            context.restoreGState()
        }
    }

    private func connectorPath(
        _ transition: DiffSplitLayout.Transition,
        leftX: CGFloat,
        rightX: CGFloat
    ) -> CGPath {
        let controlX1 = leftX + (rightX - leftX) * 0.42
        let controlX2 = leftX + (rightX - leftX) * 0.58
        let path = CGMutablePath()
        path.move(to: CGPoint(x: leftX, y: transition.leftRange.lowerBound))
        path.addCurve(
            to: CGPoint(x: rightX, y: transition.rightRange.lowerBound),
            control1: CGPoint(x: controlX1, y: transition.leftRange.lowerBound),
            control2: CGPoint(x: controlX2, y: transition.rightRange.lowerBound)
        )
        path.addLine(to: CGPoint(x: rightX, y: transition.rightRange.upperBound))
        path.addCurve(
            to: CGPoint(x: leftX, y: transition.leftRange.upperBound),
            control1: CGPoint(x: controlX2, y: transition.rightRange.upperBound),
            control2: CGPoint(x: controlX1, y: transition.leftRange.upperBound)
        )
        path.closeSubpath()
        return path
    }
}
