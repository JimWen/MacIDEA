import AppKit
import SwiftUI
import UniformTypeIdentifiers
import MacIDEAGitModule
import MacIDEATerminalModule

private let editorTabCoordinateSpaceName = "macidea.editor-tab-strip"

enum EditorDocumentIconResolver {
    static func kind(
        for url: URL,
        resolvedJavaKind: MacIDEAIconKind?
    ) -> MacIDEAIconKind {
        if url.pathExtension.lowercased() == "java", let resolvedJavaKind {
            return resolvedJavaKind
        }
        return MacIDEAIcons.kind(for: url, isDirectory: false)
    }
}

enum DocumentPreviewMode: String, CaseIterable, Identifiable, Equatable {
    case editor
    case split
    case preview

    var id: String { rawValue }

    var title: String {
        switch self {
        case .editor: "Editor"
        case .split: "Editor and Preview"
        case .preview: "Preview"
        }
    }

    var symbolName: String {
        switch self {
        case .editor: "text.alignleft"
        case .split: "rectangle.split.2x1"
        case .preview: "photo"
        }
    }
}

struct EditorAreaView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.controlActiveState) private var controlActiveState
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var accessibilityReduceMotion
    @State private var hoveredTabItem: EditorTabItem?
    @State private var tabDragState = EditorTabDragState.idle
    @State private var tabFrameStore = EditorTabFrameStore()
    @State private var tabDragStartFrames: [EditorTabItem: CGRect] = [:]
    @State private var tabDragOffsetX: CGFloat = 0
    @State private var tabReorderTarget: EditorTabReorderTarget?
    @State private var isTerminalTabBarDropTargeted = false
    @State private var splitDocumentID: UUID?
    @State private var documentPreviewModes: [UUID: DocumentPreviewMode] = [:]
    @State private var markdownScrollPositions: [UUID: MarkdownScrollPosition] = [:]
    @State private var editorViewportStore = EditorViewportStore()
    @State private var warmEditorDocumentIDs: [UUID] = []
    @State private var resolvedJavaDocumentIconKinds: [String: MacIDEAIconKind] = [:]
    @State private var isEmptyEditorDropTargeted = false
    @State private var dismissedLargeFileBannerIDs: Set<UUID> = []

    private static let maxWarmEditorPoolCount = 16
    private static let maxWarmEditorByteCount = 20 * 1024 * 1024
    private static let maxWarmEditorTotalBytes = 128 * 1024 * 1024

    var body: some View {
        let _ = MacIDEASignpost.bodyEvaluated("EditorAreaView")
        ZStack(alignment: .top) {
            Group {
                if model.selectedSidebar == .database {
                    if model.isDatabaseModuleActive {
                        DatabaseWorkspaceView()
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    } else {
                        ProgressView()
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                } else if let comparison = model.activeFileComparison {
                    FileComparisonView(session: comparison)
                } else if let comparison = model.branchComparison {
                    BranchComparisonView(comparison: comparison)
                } else if let commitDiff = model.selectedGitCommitDiffContext {
                    GitCommitDiffReviewView(context: commitDiff)
                } else if let selectedChange = model.selectedChange {
                    DiffReviewView(change: selectedChange)
                } else {
                    VStack(spacing: 0) {
                        if model.editorTabItems.isEmpty {
                            emptyState
                        } else {
                            editorWorkspace
                        }
                    }
                }
            }

            if model.isImplementationChooserVisible {
                LanguageImplementationChooserView()
                    .padding(.top, 48)
                    .padding(.horizontal, 24)
                    .transition(.opacity.combined(with: .scale(scale: 0.98, anchor: .top)))
            }
        }
        .background(model.workbenchBackgroundFeature.hasImage ? Color.clear : MacIDEATheme.editor)
        .background(GoToLineDialogPresenter())
        .onChange(of: model.openDocuments.map(\.id)) { ids in
            if let splitDocumentID, !ids.contains(splitDocumentID) {
                self.splitDocumentID = nil
            }
            let idSet = Set(ids)
            documentPreviewModes = documentPreviewModes.filter { idSet.contains($0.key) }
            markdownScrollPositions = markdownScrollPositions.filter { idSet.contains($0.key) }
            dismissedLargeFileBannerIDs.formIntersection(idSet)
            let openPaths = Set(model.openDocuments.map { $0.url.standardizedFileURL.path })
            resolvedJavaDocumentIconKinds = resolvedJavaDocumentIconKinds.filter { openPaths.contains($0.key) }
            warmEditorDocumentIDs.removeAll { !idSet.contains($0) }
            editorViewportStore.retain(documentIDs: idSet)
            recordWarmEditorDocument(model.activeDocument)
        }
        .onChange(of: model.activeDocumentID) { _ in
            recordWarmEditorDocument(model.activeDocument)
            if let doc = model.activeDocument {
                model.recordRecentOpenedFile(doc.url)
            }
        }
        .onAppear {
            recordWarmEditorDocument(model.activeDocument)
            if let doc = model.activeDocument {
                model.recordRecentOpenedFile(doc.url)
            }
        }
        .onChange(of: model.editorTabItems) { items in
            if let hoveredTabItem, !items.contains(hoveredTabItem) { self.hoveredTabItem = nil }
            isTerminalTabBarDropTargeted = false
            if let draggedItem = tabDragState.draggedItem,
               !items.contains(draggedItem) {
                finishTabDrag()
            }
        }
        .onDisappear {
            hoveredTabItem = nil
            isTerminalTabBarDropTargeted = false
            finishTabDrag()
        }
        .onChange(of: settings.editorTabLayoutMode) { _ in
            finishTabDrag()
        }
        .onChange(of: model.editorSplitRequest) { request in
            guard let request else { return }
            switch request.kind {
            case .splitRight:
                if let activeID = model.activeDocumentID, model.openDocuments.count >= 2 {
                    splitDocumentID = activeID
                } else if let other = model.openDocuments.first(where: { $0.id != model.activeDocumentID }) {
                    splitDocumentID = other.id
                }
            case .closeSplit:
                splitDocumentID = nil
            }
        }
    }

    @ViewBuilder
    private var externalConflictBanner: some View {
        if model.activeEditorTerminalSession == nil,
           let document = model.activeDocument,
           document.hasExternalConflict {
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(MacIDEATheme.warning)
                Text(LocalizedStringKey(document.externalFileMissing ? "This file was deleted outside MacIDEA. Your editor content is preserved." : "This file changed outside MacIDEA while you had unsaved edits."))
                    .font(.system(size: 11.5, weight: .medium))
                Spacer()
                Button(LocalizedStringKey(document.externalFileMissing ? "Allow Recreating File" : "Keep Editor")) { model.keepEditorVersion(of: document) }
                    .buttonStyle(.bordered)
                    .macideaPointer()
                    .controlSize(.small)
                Button("Load Disk Version") { model.loadExternalVersion(of: document) }
                    .disabled(document.externalFileMissing)
                    .buttonStyle(.borderedProminent)
                    .macideaPointer()
                    .tint(MacIDEATheme.warning)
                    .controlSize(.small)
            }
            .foregroundStyle(MacIDEATheme.primaryText)
            .padding(.horizontal, 12)
            .frame(height: 42)
            .background(Color.orange.opacity(0.10))
            Rectangle().fill(MacIDEATheme.warning.opacity(0.35)).frame(height: 1)
        }
    }

    @ViewBuilder
    private var httpFileActionBanner: some View {
        if model.activeEditorTerminalSession == nil,
           let document = model.activeDocument,
           ["http", "rest"].contains(document.url.pathExtension.lowercased()),
           model.isHTTPClientAvailable {
            HStack(spacing: 10) {
                Image(systemName: "network")
                    .foregroundStyle(MacIDEATheme.accent)
                Text(LocalizedStringKey("HTTP Request File"))
                    .font(.system(size: 11.5, weight: .semibold))
                Text(document.url.lastPathComponent)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(MacIDEATheme.secondaryText)
                    .lineLimit(1)
                Spacer()
                Button {
                    model.openHTTPFileInClient(url: document.url, content: document.text)
                } label: {
                    Label(LocalizedStringKey("Open in HTTP Client"), systemImage: "play.fill")
                        .font(.system(size: 11, weight: .medium))
                }
                .buttonStyle(.borderedProminent)
                .tint(MacIDEATheme.accent)
                .controlSize(.small)
                .macideaPointer()
            }
            .foregroundStyle(MacIDEATheme.primaryText)
            .padding(.horizontal, 12)
            .frame(height: 36)
            .background(MacIDEATheme.accent.opacity(0.08))
            Rectangle().fill(MacIDEATheme.divider).frame(height: 1)
        }
    }

    private var tabSelectionColor: Color {
        controlActiveState == .inactive ? MacIDEATheme.secondaryText.opacity(0.6) : MacIDEATheme.tabUnderline
    }

    private var selectedTab: EditorTabItem? {
        if let session = model.activeEditorTerminalSession { return .terminal(session.id) }
        if let media = model.activeMediaDocument { return .media(media.id) }
        return model.activeDocumentID.map(EditorTabItem.document)
    }

    private var editorTabs: some View {
        HStack(alignment: .top, spacing: 0) {
            editorTabLayout
                .frame(maxWidth: .infinity, alignment: .leading)
            EditorOpenTabsMenu(selectedTab: selectedTab)
            if let document = model.activeDocument,
               model.activeEditorTerminalSession == nil,
               (isMarkdownFile(document) || isSVGFile(document) || (isHTMLFile(document) && model.isWebPreviewEnabled)),
               splitDocumentID == nil {
                documentPreviewModePicker
            }
        }
        .frame(minHeight: MacIDEATheme.Metrics.tabHeight, alignment: .top)
        .overlay(alignment: .bottom) {
            Rectangle().fill(MacIDEATheme.divider).frame(height: 1)
        }
        .contentShape(Rectangle())
        .background {
            EditorTabMiddleClickMonitor(hoveredItem: hoveredTabItem) { item in
                closeEditorTab(item)
            }
        }
        .background(
            isTerminalTabBarDropTargeted
                ? MacIDEATheme.accent.opacity(0.08)
                : (model.workbenchBackgroundFeature.hasImage ? Color.clear : MacIDEATheme.editor)
        )
        .onDrop(
            of: [TerminalTabDragPayload.type],
            delegate: EditorTabBarDropDelegate(
                setTargeted: { isTerminalTabBarDropTargeted = $0 },
                updateTarget: { location in
                    updateTerminalTabBarDropTarget(at: location)
                },
                clearTarget: { clearTerminalTabBarDropTarget() },
                resolveTarget: { location in
                    terminalTabBarDropTarget(at: location)
                },
                finish: { finishTabDrag() },
                receiveTerminal: { sessionID, target in
                    guard let target,
                          model.editorTabItems.contains(target.item) else {
                        if !model.editorTerminalSessions.contains(where: { $0.id == sessionID }) {
                            model.moveTerminalToEditor(sessionID)
                        }
                        return
                    }
                    if target.side == .after {
                        model.moveEditorTab(.terminal(sessionID), after: target.item)
                    } else {
                        model.moveEditorTab(.terminal(sessionID), before: target.item)
                    }
                }
            )
        )
    }

    @ViewBuilder
    private var editorTabLayout: some View {
        Group {
            switch settings.editorTabLayoutMode {
            case .singleLine:
                ScrollViewReader { proxy in
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 0) {
                            editorTabItems
                        }
                    }
                    .onChange(of: selectedTab) { tab in
                        if let tab, tabDragState.draggedItem == nil { proxy.scrollTo(tab) }
                    }
                    .onChange(of: model.editorTabItems) { _ in
                        // Opening a file can publish its selection before its tab exists.
                        if let selectedTab, tabDragState.draggedItem == nil {
                            proxy.scrollTo(selectedTab)
                        }
                    }
                    .onAppear {
                        if let selectedTab { proxy.scrollTo(selectedTab) }
                    }
                }
                .frame(height: MacIDEATheme.Metrics.tabHeight)
            case .multipleRows:
                multipleRowsEditorTabLayout
            }
        }
        .coordinateSpace(name: editorTabCoordinateSpaceName)
        .onPreferenceChange(EditorTabFramePreferenceKey.self) { frames in
            guard tabDragState.draggedItem == nil else { return }
            tabFrameStore.update(frames)
        }
        .clipped()
        .animation(tabAnimation, value: model.editorTabItems)
    }

    private var multipleRowsEditorTabLayout: some View {
        EditorTabFlowLayout(horizontalSpacing: 4, verticalSpacing: 2) {
            editorTabItems
        }
        .padding(.horizontal, 2)
        .padding(.vertical, 2)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var editorTabItems: some View {
        // Index once per pass. Scanning `openDocuments` and `terminalSessions`
        // per tab made this quadratic, and it re-runs on every layout pass.
        let documentIndices = Dictionary(
            model.openDocuments.enumerated().map { ($0.element.id, $0.offset) },
            // First match wins, matching the `firstIndex(where:)` this replaces.
            uniquingKeysWith: { first, _ in first }
        )
        let sessionsByID = Dictionary(
            model.terminalSessions.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        ForEach(model.editorTabItems) { item in
            switch item {
            case .document(let documentID):
                if let index = documentIndices[documentID] {
                    editorTab(model.openDocuments[index], at: index)
                        .id(item)
                }
            case .terminal(let sessionID):
                if let session = sessionsByID[sessionID] {
                    editorTerminalTab(session)
                        .id(item)
                }
            case .media(let mediaID):
                if let media = model.openMediaDocuments.first(where: { $0.id == mediaID }) {
                    editorMediaTab(media)
                        .id(item)
                }
            }
        }
    }

    private func editorTab(_ document: EditorDocument, at index: Int) -> some View {
        let tabItem = EditorTabItem.document(document.id)
        let dropSide: EditorTabDropSide? = {
            if tabReorderTarget?.item == tabItem {
                return tabReorderTarget?.side
            }
            guard tabDragState.dropTarget?.documentID == document.id else { return nil }
            return tabDragState.dropTarget?.side
        }()
        let isDragged = tabDragState.draggedItem == tabItem
        let dragSessionID = tabDragState.sessionID
        let dropTargetRevision = tabDragState.dropTargetRevision

        return ZStack(alignment: .leading) {
            if settings.editorTabLayoutMode == .multipleRows {
                editorTabContent(document, dropSide: dropSide)
                    .frame(minWidth: EditorTabFlowLayout.minimumItemWidth, alignment: .leading)
            } else {
                editorTabContent(document, dropSide: dropSide)
            }
        }
        .contentShape(Rectangle())
        .macideaContextMenu {
            editorTabContextMenu(for: document, at: index)
        }
        .onHover { isHovering in
            updateHoveredTab(.document(document.id), isHovering: isHovering)
        }
        .background {
            GeometryReader { geometry in
                Color.clear
                    .contentShape(Rectangle())
                    .onDrop(
                        of: [EditorTabDragPayload.type, TerminalTabDragPayload.type],
                        delegate: EditorTabDropDelegate(
                            draggedItem: tabDragState.draggedItem,
                            targetDocumentID: document.id,
                            targetWidth: geometry.size.width,
                            dragSessionID: dragSessionID,
                            dropTargetRevision: dropTargetRevision,
                            updateTarget: { target, sessionID, revision, settlesDrop in
                                guard tabDragState.sessionID == sessionID,
                                      tabDragState.dropTargetRevision == revision,
                                      let source = tabDragState.draggedItem,
                                      source != .document(target.documentID) else { return }
                                if tabDragState.dropTarget != target {
                                    withAnimation(tabAnimation) {
                                        tabDragState.updateTarget(target)
                                    }
                                }
                                guard settlesDrop else { return }
                                withAnimation(tabAnimation) {
                                    if target.side == .after {
                                        model.moveEditorTab(
                                            source,
                                            after: .document(target.documentID)
                                        )
                                    } else {
                                        model.moveEditorTab(
                                            source,
                                            before: .document(target.documentID)
                                        )
                                    }
                                }
                            },
                            clearTarget: { targetDocumentID, sessionID, revision in
                                guard tabDragState.sessionID == sessionID,
                                      tabDragState.dropTargetRevision == revision,
                                      tabDragState.dropTarget?.documentID == targetDocumentID else { return }
                                withAnimation(tabAnimation) {
                                    _ = tabDragState.clearTarget(
                                        documentID: targetDocumentID,
                                        sessionID: sessionID,
                                        revision: revision
                                    )
                                }
                            },
                            updateTerminalTarget: { target in
                                updateTerminalTabBarDropTarget(target)
                            },
                            clearTerminalTarget: { item in
                                clearTerminalTabBarDropTarget(matching: item)
                            },
                            resolveTerminalSide: { proposedSide in
                                resolveTerminalDropSide(
                                    proposedSide,
                                    target: .document(document.id)
                                )
                            },
                            finish: { finishTabDrag() },
                            receiveTerminal: { sessionID, side in
                                if side == .after {
                                    model.moveEditorTab(
                                        .terminal(sessionID),
                                        after: .document(document.id)
                                    )
                                } else {
                                    model.moveEditorTab(
                                        .terminal(sessionID),
                                        before: .document(document.id)
                                    )
                                }
                            }
                        )
                    )
            }
        }
        .background {
            editorTabFrameReader(for: tabItem)
        }
        .opacity(isDragged ? 0.92 : 1)
        .scaleEffect(isDragged ? 0.99 : 1)
        .offset(x: isDragged ? tabDragOffsetX : 0)
        .zIndex(isDragged ? 1 : 0)
        .animation(tabAnimation, value: isDragged)
    }

    private func editorMediaTab(_ media: MediaDocument) -> some View {
        let isActive = model.activeEditorTerminalSession == nil
            && model.activeMediaDocumentID == media.id
        let tabItem = EditorTabItem.media(media.id)
        let isDragged = tabDragState.draggedItem == tabItem
        let dropSide = tabReorderTarget?.item == tabItem ? tabReorderTarget?.side : nil

        return HStack(spacing: 0) {
            HStack(spacing: 7) {
                Image(systemName: media.kind == .image ? "photo" : "film")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(isActive ? MacIDEATheme.accent : MacIDEATheme.secondaryText)
                Text(media.displayName)
                    .font(.system(size: 12))
                    .foregroundStyle(isActive ? MacIDEATheme.primaryText : MacIDEATheme.secondaryText)
                    .lineLimit(1)
            }
            .padding(.leading, 12)
            .frame(height: MacIDEATheme.Metrics.tabHeight)
            .contentShape(Rectangle())
            .onTapGesture { model.selectMediaDocument(media) }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(media.displayName)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { model.selectMediaDocument(media) }
            .gesture(horizontalTabDragGesture(for: tabItem))
            .macideaPointer()

            Button {
                model.closeMediaDocument(media)
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .semibold))
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
                    .macideaRowHover(cornerRadius: 10)
            }
            .buttonStyle(MacIDEATreeRowButtonStyle())
            .macideaPointer()
            .foregroundStyle(MacIDEATheme.secondaryText)
            .help("Close")
            .accessibilityLabel("Close \(media.displayName)")
            .opacity(isActive || hoveredTabItem == tabItem ? 1 : 0)
            .allowsHitTesting(isActive || hoveredTabItem == tabItem)
            .padding(.trailing, 8)
        }
        .onHover { isHovering in
            updateHoveredTab(tabItem, isHovering: isHovering)
        }
        .background(
            isActive
                ? MacIDEATheme.activeTabBackground
                : (dropSide == nil
                    ? MacIDEATheme.inactiveTabBackground
                    : MacIDEATheme.accent.opacity(0.13))
        )
        .overlay(alignment: .bottom) {
            if isActive { Rectangle().fill(tabSelectionColor).frame(height: MacIDEATheme.Metrics.tabUnderlineHeight) }
        }
        .overlay(alignment: .leading) {
            if dropSide == .some(.before) {
                tabDropInsertionIndicator.padding(.vertical, 5)
            }
        }
        .overlay(alignment: .trailing) {
            if dropSide == .some(.after) {
                tabDropInsertionIndicator.padding(.vertical, 5)
            }
        }
        .background { editorTabFrameReader(for: tabItem) }
        .opacity(isDragged ? 0.92 : 1)
        .scaleEffect(isDragged ? 0.99 : 1)
        .offset(x: isDragged ? tabDragOffsetX : 0)
        .zIndex(isDragged ? 1 : 0)
        .animation(tabAnimation, value: isDragged)
    }

    private func editorTerminalTab(_ session: TerminalSession) -> some View {
        let isActive = model.activeEditorTerminalSession?.id == session.id
        let tabItem = EditorTabItem.terminal(session.id)
        let isDragged = tabDragState.draggedItem == tabItem
        let dropSide = tabReorderTarget?.item == tabItem ? tabReorderTarget?.side : nil

        return HStack(spacing: 0) {
            HStack(spacing: 7) {
                Image(systemName: "terminal")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(isActive ? MacIDEATheme.accent : MacIDEATheme.secondaryText)
                EditorTerminalTabTitle(
                    session: session,
                    fallbackTitle: model.terminalTitle(for: session)
                )
            }
            .foregroundStyle(isActive ? MacIDEATheme.primaryText : MacIDEATheme.secondaryText)
            .padding(.leading, 12)
            .frame(height: MacIDEATheme.Metrics.tabHeight)
            .contentShape(Rectangle())
            .onTapGesture {
                model.selectEditorTerminalSession(session)
                session.focus()
            }
            // Keep a compact native marker for cross-container drops without
            // bringing back the free-floating tab card. The clipped tab strip
            // provides the horizontal snap feedback.
            .onDrag {
                TerminalTabDragPayload.provider(for: session.id)
            } preview: {
                Image(systemName: "terminal")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(MacIDEATheme.accent)
                    .frame(width: 20, height: 20)
                    .background(MacIDEATheme.activeTabBackground)
                    .clipShape(RoundedRectangle(cornerRadius: 4))
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(model.terminalTitle(for: session))
            .accessibilityAddTraits(.isButton)
            .accessibilityAction {
                model.selectEditorTerminalSession(session)
            }
            .macideaPointer()

            Button {
                model.requestCloseTerminalSession(session)
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .semibold))
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
                    .macideaRowHover(cornerRadius: 10)
            }
            .buttonStyle(MacIDEATreeRowButtonStyle())
            .macideaPointer()
            .foregroundStyle(MacIDEATheme.secondaryText)
            .help("Close")
            .accessibilityLabel("Close \(model.terminalTitle(for: session))")
            .opacity(isActive || hoveredTabItem == tabItem ? 1 : 0)
            .allowsHitTesting(isActive || hoveredTabItem == tabItem)
            .padding(.trailing, 8)
        }
        .background(
            isActive
                ? MacIDEATheme.activeTabBackground
                : (dropSide == nil
                    ? MacIDEATheme.inactiveTabBackground
                    : MacIDEATheme.accent.opacity(0.13))
        )
        .overlay(alignment: .bottom) {
            if isActive {
                Rectangle().fill(tabSelectionColor).frame(height: MacIDEATheme.Metrics.tabUnderlineHeight)
            }
        }
        .overlay(alignment: .leading) {
            if dropSide == .some(.before) {
                tabDropInsertionIndicator
                    .padding(.vertical, 5)
            }
        }
        .overlay(alignment: .trailing) {
            if dropSide == .some(.after) {
                tabDropInsertionIndicator
                    .padding(.vertical, 5)
            }
        }
        .background {
            GeometryReader { geometry in
                Color.clear
                    .contentShape(Rectangle())
                    .onDrop(
                        of: [EditorTabDragPayload.type, TerminalTabDragPayload.type],
                        delegate: EditorTerminalTabDropDelegate(
                            draggedItem: tabDragState.draggedItem,
                            targetSessionID: session.id,
                            targetWidth: geometry.size.width,
                            moveItemBefore: { item in
                                model.moveEditorTab(item, before: tabItem)
                            },
                            moveItemAfter: { item in
                                model.moveEditorTab(item, after: tabItem)
                            },
                            moveTerminalBefore: { sourceID in
                                model.moveTerminalToEditor(sourceID, before: session.id)
                            },
                            moveTerminalAfter: { sourceID in
                                model.moveTerminalToEditor(sourceID, after: session.id)
                            },
                            updateTerminalTarget: { target in
                                updateTerminalTabBarDropTarget(target)
                            },
                            clearTerminalTarget: { item in
                                clearTerminalTabBarDropTarget(matching: item)
                            },
                            resolveTerminalSide: { proposedSide in
                                resolveTerminalDropSide(
                                    proposedSide,
                                    target: .terminal(session.id)
                                )
                            },
                            finish: { finishTabDrag() }
                        )
                    )
            }
        }
        .background {
            editorTabFrameReader(for: tabItem)
        }
        .onHover { isHovering in
            updateHoveredTab(tabItem, isHovering: isHovering)
        }
        .macideaContextMenu {
            [
                .action("Interrupt", systemImage: "stop.fill", action: session.interrupt),
                .action("Restart", systemImage: "arrow.clockwise", action: session.restart),
                .action("Clear", systemImage: "eraser", action: session.clear),
                .separator,
                .action("Close", systemImage: "xmark", action: {
                    model.requestCloseTerminalSession(session)
                })
            ]
        }
        .opacity(isDragged ? 0.92 : 1)
        .scaleEffect(isDragged ? 0.99 : 1)
        .offset(x: isDragged ? tabDragOffsetX : 0)
        .zIndex(isDragged ? 1 : 0)
        .animation(tabAnimation, value: isDragged)
    }

    private func editorTabContent(
        _ document: EditorDocument,
        dropSide: EditorTabDropSide? = nil
    ) -> some View {
        let isActive = model.activeEditorTerminalSession == nil
            && model.activeDocumentID == document.id

        let fileTintColor = model.fileColorTint(for: document.url)?
            .backgroundColor(isDark: colorScheme == .dark)
        return HStack(spacing: 0) {
            editorDocumentTabDragSource(document, isActive: isActive)

            Button {
                model.requestCloseDocument(document)
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .semibold))
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
                    .macideaRowHover(cornerRadius: 10)
            }
            .buttonStyle(MacIDEATreeRowButtonStyle())
            .macideaPointer()
            .foregroundStyle(MacIDEATheme.secondaryText)
            .help("Close")
            .accessibilityLabel("Close \(document.displayName)")
            .opacity(isActive || hoveredTabItem == .document(document.id) ? 1 : 0)
            .allowsHitTesting(isActive || hoveredTabItem == .document(document.id))
            .padding(.trailing, 8)
        }
        .background(
            isActive
                ? (fileTintColor ?? MacIDEATheme.activeTabBackground)
                : (dropSide == nil
                    ? (fileTintColor?.opacity(0.65) ?? MacIDEATheme.inactiveTabBackground)
                    : MacIDEATheme.accent.opacity(0.13))
        )
        .overlay(alignment: .bottom) {
            if isActive {
                Rectangle().fill(tabSelectionColor).frame(height: MacIDEATheme.Metrics.tabUnderlineHeight)
            }
        }
        .overlay(alignment: .leading) {
            if dropSide == .some(.before) {
                tabDropInsertionIndicator
                    .padding(.vertical, 5)
            }
        }
        .overlay(alignment: .trailing) {
            if dropSide == .some(.after) {
                tabDropInsertionIndicator
                    .padding(.vertical, 5)
            }
        }
    }

    @ViewBuilder
    private func editorDocumentTabDragSource(
        _ document: EditorDocument,
        isActive: Bool
    ) -> some View {
        let label = HStack(spacing: 7) {
            editorDocumentIcon(document, size: MacIDEATheme.Metrics.tabIconSize)
            editorTabTitle(document)
            EditorTabDirtyIndicator(document: document)
        }
        .foregroundStyle(isActive ? MacIDEATheme.primaryText : MacIDEATheme.secondaryText)
        .padding(.leading, 12)
        .frame(height: MacIDEATheme.Metrics.tabHeight)
        .contentShape(Rectangle())
        .onTapGesture {
            model.selectEditorDocument(document)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(document.displayName)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction {
            model.selectEditorDocument(document)
        }
        .macideaPointer()

        if settings.editorTabLayoutMode == .multipleRows {
            // Native dragging carries the tab between flow-layout rows. The
            // custom single-line gesture intentionally remains horizontal.
            label
                .contentShape(
                    .dragPreview,
                    RoundedRectangle(cornerRadius: MacIDEATheme.Metrics.cornerRadius)
                )
                .onDrag {
                    beginTabDrag(.document(document.id))
                    return EditorTabDragPayload.provider(for: document.id)
                } preview: {
                    editorTabDragPreview(document)
                }
        } else {
            // Keep the drag source on a plain view. On macOS a nested Button
            // can win the mouse gesture before a parent drag gesture starts.
            label.highPriorityGesture(
                horizontalTabDragGesture(for: .document(document.id))
            )
        }
    }

    @ViewBuilder
    private func editorTabTitle(_ document: EditorDocument) -> some View {
        if settings.editorTabLayoutMode == .multipleRows {
            Text(document.displayName)
                .font(.system(size: MacIDEATheme.Metrics.tabFontSize))
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: 240, alignment: .leading)
        } else {
            Text(document.displayName)
                .font(.system(size: MacIDEATheme.Metrics.tabFontSize))
                .lineLimit(1)
        }
    }

    private var tabDropInsertionIndicator: some View {
        Capsule()
            .fill(MacIDEATheme.accent)
            .frame(width: 3)
            .shadow(color: MacIDEATheme.accent.opacity(0.7), radius: 4)
            .transition(.opacity.combined(with: .scale))
    }

    private func editorTabDragPreview(_ document: EditorDocument) -> some View {
        HStack(spacing: 7) {
            editorDocumentIcon(document, size: MacIDEATheme.Metrics.tabIconSize)
                .foregroundStyle(MacIDEATheme.accent)

            Text(document.displayName)
                .font(.system(size: MacIDEATheme.Metrics.tabFontSize, weight: .medium))
                .foregroundStyle(MacIDEATheme.primaryText)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: 240, alignment: .leading)

            if document.isDirty {
                Circle()
                    .fill(MacIDEATheme.primaryText)
                    .frame(width: 6, height: 6)
            }
        }
        .padding(.leading, 12)
        .padding(.trailing, 9)
        .fixedSize(horizontal: true, vertical: false)
        .frame(height: MacIDEATheme.Metrics.tabHeight, alignment: .leading)
        .background(MacIDEATheme.activeTabBackground)
        .clipShape(RoundedRectangle(cornerRadius: MacIDEATheme.Metrics.cornerRadius))
        .shadow(color: .black.opacity(0.42), radius: 10, y: 6)
        .compositingGroup()
    }

    private var tabAnimation: Animation? {
        accessibilityReduceMotion
            ? nil
            : .interactiveSpring(response: 0.22, dampingFraction: 0.86, blendDuration: 0.10)
    }

    private func updateHoveredTab(_ item: EditorTabItem, isHovering: Bool) {
        if isHovering {
            hoveredTabItem = item
        } else if hoveredTabItem == item {
            hoveredTabItem = nil
        }
    }

    private func closeEditorTab(_ item: EditorTabItem) {
        switch item {
        case .document(let documentID):
            guard let document = model.openDocuments.first(where: { $0.id == documentID }) else { return }
            model.requestCloseDocument(document)
        case .terminal(let sessionID):
            guard let session = model.terminalSessions.first(where: { $0.id == sessionID }) else { return }
            model.requestCloseTerminalSession(session)
        case .media(let mediaID):
            guard let media = model.openMediaDocuments.first(where: { $0.id == mediaID }) else { return }
            model.closeMediaDocument(media)
        }
    }

    private func editorTabFrameReader(for item: EditorTabItem) -> some View {
        GeometryReader { geometry in
            Color.clear.preference(
                key: EditorTabFramePreferenceKey.self,
                value: [
                    item: geometry.frame(in: .named(editorTabCoordinateSpaceName))
                ]
            )
        }
    }

    private func horizontalTabDragGesture(for item: EditorTabItem) -> some Gesture {
        DragGesture(
            minimumDistance: 8,
            coordinateSpace: .named(editorTabCoordinateSpaceName)
        )
        .onChanged { value in
            if tabDragState.draggedItem != item {
                beginTabDrag(item)
            }
            updateHorizontalTabDrag(item, translationX: value.translation.width)
        }
        .onEnded { value in
            finishHorizontalTabDrag(item, translationX: value.translation.width)
        }
    }

    private func beginTabDrag(_ item: EditorTabItem) {
        tabDragStartFrames = tabFrameStore.frames
        tabDragOffsetX = 0
        tabReorderTarget = nil
        withAnimation(tabAnimation) {
            tabDragState.begin(item: item)
        }
    }

    private func updateHorizontalTabDrag(
        _ item: EditorTabItem,
        translationX: CGFloat
    ) {
        guard tabDragState.draggedItem == item,
              let plan = horizontalTabDragPlan(for: item, translationX: translationX) else { return }
        tabDragOffsetX = plan.offset
        guard tabReorderTarget != plan.target else { return }
        withAnimation(tabAnimation) {
            tabReorderTarget = plan.target
        }
    }

    private func finishHorizontalTabDrag(
        _ item: EditorTabItem,
        translationX: CGFloat
    ) {
        guard tabDragState.draggedItem == item else {
            finishTabDrag()
            return
        }
        let target = horizontalTabDragPlan(for: item, translationX: translationX)?.target
        withAnimation(tabAnimation) {
            if let target {
                if target.side == .after {
                    model.moveEditorTab(item, after: target.item)
                } else {
                    model.moveEditorTab(item, before: target.item)
                }
            }
            tabDragOffsetX = 0
            tabReorderTarget = nil
            tabDragState.finish()
        }
        tabDragStartFrames = [:]
    }

    private func horizontalTabDragPlan(
        for item: EditorTabItem,
        translationX: CGFloat
    ) -> (offset: CGFloat, target: EditorTabReorderTarget?)? {
        guard let sourceFrame = tabDragStartFrames[item] else { return nil }
        let rowFrames = tabDragStartFrames.filter { _, frame in
            frame.maxY > sourceFrame.minY && frame.minY < sourceFrame.maxY
        }
        guard let rowMinX = rowFrames.values.map(\.minX).min(),
              let rowMaxX = rowFrames.values.map(\.maxX).max() else { return nil }

        let offset = min(
            max(translationX, rowMinX - sourceFrame.minX),
            rowMaxX - sourceFrame.maxX
        )
        let candidates = rowFrames.filter { $0.key != item }
        let target: EditorTabReorderTarget?

        if offset > 0 {
            let probeX = sourceFrame.maxX + offset
            target = candidates
                .filter { _, frame in
                    frame.midX > sourceFrame.midX
                        && probeX > frame.midX
                            + frame.width * EditorTabDropGeometry.hoverDeadZoneRatio
                }
                .max { $0.value.midX < $1.value.midX }
                .map { EditorTabReorderTarget(item: $0.key, side: .after) }
        } else if offset < 0 {
            let probeX = sourceFrame.minX + offset
            target = candidates
                .filter { _, frame in
                    frame.midX < sourceFrame.midX
                        && probeX < frame.midX
                            - frame.width * EditorTabDropGeometry.hoverDeadZoneRatio
                }
                .min { $0.value.midX < $1.value.midX }
                .map { EditorTabReorderTarget(item: $0.key, side: .before) }
        } else {
            target = nil
        }

        return (offset, target)
    }

    private func updateTerminalTabBarDropTarget(at location: CGPoint) {
        guard let target = terminalTabBarDropTarget(at: location) else {
            clearTerminalTabBarDropTarget()
            return
        }
        updateTerminalTabBarDropTarget(target)
    }

    private func terminalTabBarDropTarget(at location: CGPoint) -> EditorTabReorderTarget? {
        let activeTerminalItem = TerminalTabDragPayload.activeSessionID.map {
            EditorTabItem.terminal($0)
        }
        if let activeTerminalItem,
           let sourceFrame = tabFrameStore[activeTerminalItem],
           sourceFrame.contains(location) {
            return nil
        }
        let candidates = tabFrameStore.frames.filter { item, _ in
            item != tabDragState.draggedItem && item != activeTerminalItem
        }
        guard let nearest = candidates.min(by: { lhs, rhs in
            tabDropDistance(from: location, to: lhs.value)
                < tabDropDistance(from: location, to: rhs.value)
        }) else { return nil }

        let frame = nearest.value
        let side: EditorTabDropSide
        if let activeTerminalItem,
           let sourceIndex = model.editorTabItems.firstIndex(of: activeTerminalItem),
           let targetIndex = model.editorTabItems.firstIndex(of: nearest.key) {
            side = targetIndex < sourceIndex ? .before : .after
        } else if location.x <= frame.minX {
            side = .before
        } else if location.x >= frame.maxX {
            side = .after
        } else {
            side = EditorTabDropGeometry.finalSide(
                locationX: location.x - frame.minX,
                width: frame.width
            )
        }
        return EditorTabReorderTarget(item: nearest.key, side: side)
    }

    private func updateTerminalTabBarDropTarget(_ target: EditorTabReorderTarget) {
        guard tabReorderTarget != target else { return }
        withAnimation(tabAnimation) {
            tabReorderTarget = target
        }
    }

    private func resolveTerminalDropSide(
        _ proposedSide: EditorTabDropSide,
        target: EditorTabItem
    ) -> EditorTabDropSide {
        guard let sessionID = TerminalTabDragPayload.activeSessionID,
              let sourceIndex = model.editorTabItems.firstIndex(of: .terminal(sessionID)),
              let targetIndex = model.editorTabItems.firstIndex(of: target) else {
            return proposedSide
        }
        return targetIndex < sourceIndex ? .before : .after
    }

    private func tabDropDistance(from location: CGPoint, to frame: CGRect) -> CGFloat {
        let horizontalDistance = max(
            max(frame.minX - location.x, location.x - frame.maxX),
            0
        )
        let verticalDistance = max(
            max(frame.minY - location.y, location.y - frame.maxY),
            0
        )
        return horizontalDistance * horizontalDistance + verticalDistance * verticalDistance
    }

    private func clearTerminalTabBarDropTarget(matching item: EditorTabItem? = nil) {
        guard let currentTarget = tabReorderTarget,
              item == nil || currentTarget.item == item else { return }
        withAnimation(tabAnimation) {
            tabReorderTarget = nil
        }
    }

    private func finishTabDrag() {
        guard tabDragState != .idle
            || tabReorderTarget != nil
            || tabDragOffsetX != 0 else { return }
        withAnimation(tabAnimation) {
            tabDragOffsetX = 0
            tabReorderTarget = nil
            tabDragState.finish()
        }
        tabDragStartFrames = [:]
    }

    private var documentPreviewModePicker: some View {
        HStack(spacing: 2) {
            ForEach(DocumentPreviewMode.allCases) { mode in
                let isSelected = selectedDocumentPreviewMode == mode
                Button {
                    selectDocumentPreviewMode(mode)
                } label: {
                    Image(systemName: mode.symbolName)
                        .font(.system(size: MacIDEATheme.Metrics.toolbarIconSize))
                        .foregroundStyle(MacIDEATheme.secondaryText)
                        .frame(width: 24, height: 24)
                        .macideaRowHover(isActive: isSelected, cornerRadius: 4,
                            activeBackground: MacIDEATheme.hoverBackground)
                }
                .buttonStyle(.plain)
                .macideaPointer()
                .help(mode.title)
                .accessibilityLabel(mode.title)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(.horizontal, 6)
        .frame(height: MacIDEATheme.Metrics.tabHeight)
    }

    private var selectedDocumentPreviewMode: DocumentPreviewMode {
        guard let document = model.activeDocument else { return .editor }
        return documentPreviewModes[document.id] ?? (isSVGFile(document) ? .split : .editor)
    }

    private func selectDocumentPreviewMode(_ mode: DocumentPreviewMode) {
        guard let document = model.activeDocument else { return }
        documentPreviewModes[document.id] = mode
    }

    private func isSVGFile(_ document: EditorDocument) -> Bool {
        document.url.pathExtension.lowercased() == "svg"
    }

    private func isHTMLFile(_ document: EditorDocument) -> Bool {
        WebLanguageScope.isHTMLPreviewable(document.url)
    }

    private func isMarkdownFile(_ document: EditorDocument) -> Bool {
        ["md", "markdown"].contains(document.url.pathExtension.lowercased())
    }

    private var editorWorkspace: some View {
        VStack(spacing: 0) {
            editorTabs

            if model.activeEditorTerminalSession == nil,
               model.activeMediaDocument == nil,
               let splitDocumentID,
               let splitDocument = model.openDocuments.first(where: { $0.id == splitDocumentID }) {
                HStack(spacing: 0) {
                    editorPane(model.activeDocument)
                    editorPane(splitDocument, showsHeader: true)
                }
            } else {
                externalConflictBanner
                httpFileActionBanner
                activeEditor
            }
        }
    }

    @ViewBuilder
    private func editorPane(
        _ document: EditorDocument?,
        showsHeader: Bool = false
    ) -> some View {
        VStack(spacing: 0) {
            if showsHeader, let document {
                HStack(spacing: 7) {
                    editorDocumentIcon(document, size: MacIDEATheme.Metrics.tabIconSize)
                    Text(document.displayName)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(MacIDEATheme.primaryText)
                        .lineLimit(1)
                    Spacer()
                    Button {
                        splitDocumentID = nil
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 9, weight: .semibold))
                    }
                    .macideaIconButton()
                    .help("Close split")
                }
                .padding(.horizontal, 10)
                .frame(height: 30)
                .background(MacIDEATheme.toolHeader)
            }

            if let document {
                CodeEditorView(
                    document: document,
                    shouldFocus: !showsHeader && document.id == model.activeDocumentID,
                    viewportStore: editorViewportStore
                )
                    .id(document.id)
                    .clipped()
            } else {
                emptyState
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func editorDocumentIcon(
        _ document: EditorDocument,
        size: CGFloat
    ) -> some View {
        let path = document.url.standardizedFileURL.path
        let resolvedKind = resolvedJavaDocumentIconKinds[path]
        return MacIDEAIcon(
            kind: EditorDocumentIconResolver.kind(
                for: document.url,
                resolvedJavaKind: resolvedKind
            ),
            size: size
        )
        .task(id: path) {
            guard document.url.pathExtension.lowercased() == "java",
                  resolvedKind == nil else { return }
            let kind = await model.javaIconKind(for: document.url)
            guard !Task.isCancelled, let kind else { return }
            resolvedJavaDocumentIconKinds[path] = kind
        }
    }

    private func editorTabContextMenu(
        for document: EditorDocument,
        at index: Int
    ) -> [MacIDEAContextMenuItem] {
        var items: [MacIDEAContextMenuItem] = [
            .action("Close", action: { model.requestCloseDocument(document) }),
            .action(
                "Open in Right Split",
                isEnabled: model.openDocuments.count >= 2,
                action: { splitDocumentID = document.id }
            ),
            .action(
                "Close Other Tabs",
                isEnabled: model.openDocuments.count > 1,
                action: {
                    model.requestCloseDocuments(
                        model.openDocuments.filter { $0.id != document.id },
                        preferredDocumentID: document.id
                    )
                }
            ),
            .action(
                "Close Tabs to the Left",
                isEnabled: index > 0,
                action: {
                    model.requestCloseDocuments(
                        Array(model.openDocuments.prefix(index)),
                        preferredDocumentID: document.id
                    )
                }
            ),
            .action(
                "Close Tabs to the Right",
                isEnabled: index < model.openDocuments.count - 1,
                action: {
                    model.requestCloseDocuments(
                        Array(model.openDocuments.dropFirst(index + 1)),
                        preferredDocumentID: document.id
                    )
                }
            ),
            .action(
                "Close Unmodified Tabs",
                action: {
                    model.requestCloseDocuments(
                        model.openDocuments.filter { !$0.isDirty },
                        preferredDocumentID: document.id
                    )
                }
            ),
            .action("Close All Tabs", action: { model.requestCloseDocuments(model.openDocuments) }),
            .separator,
            .submenu("Copy Path / Reference", items: [
                .action("Absolute Path", systemImage: "doc.on.doc", action: {
                    model.copyProjectItemReference(document.url, kind: .absolutePath)
                }),
                .action("Path From Content Root", action: {
                    model.copyProjectItemReference(document.url, kind: .relativePath)
                }),
                .action("File Name", action: {
                    model.copyProjectItemReference(document.url, kind: .fileName)
                }),
                .action("Path with Line Number", action: {
                    let line = model.editorCaret?.url.standardizedFileURL == document.url.standardizedFileURL
                        ? (model.editorCaret?.line ?? 1)
                        : 1
                    model.copyProjectItemReference(document.url, kind: .pathWithLine(line))
                })
            ])
        ]

        var compareItems: [MacIDEAContextMenuItem] = [
            .action("Compare With Clipboard", systemImage: "doc.on.clipboard", action: {
                Task { await model.compareFileWithClipboard(document.url) }
            }),
            .action("Compare With…", systemImage: "arrow.left.arrow.right", action: {
                Task { await model.compareFileWithChosenFile(document.url) }
            })
        ]
        if let pending = model.pendingCompareFileURL,
           pending != document.url.standardizedFileURL {
            compareItems.append(
                .action("Compare with '\(pending.lastPathComponent)'", systemImage: "square.split.2x1", action: {
                    Task { await model.compareWithSelectedFile(document.url) }
                })
            )
        }
        compareItems.append(
            .action("Select for Compare", systemImage: "pin", action: {
                model.selectFileForCompare(document.url)
            })
        )
        items.append(.submenu("Compare", items: compareItems))

        if model.gitRepositoryRoot != nil {
            let change = model.gitTreeStatusProjection.change(relativePath: document.url.standardizedFileURL.path)
            var gitItems: [MacIDEAContextMenuItem] = [
                .action("Commit…", systemImage: "checkmark.circle", action: {
                    Task { await model.commitProjectItem(document.url) }
                })
            ]
            if let change {
                gitItems.append(
                    .action("Show Git Diff", systemImage: "arrow.triangle.branch", action: {
                        model.selectChange(change)
                    })
                )
            }
            gitItems += [
                .action("Show History", systemImage: "clock", action: {
                    Task { await model.showGitHistory(for: document.url) }
                }),
                .action(
                    "Annotate with Git Blame",
                    systemImage: "person.text.rectangle",
                    shortcut: model.blameVisibleURL == document.url.standardizedFileURL ? "✓" : nil,
                    action: { model.toggleBlame(for: document.url) }
                )
            ]
            if change != nil {
                gitItems.append(.separator)
                gitItems.append(
                    .action("Rollback…", systemImage: "arrow.uturn.backward", role: .destructive, action: {
                        model.requestRollbackProjectItem(document.url)
                    })
                )
            }
            items.append(.submenu("Git", items: gitItems))
        }

        if model.canRevealInProjectTree(document.url) {
            items.append(
                .action("Reveal in Project Tree", action: {
                    model.activeDocumentID = document.id
                    model.revealInProjectTree(document.url)
                })
            )
        }
        items += [
            .submenu("Open In", items: [
                .action("Finder", systemImage: "folder", action: { model.revealProjectItemInFinder(document.url) }),
                .action("Terminal", systemImage: "terminal", action: { model.openTerminal(at: document.url) })
            ]),
            .action("Local History…", systemImage: "clock.arrow.circlepath", action: { model.showLocalHistory(for: document.url) }),
            .action("Reload from Disk", systemImage: "arrow.clockwise", action: {
                Task { await model.reloadFileFromDisk(document.url) }
            }),
            .separator,
            .action("Rename…", action: { model.requestRenameProjectItem(at: document.url) })
        ]
        return items
    }

    @ViewBuilder
    private var activeEditor: some View {
        if let session = model.activeEditorTerminalSession {
            TerminalSurfaceView(session: session)
                .id(session.id)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(8)
                .background(model.workbenchBackgroundFeature.hasImage ? Color.clear : MacIDEATheme.editor)
        } else if let media = model.activeMediaDocument {
            MediaViewerView(media: media)
                .id(media.id)
        } else if let document = model.activeDocument {
            if isSVGFile(document) {
                switch documentPreviewModes[document.id] ?? .split {
                case .editor:
                    editorWithFindBar(document)
                case .split:
                    SVGEditorSplitView(editor: editorWithFindBar(document), document: document)
                case .preview:
                    SVGPreviewView(document: document)
                }
            } else if case let .virtualized(handle, byteCount, lineCount) = document.documentTier {
                VirtualizedCodeView(
                    document: document,
                    handle: handle,
                    byteCount: byteCount,
                    lineCount: lineCount
                )
                .id(document.id)
            } else if isMarkdownFile(document) {
                switch documentPreviewModes[document.id] ?? .editor {
                case .editor:
                    warmPooledCodeEditor(activeDocument: document)
                case .split:
                    let scrollPosition = markdownScrollPosition(for: document)
                    SourcePreviewSplitView(
                        editor: editorWithFindBar(document, markdownScrollPosition: scrollPosition),
                        preview: MarkdownPreviewView(
                            document: document,
                            scrollPosition: scrollPosition
                        )
                    )
                case .preview:
                    MarkdownPreviewView(document: document)
                }
            } else if isHTMLFile(document) && model.isWebPreviewEnabled {
                switch documentPreviewModes[document.id] ?? .editor {
                case .editor:
                    editorWithFindBar(document)
                case .split:
                    SourcePreviewSplitView(
                        editor: editorWithFindBar(document),
                        preview: HTMLPreviewView(document: document)
                    )
                case .preview:
                    HTMLPreviewView(document: document)
                }
            } else {
                warmPooledCodeEditor(activeDocument: document)
            }
        } else {
            emptyState
        }
    }

    private func usesWarmPlainCodePool(_ document: EditorDocument) -> Bool {
        if document.documentTier.isVirtualized {
            return false
        }
        if isSVGFile(document) || isHTMLFile(document) {
            return false
        }
        if isMarkdownFile(document) {
            return (documentPreviewModes[document.id] ?? .editor) == .editor
        }
        return true
    }

    private func recordWarmEditorDocument(_ document: EditorDocument?) {
        guard let document,
              usesWarmPlainCodePool(document),
              document.text.utf8.count <= Self.maxWarmEditorByteCount else {
            return
        }
        warmEditorDocumentIDs.removeAll { $0 == document.id }
        warmEditorDocumentIDs.append(document.id)
        if warmEditorDocumentIDs.count > Self.maxWarmEditorPoolCount {
            warmEditorDocumentIDs.removeFirst(warmEditorDocumentIDs.count - Self.maxWarmEditorPoolCount)
        }
        // Memory-budgeted eviction: keep total cached UTF-8 bytes <= 16 MiB
        // (TextKit 1 + AppKit layers amplify raw UTF-8 by ~10x) while always
        // retaining the active document.
        let docsByID = Dictionary(uniqueKeysWithValues: model.openDocuments.map { ($0.id, $0) })
        var totalBytes = warmEditorDocumentIDs.reduce(0) { partial, id in
            partial + (docsByID[id]?.text.utf8.count ?? 0)
        }
        while totalBytes > Self.maxWarmEditorTotalBytes && warmEditorDocumentIDs.count > 1 {
            let evictedID = warmEditorDocumentIDs.removeFirst()
            totalBytes -= docsByID[evictedID]?.text.utf8.count ?? 0
        }
    }

    private func warmPooledDocuments(activeDocument: EditorDocument) -> [EditorDocument] {
        var pooledIDs = Set(warmEditorDocumentIDs)
        pooledIDs.insert(activeDocument.id)
        if let splitDocumentID {
            pooledIDs.remove(splitDocumentID)
        }
        var documents = model.openDocuments.filter { doc in
            pooledIDs.contains(doc.id)
                && usesWarmPlainCodePool(doc)
                && (doc.id == activeDocument.id || doc.text.utf8.count <= Self.maxWarmEditorByteCount)
        }
        if !documents.contains(where: { $0.id == activeDocument.id }) {
            documents.append(activeDocument)
        }
        return documents
    }

    private func warmPooledCodeEditor(activeDocument: EditorDocument) -> some View {
        let pooledDocuments = warmPooledDocuments(activeDocument: activeDocument)
        return VStack(spacing: 0) {
            if case let .fastNative(byteCount, lineCount, maxLineLength) = activeDocument.documentTier,
               !dismissedLargeFileBannerIDs.contains(activeDocument.id) {
                fastLargeFileBanner(
                    documentID: activeDocument.id,
                    byteCount: byteCount,
                    lineCount: lineCount,
                    maxLineLength: maxLineLength
                )
            }
            ZStack {
                ForEach(pooledDocuments, id: \.id) { pooledDocument in
                    let isActive = pooledDocument.id == activeDocument.id
                    CodeEditorView(
                        document: pooledDocument,
                        shouldFocus: isActive,
                        isActiveInPane: isActive,
                        viewportStore: editorViewportStore
                    )
                    .id(pooledDocument.id)
                    .clipped()
                    .opacity(isActive ? 1 : 0)
                    .allowsHitTesting(isActive)
                    .accessibilityHidden(!isActive)
                    .zIndex(isActive ? 1 : 0)
                }
            }
            .overlay(alignment: .top) {
                VStack(spacing: 0) {
                    FindBarOverlay()
                    InlineAIEditOverlay(feature: model.inlineAIEditFeature)
                }
            }
            .overlay(alignment: .topTrailing) {
                HStack(spacing: 6) {
                    if isHTMLFile(activeDocument) {
                        HTMLBrowserFloatingBar(
                            document: activeDocument,
                            previewMode: documentPreviewModes[activeDocument.id] ?? .editor,
                            onToggleBuiltInPreview: {
                                let current = documentPreviewModes[activeDocument.id] ?? .editor
                                documentPreviewModes[activeDocument.id] = current == .editor ? .split : .editor
                            }
                        )
                    }
                    EditorSoftWrapToggle()
                }
                .padding(.top, 8)
                .padding(.trailing, 10)
            }
        }
    }

    private func fastLargeFileBanner(
        documentID: UUID,
        byteCount: Int,
        lineCount: Int,
        maxLineLength: Int
    ) -> some View {
        let sizeMB = Double(byteCount) / (1024.0 * 1024.0)
        return HStack(spacing: 8) {
            Image(systemName: "gauge.with.needle.fill")
                .font(.system(size: 11.5))
                .foregroundStyle(Color.orange)
            Text(
                String(
                    format: "Fast Large-File Mode (%.1f MB, %d lines, max line %d B) — LSP, folding, and soft wrap paused for responsiveness.",
                    sizeMB,
                    lineCount,
                    maxLineLength
                )
            )
            .font(.system(size: 11.5))
            .foregroundStyle(MacIDEATheme.primaryText)
            .lineLimit(1)
            .truncationMode(.tail)
            Spacer(minLength: 8)
            Button(action: { dismissedLargeFileBannerIDs.insert(documentID) }) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(MacIDEATheme.secondaryText)
            }
            .buttonStyle(.plain)
            .help("Dismiss")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Color.orange.opacity(0.11))
        .overlay(alignment: .bottom) {
            Rectangle().fill(MacIDEATheme.divider).frame(height: 1)
        }
    }

    private func editorWithFindBar(
        _ document: EditorDocument,
        markdownScrollPosition: Binding<MarkdownScrollPosition>? = nil
    ) -> some View {
        codeEditor(document, markdownScrollPosition: markdownScrollPosition)
            .overlay(alignment: .top) {
                VStack(spacing: 0) {
                    FindBarOverlay()
                    InlineAIEditOverlay(feature: model.inlineAIEditFeature)
                }
            }
            .overlay(alignment: .topTrailing) {
                HStack(spacing: 6) {
                    if isHTMLFile(document) {
                        HTMLBrowserFloatingBar(
                            document: document,
                            previewMode: documentPreviewModes[document.id] ?? .editor,
                            onToggleBuiltInPreview: {
                                let current = documentPreviewModes[document.id] ?? .editor
                                documentPreviewModes[document.id] = current == .editor ? .split : .editor
                            }
                        )
                    }
                    EditorSoftWrapToggle()
                }
                .padding(.top, 8)
                .padding(.trailing, 10)
            }
    }

    private func codeEditor(
        _ document: EditorDocument,
        markdownScrollPosition: Binding<MarkdownScrollPosition>? = nil
    ) -> some View {
        CodeEditorView(
            document: document,
            shouldFocus: true,
            markdownScrollPosition: markdownScrollPosition,
            viewportStore: editorViewportStore
        )
        .id(document.id)
        .clipped()
    }

    private func markdownScrollPosition(for document: EditorDocument) -> Binding<MarkdownScrollPosition> {
        Binding(
            get: { markdownScrollPositions[document.id] ?? MarkdownScrollPosition() },
            set: { markdownScrollPositions[document.id] = $0 }
        )
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 14) {
            emptyShortcutRow(
                title: "Go to Type",
                shortcut: model.keyboardShortcutFeature.displayText(for: "go-to-type") ?? "⌘O"
            ) {
                model.openSearchEverywhere(scope: .classes)
            }
            emptyShortcutRow(
                title: "Go to File",
                shortcut: model.keyboardShortcutFeature.displayText(for: "go-to-file") ?? "⇧⌘O"
            ) {
                model.openSearchEverywhere(scope: .files)
            }
            emptyShortcutRow(
                title: "Recent Files",
                shortcut: model.keyboardShortcutFeature.displayText(for: "recent-files") ?? "⌘E"
            ) {
                model.toggleRecentFiles()
            }
            emptyShortcutRow(
                title: "Switch View or Keymap",
                shortcut: model.keyboardShortcutFeature.displayText(for: "quick-switch-scheme") ?? "⌃`"
            ) {
                model.toggleQuickSwitchScheme()
            }
            emptyShortcutRow(
                title: "Search Everywhere",
                shortcut: model.keyboardShortcutFeature.displayText(for: "search-everywhere") ?? "⇧ ⇧"
            ) {
                model.openSearchEverywhere(scope: .all)
            }
            HStack(spacing: 12) {
                Text("Drop files here to open")
                    .font(.system(size: 14, weight: .regular))
                    .foregroundStyle(
                        isEmptyEditorDropTargeted ? MacIDEATheme.accent : MacIDEATheme.secondaryText
                    )
            }
            .padding(.top, 2)
        }
        .padding(32)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(
                    isEmptyEditorDropTargeted ? MacIDEATheme.accent : Color.clear,
                    style: StrokeStyle(lineWidth: 1.5, dash: [6, 4])
                )
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .onDrop(of: [.fileURL], isTargeted: $isEmptyEditorDropTargeted) { providers in
            handleDroppedFileProviders(providers)
        }
    }

    private func emptyShortcutRow(
        title: LocalizedStringKey,
        shortcut: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Text(title)
                    .font(.system(size: 14, weight: .regular))
                    .foregroundStyle(MacIDEATheme.secondaryText)
                Text(shortcut)
                    .font(.system(size: 13.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(MacIDEATheme.tertiaryText)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .macideaPointer()
    }

    private func handleDroppedFileProviders(_ providers: [NSItemProvider]) -> Bool {
        let matching = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        guard !matching.isEmpty else { return false }
        for provider in matching {
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                let resolvedURL: URL?
                if let data = item as? Data {
                    resolvedURL = URL(dataRepresentation: data, relativeTo: nil)
                } else if let url = item as? URL {
                    resolvedURL = url
                } else if let path = item as? String {
                    resolvedURL = URL(fileURLWithPath: path)
                } else {
                    resolvedURL = nil
                }
                guard let resolvedURL else { return }
                Task { @MainActor in
                    model.openDroppedFiles([resolvedURL])
                }
            }
        }
        return true
    }

}

private struct EditorTabFramePreferenceKey: PreferenceKey {
    static let defaultValue: [EditorTabItem: CGRect] = [:]

    static func reduce(
        value: inout [EditorTabItem: CGRect],
        nextValue: () -> [EditorTabItem: CGRect]
    ) {
        value.merge(nextValue()) { _, next in next }
    }
}

private struct EditorTabBarDropDelegate: DropDelegate {
    let setTargeted: (Bool) -> Void
    let updateTarget: (CGPoint) -> Void
    let clearTarget: () -> Void
    let resolveTarget: (CGPoint) -> EditorTabReorderTarget?
    let finish: () -> Void
    let receiveTerminal: @MainActor (UUID, EditorTabReorderTarget?) -> Void

    func dropEntered(info: DropInfo) {
        setTargeted(true)
        updateTarget(info.location)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        setTargeted(true)
        updateTarget(info.location)
        return DropProposal(operation: .move)
    }

    func dropExited(info: DropInfo) {
        setTargeted(false)
        clearTarget()
    }

    func performDrop(info: DropInfo) -> Bool {
        setTargeted(false)
        updateTarget(info.location)
        let terminalProviders = info.itemProviders(for: [TerminalTabDragPayload.type])
        if !terminalProviders.isEmpty {
            let target = resolveTarget(info.location)
            finish()
            return TerminalTabDragPayload.loadSessionID(from: terminalProviders) { sessionID in
                receiveTerminal(sessionID, target)
            }
        }
        finish()
        return true
    }

    func validateDrop(info: DropInfo) -> Bool {
        !info.itemProviders(for: [TerminalTabDragPayload.type]).isEmpty
    }
}

private struct EditorTabDropDelegate: DropDelegate {
    let draggedItem: EditorTabItem?
    let targetDocumentID: UUID
    let targetWidth: CGFloat
    let dragSessionID: UUID?
    let dropTargetRevision: UInt
    let updateTarget: (EditorTabDropTarget, UUID?, UInt, Bool) -> Void
    let clearTarget: (UUID, UUID?, UInt) -> Void
    let updateTerminalTarget: (EditorTabReorderTarget) -> Void
    let clearTerminalTarget: (EditorTabItem) -> Void
    let resolveTerminalSide: (EditorTabDropSide) -> EditorTabDropSide
    let finish: () -> Void
    let receiveTerminal: @MainActor (UUID, EditorTabDropSide) -> Void

    func dropEntered(info: DropInfo) {
        updateTerminalTargetIfNeeded(using: info)
        updateTargetIfNeeded(using: info)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        updateTerminalTargetIfNeeded(using: info)
        updateTargetIfNeeded(using: info)
        return DropProposal(operation: .move)
    }

    func dropExited(info: DropInfo) {
        if draggedItem == nil,
           !info.itemProviders(for: [TerminalTabDragPayload.type]).isEmpty {
            clearTerminalTarget(.document(targetDocumentID))
        }
        guard !info.itemProviders(for: [EditorTabDragPayload.type]).isEmpty else { return }
        clearTarget(targetDocumentID, dragSessionID, dropTargetRevision)
    }

    func performDrop(info: DropInfo) -> Bool {
        if draggedItem != nil,
           !info.itemProviders(for: [EditorTabDragPayload.type]).isEmpty {
            updateTargetIfNeeded(using: info, settlesDrop: true)
            finish()
            return true
        }
        let terminalProviders = info.itemProviders(for: [TerminalTabDragPayload.type])
        if !terminalProviders.isEmpty {
            let side = resolveTerminalSide(
                EditorTabDropGeometry.finalSide(
                    locationX: info.location.x,
                    width: targetWidth
                )
            )
            updateTerminalTarget(
                EditorTabReorderTarget(
                    item: .document(targetDocumentID),
                    side: side
                )
            )
            finish()
            return TerminalTabDragPayload.loadSessionID(from: terminalProviders) { sessionID in
                receiveTerminal(sessionID, side)
            }
        }
        finish()
        return true
    }

    func validateDrop(info: DropInfo) -> Bool {
        !info.itemProviders(for: [EditorTabDragPayload.type, TerminalTabDragPayload.type]).isEmpty
    }

    private func updateTargetIfNeeded(using info: DropInfo, settlesDrop: Bool = false) {
        guard let draggedItem,
              draggedItem != .document(targetDocumentID),
              !info.itemProviders(for: [EditorTabDragPayload.type]).isEmpty else { return }
        let side: EditorTabDropSide
        if settlesDrop {
            side = EditorTabDropGeometry.finalSide(
                locationX: info.location.x,
                width: targetWidth
            )
        } else {
            guard let hoverSide = EditorTabDropGeometry.hoverSide(
                locationX: info.location.x,
                width: targetWidth
            ) else { return }
            side = hoverSide
        }
        updateTarget(
            EditorTabDropTarget(
                documentID: targetDocumentID,
                side: side
            ),
            dragSessionID,
            dropTargetRevision,
            settlesDrop
        )
    }

    private func updateTerminalTargetIfNeeded(using info: DropInfo) {
        guard draggedItem == nil,
              !info.itemProviders(for: [TerminalTabDragPayload.type]).isEmpty else { return }
        updateTerminalTarget(
            EditorTabReorderTarget(
                item: .document(targetDocumentID),
                side: resolveTerminalSide(
                    EditorTabDropGeometry.finalSide(
                        locationX: info.location.x,
                        width: targetWidth
                    )
                )
            )
        )
    }
}

private struct EditorTerminalTabDropDelegate: DropDelegate {
    let draggedItem: EditorTabItem?
    let targetSessionID: UUID
    let targetWidth: CGFloat
    let moveItemBefore: @MainActor (EditorTabItem) -> Void
    let moveItemAfter: @MainActor (EditorTabItem) -> Void
    let moveTerminalBefore: @MainActor (UUID) -> Void
    let moveTerminalAfter: @MainActor (UUID) -> Void
    let updateTerminalTarget: (EditorTabReorderTarget) -> Void
    let clearTerminalTarget: (EditorTabItem) -> Void
    let resolveTerminalSide: (EditorTabDropSide) -> EditorTabDropSide
    let finish: () -> Void

    func dropEntered(info: DropInfo) {
        updateTerminalTargetIfNeeded(using: info)
        moveItemIfNeeded(using: info)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        updateTerminalTargetIfNeeded(using: info)
        moveItemIfNeeded(using: info)
        return DropProposal(operation: .move)
    }

    func dropExited(info: DropInfo) {
        guard !info.itemProviders(
            for: [EditorTabDragPayload.type, TerminalTabDragPayload.type]
        ).isEmpty else { return }
        clearTerminalTarget(.terminal(targetSessionID))
    }

    func validateDrop(info: DropInfo) -> Bool {
        !info.itemProviders(for: [EditorTabDragPayload.type, TerminalTabDragPayload.type]).isEmpty
    }

    func performDrop(info: DropInfo) -> Bool {
        if draggedItem != nil,
           !info.itemProviders(for: [EditorTabDragPayload.type]).isEmpty {
            moveItemIfNeeded(using: info, settlesDrop: true)
            finish()
            return true
        }
        let terminalProviders = info.itemProviders(for: [TerminalTabDragPayload.type])
        guard !terminalProviders.isEmpty else {
            finish()
            return !info.itemProviders(for: [EditorTabDragPayload.type]).isEmpty
        }
        let side = resolveTerminalSide(
            EditorTabDropGeometry.finalSide(
                locationX: info.location.x,
                width: targetWidth
            )
        )
        updateTerminalTarget(
            EditorTabReorderTarget(
                item: .terminal(targetSessionID),
                side: side
            )
        )
        finish()
        return TerminalTabDragPayload.loadSessionID(from: terminalProviders) { sourceSessionID in
            guard sourceSessionID != targetSessionID else { return }
            if side == .after {
                moveTerminalAfter(sourceSessionID)
            } else {
                moveTerminalBefore(sourceSessionID)
            }
        }
    }

    private func moveItemIfNeeded(using info: DropInfo, settlesDrop: Bool = false) {
        guard let draggedItem,
              draggedItem != .terminal(targetSessionID),
              !info.itemProviders(for: [EditorTabDragPayload.type]).isEmpty else { return }
        let side: EditorTabDropSide
        if settlesDrop {
            side = EditorTabDropGeometry.finalSide(
                locationX: info.location.x,
                width: targetWidth
            )
        } else {
            guard let hoverSide = EditorTabDropGeometry.hoverSide(
                locationX: info.location.x,
                width: targetWidth
            ) else { return }
            side = hoverSide
        }
        updateTerminalTarget(
            EditorTabReorderTarget(
                item: .terminal(targetSessionID),
                side: side
            )
        )
        guard settlesDrop else { return }
        if side == .after {
            moveItemAfter(draggedItem)
        } else {
            moveItemBefore(draggedItem)
        }
    }

    private func updateTerminalTargetIfNeeded(using info: DropInfo) {
        guard draggedItem == nil,
              !info.itemProviders(for: [TerminalTabDragPayload.type]).isEmpty else { return }
        updateTerminalTarget(
            EditorTabReorderTarget(
                item: .terminal(targetSessionID),
                side: resolveTerminalSide(
                    EditorTabDropGeometry.finalSide(
                        locationX: info.location.x,
                        width: targetWidth
                    )
                )
            )
        )
    }
}

private struct EditorTerminalTabTitle: View {
    @ObservedObject var session: TerminalSession
    let fallbackTitle: String

    var body: some View {
        Text(session.isManagedProcess ? (session.processTitle ?? fallbackTitle) : fallbackTitle)
            .font(.system(size: MacIDEATheme.Metrics.tabFontSize))
            .lineLimit(1)
            .truncationMode(.middle)
            .frame(maxWidth: 240, alignment: .leading)
            .help(session.displayTitle)
    }
}

private struct EditorTabDirtyIndicator: View {
    @ObservedObject var document: EditorDocument

    var body: some View {
        if document.isDirty {
            Circle()
                .fill(MacIDEATheme.primaryText)
                .frame(width: 6, height: 6)
        }
    }
}

enum EditorTabMiddleClick {
    static func shouldCloseTab(eventType: NSEvent.EventType, buttonNumber: Int) -> Bool {
        eventType == .otherMouseUp && buttonNumber == 2
    }
}

private struct EditorTabMiddleClickMonitor: NSViewRepresentable {
    var hoveredItem: EditorTabItem?
    var onMiddleClick: (EditorTabItem) -> Void

    func makeNSView(context: Context) -> EditorTabMiddleClickMonitorView {
        let view = EditorTabMiddleClickMonitorView()
        view.hoveredItem = hoveredItem
        view.onMiddleClick = onMiddleClick
        return view
    }

    func updateNSView(_ nsView: EditorTabMiddleClickMonitorView, context: Context) {
        nsView.hoveredItem = hoveredItem
        nsView.onMiddleClick = onMiddleClick
    }

    static func dismantleNSView(
        _ nsView: EditorTabMiddleClickMonitorView,
        coordinator: ()
    ) {
        nsView.stopMonitoring()
    }
}

private final class EditorTabMiddleClickMonitorView: NSView {
    var hoveredItem: EditorTabItem?
    var onMiddleClick: ((EditorTabItem) -> Void)?
    private var monitor: Any?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        startMonitoring()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        startMonitoring()
    }

    deinit {
        stopMonitoring()
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    func stopMonitoring() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
    }

    private func startMonitoring() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .otherMouseUp) { [weak self] event in
            guard let self else { return event }
            return self.handle(event)
        }
    }

    private func handle(_ event: NSEvent) -> NSEvent? {
        guard EditorTabMiddleClick.shouldCloseTab(
            eventType: event.type,
            buttonNumber: event.buttonNumber
        ),
        let hoveredItem,
        let window,
        event.window === window else {
            return event
        }

        let location = convert(event.locationInWindow, from: nil)
        guard bounds.contains(location) else { return event }

        onMiddleClick?(hoveredItem)
        return nil
    }
}

private struct FindBarOverlay: View {
    @EnvironmentObject private var chrome: EditorChromeModel

    var body: some View {
        if chrome.isFindBarVisible {
            FindBarView()
                .transition(.move(edge: .top).combined(with: .opacity))
        }
    }
}
