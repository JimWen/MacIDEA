import AppKit
import Combine
import SwiftUI

struct DraggedWorkbenchTool: Equatable {
    let id: WorkbenchToolID
    let defaultZone: WorkbenchDockZone
    let sourceZone: WorkbenchDockZone
    let title: String
    let systemImage: String
    let ideaAssetPath: String?
}

/// Shared geometry for both dock-zone hit-testing and visual drop preview so
/// pointer targeting matches rendered drop targets pixel-for-pixel.
struct WorkbenchDockDropGeometry {
    let sideWidth: CGFloat
    let bottomHeight: CGFloat
    let railInset: CGFloat = 44
    let bottomInset: CGFloat = 28

    init(size: CGSize) {
        self.sideWidth = min(max(size.width * 0.22, 180), 300)
        self.bottomHeight = min(max(size.height * 0.28, 140), 260)
    }

    var leftBoundaryX: CGFloat { railInset + sideWidth }
    func rightBoundaryX(totalWidth: CGFloat) -> CGFloat { totalWidth - railInset - sideWidth }
    var bottomBoundaryY: CGFloat { bottomInset + bottomHeight }
}

/// Isolated observable state for dragging tool window rail icons.
/// Only `WorkbenchDockDropOverlay` subscribes to this object, so pointer
/// movement never invalidates `WorkbenchView` or `EditorAreaView`.
@MainActor
final class WorkbenchToolDragState: ObservableObject {
    @Published private(set) var draggedTool: DraggedWorkbenchTool?
    @Published private(set) var hoveredZone: WorkbenchDockZone?

    func beginDrag(_ tool: DraggedWorkbenchTool) {
        draggedTool = tool
        hoveredZone = tool.sourceZone
    }

    func updateHoveredZone(_ zone: WorkbenchDockZone?) {
        guard hoveredZone != zone else { return }
        hoveredZone = zone
    }

    func endDrag() -> (DraggedWorkbenchTool, WorkbenchDockZone?)? {
        guard let tool = draggedTool else { return nil }
        let target = hoveredZone
        draggedTool = nil
        hoveredZone = nil
        return (tool, target)
    }

    func cancelDrag() {
        draggedTool = nil
        hoveredZone = nil
    }

    /// Resolves which of the 6 perimeter dock zones a window-local point hits.
    /// Uses AppKit window coordinates (origin at bottom-left) derived from
    /// `WorkbenchDockDropGeometry` so hit-testing matches `WorkbenchDockDropOverlay`.
    static func resolveDropZone(
        windowPoint: NSPoint,
        in contentSize: NSSize
    ) -> WorkbenchDockZone? {
        guard contentSize.width > 120, contentSize.height > 120 else { return nil }
        let nx = windowPoint.x / contentSize.width
        let ny = windowPoint.y / contentSize.height
        guard nx >= -0.05, nx <= 1.05, ny >= -0.05, ny <= 1.05 else { return nil }

        let geometry = WorkbenchDockDropGeometry(size: contentSize)
        let midY = contentSize.height * 0.5
        if windowPoint.x <= geometry.leftBoundaryX {
            return windowPoint.y < midY ? .leftBottom : .leftTop
        }
        if windowPoint.x >= geometry.rightBoundaryX(totalWidth: contentSize.width) {
            return windowPoint.y < midY ? .rightBottom : .rightTop
        }
        if windowPoint.y <= geometry.bottomBoundaryY {
            return windowPoint.x < contentSize.width * 0.5 ? .bottomLeft : .bottomRight
        }
        return windowPoint.x < contentSize.width * 0.5 ? .leftTop : .rightTop
    }
}

/// Native AppKit click + drag recognizer for rail buttons using stable screen
/// coordinates and a 6pt dead zone. Short clicks trigger the button action;
/// drags beyond 6pt enter docking preview without redrawing sibling views.
struct WorkbenchToolDragSourceOverlay: NSViewRepresentable {
    let tool: DraggedWorkbenchTool
    let isEnabled: Bool
    let dragState: WorkbenchToolDragState
    let onClick: () -> Void
    let onDrop: (WorkbenchDockZone) -> Void
    let contextMenuItems: () -> [MacIDEAContextMenuItem]

    func makeNSView(context: Context) -> WorkbenchToolDragNSView {
        let view = WorkbenchToolDragNSView()
        updateNSView(view, context: context)
        return view
    }

    func updateNSView(_ view: WorkbenchToolDragNSView, context: Context) {
        view.tool = tool
        view.isInteractionEnabled = isEnabled
        view.dragState = dragState
        view.onClick = onClick
        view.onDrop = onDrop
        view.contextMenuItems = contextMenuItems
    }
}

final class WorkbenchToolDragNSView: NSView {
    private static let dragDeadZonePoints: CGFloat = 6

    var tool: DraggedWorkbenchTool?
    var isInteractionEnabled = true {
        didSet {
            if !isInteractionEnabled {
                cancelActiveDrag()
            }
        }
    }
    weak var dragState: WorkbenchToolDragState?
    var onClick: (() -> Void)?
    var onDrop: ((WorkbenchDockZone) -> Void)?
    var contextMenuItems: (() -> [MacIDEAContextMenuItem])?

    private var mouseDownScreenPoint: NSPoint?
    private var isDraggingTool = false
    private var pushedClosedHandCursor = false

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil {
            cancelActiveDrag()
        }
        super.viewWillMove(toWindow: newWindow)
    }

    override func mouseDown(with event: NSEvent) {
        guard isInteractionEnabled, let window else { return }
        mouseDownScreenPoint = window.convertPoint(toScreen: event.locationInWindow)
        isDraggingTool = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard isInteractionEnabled,
              let window,
              let start = mouseDownScreenPoint,
              let tool else { return }
        let currentScreen = window.convertPoint(toScreen: event.locationInWindow)
        if !isDraggingTool {
            let distance = hypot(currentScreen.x - start.x, currentScreen.y - start.y)
            guard distance >= Self.dragDeadZonePoints else { return }
            isDraggingTool = true
            if !pushedClosedHandCursor {
                NSCursor.closedHand.push()
                pushedClosedHandCursor = true
            }
            dragState?.beginDrag(tool)
        }
        let contentSize = window.contentView?.bounds.size ?? window.frame.size
        let zone = WorkbenchToolDragState.resolveDropZone(
            windowPoint: event.locationInWindow,
            in: contentSize
        )
        dragState?.updateHoveredZone(zone)
    }

    override func mouseUp(with event: NSEvent) {
        let wasDragging = isDraggingTool
        let hadMouseDown = mouseDownScreenPoint != nil
        mouseDownScreenPoint = nil
        isDraggingTool = false
        popClosedHandCursorIfNeeded()

        guard isInteractionEnabled else {
            if wasDragging { dragState?.cancelDrag() }
            return
        }
        if wasDragging {
            if let (_, targetZone) = dragState?.endDrag(), let targetZone {
                onDrop?(targetZone)
            }
        } else if hadMouseDown {
            onClick?()
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        cancelActiveDrag()
        guard let window, let items = contextMenuItems?(), !items.isEmpty else {
            super.rightMouseDown(with: event)
            return
        }
        MacIDEAContextMenuPresenter.shared.show(
            items: items,
            at: window.convertPoint(toScreen: event.locationInWindow),
            appearance: effectiveAppearance,
            locale: .current
        )
    }

    private func cancelActiveDrag() {
        let wasDragging = isDraggingTool
        mouseDownScreenPoint = nil
        isDraggingTool = false
        popClosedHandCursorIfNeeded()
        if wasDragging {
            dragState?.cancelDrag()
        }
    }

    private func popClosedHandCursorIfNeeded() {
        guard pushedClosedHandCursor else { return }
        pushedClosedHandCursor = false
        NSCursor.pop()
    }
}

/// Translucent 6-zone drop overlay shown ONLY while actively dragging a tool icon.
struct WorkbenchDockDropOverlay: View {
    @ObservedObject var dragState: WorkbenchToolDragState

    var body: some View {
        if let dragged = dragState.draggedTool {
            GeometryReader { geometry in
                let dropGeometry = WorkbenchDockDropGeometry(size: geometry.size)
                let sideWidth = dropGeometry.sideWidth
                let bottomHeight = dropGeometry.bottomHeight

                ZStack {
                    Color.black.opacity(0.08)
                        .allowsHitTesting(false)

                    // Left Top & Left Bottom
                    VStack(spacing: 6) {
                        zonePreview(.leftTop, active: dragState.hoveredZone == .leftTop)
                        zonePreview(.leftBottom, active: dragState.hoveredZone == .leftBottom)
                    }
                    .frame(width: sideWidth)
                    .padding(.leading, dropGeometry.railInset)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)

                    // Right Top & Right Bottom
                    VStack(spacing: 6) {
                        zonePreview(.rightTop, active: dragState.hoveredZone == .rightTop)
                        zonePreview(.rightBottom, active: dragState.hoveredZone == .rightBottom)
                    }
                    .frame(width: sideWidth)
                    .padding(.trailing, dropGeometry.railInset)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)

                    // Bottom Left & Bottom Right
                    HStack(spacing: 6) {
                        zonePreview(.bottomLeft, active: dragState.hoveredZone == .bottomLeft)
                        zonePreview(.bottomRight, active: dragState.hoveredZone == .bottomRight)
                    }
                    .frame(height: bottomHeight)
                    .padding(.horizontal, sideWidth + dropGeometry.railInset + 8)
                    .padding(.bottom, dropGeometry.bottomInset)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)

                    // Subtle badge showing which tool is being docked
                    HStack(spacing: 6) {
                        Image(systemName: dragged.systemImage)
                            .font(.system(size: 12, weight: .semibold))
                        Text(LocalizedStringKey(dragged.title))
                            .font(.system(size: 12, weight: .semibold))
                        if let hovered = dragState.hoveredZone {
                            Image(systemName: "arrow.right")
                                .font(.system(size: 10))
                                .foregroundStyle(MacIDEATheme.secondaryText)
                            Text(LocalizedStringKey(hovered.title))
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(MacIDEATheme.accent)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(.ultraThinMaterial)
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(MacIDEATheme.accent.opacity(0.45), lineWidth: 1)
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .padding(.top, 14)
                }
            }
            .allowsHitTesting(false)
            .zIndex(50)
        }
    }

    private func zonePreview(_ zone: WorkbenchDockZone, active: Bool) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8)
                .fill(active ? MacIDEATheme.accent.opacity(0.22) : MacIDEATheme.raised.opacity(0.28))
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(
                    active ? MacIDEATheme.accent : MacIDEATheme.divider.opacity(0.8),
                    style: StrokeStyle(lineWidth: active ? 2 : 1, dash: active ? [] : [5, 4])
                )
            Text(LocalizedStringKey(zone.title))
                .font(.system(size: 11.5, weight: active ? .semibold : .medium))
                .foregroundStyle(active ? MacIDEATheme.primaryText : MacIDEATheme.secondaryText)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
