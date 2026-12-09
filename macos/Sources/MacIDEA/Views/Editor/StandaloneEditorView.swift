import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// GoLand LightEdit-style standalone editor surface for files opened outside a project.
/// Shares the exact editor, preview, large-file, find/replace, status-bar, and quick-popup
/// experience of `EditorAreaView` without binding the file to a workspace.
struct StandaloneEditorView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.controlActiveState) private var controlActiveState
    @State private var documentPreviewModes: [UUID: DocumentPreviewMode] = [:]
    @State private var markdownScrollPositions: [UUID: MarkdownScrollPosition] = [:]
    @State private var dismissedLargeFileBannerIDs: Set<UUID> = []
    @State private var editorViewportStore = EditorViewportStore()

    var body: some View {
        let _ = settings.compactModeEnabled
        let closeConfirmationID = model.pendingCloseConfirmationID
        ZStack {
            VStack(spacing: 0) {
                standaloneTabBar

                content
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                if settings.workbenchChromeVisibility.showStatusBar {
                    Rectangle()
                        .fill(MacIDEATheme.divider)
                        .frame(height: 1)
                    standaloneStatusBar
                }
            }

            StandaloneQuickPopupsOverlay(
                quickPopups: model.quickPopups,
                chrome: model.editorChrome
            )
        }
        .background(MacIDEATheme.editor)
        .background(GoToLineDialogPresenter())
        .onChange(of: model.activeDocumentID) { activeID in
            if let activeID {
                documentPreviewModes = documentPreviewModes.filter { $0.key == activeID }
                markdownScrollPositions = markdownScrollPositions.filter { $0.key == activeID }
                dismissedLargeFileBannerIDs = dismissedLargeFileBannerIDs.filter { $0 == activeID }
                editorViewportStore.retain(documentIDs: [activeID])
            } else {
                documentPreviewModes.removeAll()
                markdownScrollPositions.removeAll()
                dismissedLargeFileBannerIDs.removeAll()
                editorViewportStore.retain(documentIDs: [])
            }
        }
        .confirmationDialog(
            "Save changes before closing?",
            isPresented: Binding(
                get: { model.pendingCloseDocument != nil },
                set: { if !$0 { model.dismissPendingCloseConfirmation(closeConfirmationID) } }
            ),
            titleVisibility: .visible
        ) {
            Button("Save") { model.closePendingDocument(discardingChanges: false) }
            Button("Discard Changes", role: .destructive) {
                model.closePendingDocument(discardingChanges: true)
            }
            Button("Cancel", role: .cancel) { model.cancelPendingClose() }
        } message: {
            Text(model.pendingCloseDocument?.url.lastPathComponent ?? "")
        }
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            handleDroppedFileProviders(providers)
        }
    }

    private var tabSelectionColor: Color {
        controlActiveState == .inactive ? MacIDEATheme.secondaryText.opacity(0.6) : MacIDEATheme.tabUnderline
    }

    private var activeFileURL: URL? {
        model.activeMediaDocument?.url ?? model.activeDocument?.url ?? model.standaloneFileURL
    }

    private var activePreviewKind: EditorDocumentPreviewKind? {
        guard let document = model.activeDocument,
              !document.documentTier.isVirtualized else {
            return nil
        }
        return EditorDocumentPreviewCapability.previewKind(
            for: document.url,
            isWebPreviewEnabled: model.isWebPreviewEnabled
        )
    }

    private func previewMode(for document: EditorDocument) -> DocumentPreviewMode {
        if let saved = documentPreviewModes[document.id] {
            return saved
        }
        guard let kind = EditorDocumentPreviewCapability.previewKind(
            for: document.url,
            isWebPreviewEnabled: model.isWebPreviewEnabled
        ) else {
            return .editor
        }
        return EditorDocumentPreviewCapability.defaultMode(for: kind)
    }

    private func setPreviewMode(_ mode: DocumentPreviewMode, for document: EditorDocument) {
        documentPreviewModes[document.id] = mode
    }

    private func markdownScrollPosition(for document: EditorDocument) -> Binding<MarkdownScrollPosition> {
        Binding(
            get: { markdownScrollPositions[document.id] ?? MarkdownScrollPosition() },
            set: { markdownScrollPositions[document.id] = $0 }
        )
    }

    // MARK: - Top Tab Bar (Parity with EditorAreaView.editorTabs)

    private var standaloneTabBar: some View {
        HStack(spacing: 0) {
            activeStandaloneTab

            Spacer(minLength: 12)

            if let fileURL = activeFileURL {
                let parentPath = (fileURL.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath
                Text(verbatim: parentPath)
                    .font(.system(size: 10.5))
                    .foregroundStyle(MacIDEATheme.tertiaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(fileURL.path)
                    .padding(.trailing, 6)
            }

            if let document = model.activeDocument, activePreviewKind != nil {
                DocumentPreviewModePicker(
                    selectedMode: previewMode(for: document),
                    onSelect: { setPreviewMode($0, for: document) }
                )
            }

            quickSettingsMenu
                .padding(.trailing, 6)
        }
        .frame(height: MacIDEATheme.Metrics.tabHeight)
        .background(MacIDEATheme.editor)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(MacIDEATheme.divider)
                .frame(height: 1)
        }
    }

    @ViewBuilder
    private var activeStandaloneTab: some View {
        if let media = model.activeMediaDocument {
            standaloneTabChrome(
                title: media.displayName,
                tooltip: media.url.path,
                closeAccessibilityLabel: "Close \(media.displayName)",
                onClose: { model.closeMediaDocument(media) }
            ) {
                Image(systemName: media.kind == .image ? "photo" : "film")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(MacIDEATheme.accent)
            } trailingIndicator: {
                EmptyView()
            }
            .macideaContextMenu {
                standaloneMediaTabContextMenu(for: media)
            }
        } else if let document = model.activeDocument {
            standaloneTabChrome(
                title: document.displayName,
                tooltip: document.url.path,
                closeAccessibilityLabel: "Close \(document.displayName)",
                onClose: { model.closeStandaloneFile() }
            ) {
                MacIDEAIcon(
                    kind: MacIDEAIcons.kind(for: document.url, isDirectory: false),
                    size: MacIDEATheme.Metrics.tabIconSize
                )
            } trailingIndicator: {
                StandaloneTabDirtyIndicator(document: document)
            }
            .macideaContextMenu {
                standaloneDocumentTabContextMenu(for: document)
            }
        } else {
            let fallbackName = model.standaloneFileURL?.lastPathComponent ?? "Opening file…"
            standaloneTabChrome(
                title: fallbackName,
                tooltip: model.standaloneFileURL?.path ?? fallbackName,
                closeAccessibilityLabel: "Close \(fallbackName)",
                onClose: { model.closeStandaloneFile() }
            ) {
                if let url = model.standaloneFileURL {
                    MacIDEAIcon(
                        kind: MacIDEAIcons.kind(for: url, isDirectory: false),
                        size: MacIDEATheme.Metrics.tabIconSize
                    )
                } else {
                    Image(systemName: "doc.text")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(MacIDEATheme.secondaryText)
                }
            } trailingIndicator: {
                EmptyView()
            }
        }
    }

    private func standaloneTabChrome<LeadingIcon: View, TrailingIndicator: View>(
        title: String,
        tooltip: String,
        closeAccessibilityLabel: String,
        onClose: @escaping () -> Void,
        @ViewBuilder leadingIcon: () -> LeadingIcon,
        @ViewBuilder trailingIndicator: () -> TrailingIndicator
    ) -> some View {
        HStack(spacing: 0) {
            HStack(spacing: 7) {
                leadingIcon()
                Text(verbatim: title)
                    .font(.system(size: MacIDEATheme.Metrics.tabFontSize))
                    .foregroundStyle(MacIDEATheme.primaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
                trailingIndicator()
            }
            .padding(.leading, 12)
            .padding(.trailing, 4)
            .frame(height: MacIDEATheme.Metrics.tabHeight)
            .help(tooltip)

            Button(action: onClose) {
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
            .accessibilityLabel(closeAccessibilityLabel)
            .padding(.trailing, 8)
        }
        .background(MacIDEATheme.activeTabBackground)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(tabSelectionColor)
                .frame(height: MacIDEATheme.Metrics.tabUnderlineHeight)
        }
    }

    private var quickSettingsMenu: some View {
        Menu {
            Group {
                Button {
                    model.performShortcutCommand(id: "settings")
                } label: {
                    Label("Settings…", systemImage: "gearshape")
                }
                Toggle(isOn: Binding(
                    get: { settings.compactModeEnabled },
                    set: { settings.compactModeEnabled = $0 }
                )) {
                    Label("Compact Mode", systemImage: "rectangle.compress.vertical")
                }
                Menu("UI Theme") {
                    ForEach(AppColorTheme.allCases) { theme in
                        Button {
                            settings.selectUITheme(theme)
                        } label: {
                            HStack {
                                Text(LocalizedStringKey(theme.title))
                                if !settings.syncThemeWithOS && settings.colorTheme == theme {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                }
                Button {
                    model.toggleQuickSwitchScheme()
                } label: {
                    Label("Switch View or Keymap…", systemImage: "slider.horizontal.3")
                }
            }
            if let fileURL = activeFileURL {
                Divider()
                Button {
                    model.openProject(fileURL.deletingLastPathComponent())
                } label: {
                    Label("Open Containing Folder as Project", systemImage: "folder.badge.plus")
                }
                Button {
                    model.revealProjectItemInFinder(fileURL)
                } label: {
                    Label("Show in Finder", systemImage: "folder")
                }
            }
        } label: {
            Image(systemName: "gearshape")
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(MacIDEATheme.secondaryText)
                .frame(width: 24, height: 24)
                .macideaRowHover(isActive: false, cornerRadius: 5, activeBackground: MacIDEATheme.subtleSelection)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .frame(width: 24, height: 24)
        .macideaPointer()
        .help("Settings, Compact Mode & Appearance")
    }

    private func standaloneDocumentTabContextMenu(for document: EditorDocument) -> [MacIDEAContextMenuItem] {
        [
            .action("Close", action: { model.closeStandaloneFile() }),
            .separator,
            .submenu("Copy Path / Reference", items: [
                .action("Absolute Path", systemImage: "doc.on.doc", action: {
                    model.copyProjectItemReference(document.url, kind: .absolutePath)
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
            ]),
            .submenu("Open In", items: [
                .action("Finder", systemImage: "folder", action: {
                    model.revealProjectItemInFinder(document.url)
                }),
                .action("Terminal", systemImage: "terminal", action: {
                    model.openTerminal(at: document.url)
                })
            ]),
            .action("Open Containing Folder as Project", systemImage: "folder.badge.plus", action: {
                model.openProject(document.url.deletingLastPathComponent())
            }),
            .separator,
            .action("Reload from Disk", systemImage: "arrow.clockwise", action: {
                Task { await model.reloadFileFromDisk(document.url) }
            })
        ]
    }

    private func standaloneMediaTabContextMenu(for media: MediaDocument) -> [MacIDEAContextMenuItem] {
        [
            .action("Close", action: { model.closeMediaDocument(media) }),
            .separator,
            .action("Open in Default App", systemImage: "arrow.up.right.square", action: {
                model.openMediaInDefaultApplication(media)
            }),
            .action("Show in Finder", systemImage: "folder", action: {
                model.revealProjectItemInFinder(media.url)
            }),
            .action("Open Containing Folder as Project", systemImage: "folder.badge.plus", action: {
                model.openProject(media.url.deletingLastPathComponent())
            })
        ]
    }

    // MARK: - Content Surface (All File Types Match EditorAreaView)

    @ViewBuilder
    private var content: some View {
        if let media = model.activeMediaDocument {
            MediaViewerView(media: media)
                .id(media.id)
        } else {
            textContent
        }
    }

    @ViewBuilder
    private var textContent: some View {
        switch model.standaloneFileLoadState {
        case .idle, .loading:
            ProgressView("Opening file…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .loaded:
            if let document = model.activeDocument {
                VStack(spacing: 0) {
                    EditorExternalConflictBanner(
                        document: document,
                        onKeepEditor: { model.keepEditorVersion(of: document) },
                        onLoadDisk: { model.loadExternalVersion(of: document) }
                    )

                    if case let .fastNative(byteCount, lineCount, maxLineLength) = document.documentTier,
                       !dismissedLargeFileBannerIDs.contains(document.id) {
                        EditorFastLargeFileBanner(
                            byteCount: byteCount,
                            lineCount: lineCount,
                            maxLineLength: maxLineLength,
                            onDismiss: { dismissedLargeFileBannerIDs.insert(document.id) }
                        )
                    }

                    documentSurface(for: document)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                failureView(.readFailed)
            }
        case let .failed(failure):
            failureView(failure)
        }
    }

    @ViewBuilder
    private func documentSurface(for document: EditorDocument) -> some View {
        if case let .virtualized(handle, byteCount, lineCount) = document.documentTier {
            VirtualizedCodeView(
                document: document,
                handle: handle,
                byteCount: byteCount,
                lineCount: lineCount
            )
            .id(document.id)
        } else if let kind = EditorDocumentPreviewCapability.previewKind(
            for: document.url,
            isWebPreviewEnabled: model.isWebPreviewEnabled
        ) {
            let mode = previewMode(for: document)
            switch kind {
            case .svg:
                switch mode {
                case .editor:
                    editor(document)
                case .split:
                    SVGEditorSplitView(
                        editor: editor(document),
                        document: document,
                        onClosePreview: { setPreviewMode(.editor, for: document) }
                    )
                case .preview:
                    SVGPreviewView(
                        document: document,
                        onClosePreview: { setPreviewMode(.editor, for: document) }
                    )
                }
            case .markdown:
                switch mode {
                case .editor:
                    editor(document)
                case .split:
                    let scrollPosition = markdownScrollPosition(for: document)
                    SourcePreviewSplitView(
                        editor: editor(document, markdownScrollPosition: scrollPosition),
                        preview: MarkdownPreviewView(
                            document: document,
                            scrollPosition: scrollPosition
                        )
                    )
                case .preview:
                    MarkdownPreviewView(document: document)
                }
            case .html:
                switch mode {
                case .editor:
                    editor(document)
                case .split:
                    SourcePreviewSplitView(
                        editor: editor(document),
                        preview: HTMLPreviewView(
                            document: document,
                            onClosePreview: { setPreviewMode(.editor, for: document) }
                        )
                    )
                case .preview:
                    HTMLPreviewView(
                        document: document,
                        onClosePreview: { setPreviewMode(.editor, for: document) }
                    )
                }
            }
        } else {
            editor(document)
        }
    }

    private func editor(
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
        .overlay(alignment: .top) {
            EditorFindAndAIOverlay(inlineAIEditFeature: model.inlineAIEditFeature)
        }
        .overlay(alignment: .topTrailing) {
            HStack(spacing: 6) {
                if EditorDocumentPreviewCapability.isHTMLFile(document.url) {
                    HTMLBrowserFloatingBar(
                        document: document,
                        previewMode: previewMode(for: document),
                        inlineAIEditFeature: model.inlineAIEditFeature,
                        onToggleBuiltInPreview: {
                            let current = previewMode(for: document)
                            setPreviewMode(current == .editor ? .split : .editor, for: document)
                        }
                    )
                }
                EditorSoftWrapToggle()
            }
            .padding(.top, 10)
            .padding(.trailing, 18)
        }
    }

    // MARK: - Bottom Status Bar (GoLand LightEdit Parity)

    private var standaloneStatusBar: some View {
        let chrome = settings.workbenchChromeVisibility
        let activeDoc = model.activeDocument
        let lineSep = activeDoc?.detectedLineSeparator.shortLabel ?? settings.editorDefaultLineSeparator.shortLabel
        let encodingLabel = activeDoc?.fileEncoding.shortLabel ?? settings.editorDefaultEncoding.shortLabel
        return HStack(spacing: 10) {
            if chrome.showEditorBreadcrumbs {
                standaloneBreadcrumbs
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                Spacer(minLength: 0)
            }

            HStack(spacing: 12) {
                if let activeDoc {
                    if chrome.showStatusBarCaretPosition {
                        EditorCaretPositionLabel(chrome: model.editorChrome) { model.showGoToLine() }
                    }
                    if chrome.showStatusBarEncodingAndLineSeparator {
                        Text(verbatim: lineSep)
                        Text(verbatim: encodingLabel)
                    }
                    if chrome.showStatusBarIndentation {
                        if settings.editorUseTabCharacter {
                            Text("Tab (\(settings.tabWidth))")
                        } else {
                            Text("\(settings.tabWidth) spaces")
                        }
                    }
                    Button {
                        model.saveActiveDocument()
                    } label: {
                        Image(systemName: activeDoc.isReadOnly ? "lock.fill" : "lock.open")
                    }
                    .macideaIconButton()
                    .disabled(activeDoc.isReadOnly)
                    .help(LocalizedStringKey(
                        activeDoc.isReadOnly ? "Read-only document" : "Save"
                    ))
                }
                if chrome.showStatusBarMemoryIndicator {
                    MemoryUsageStatusView()
                }
                if chrome.showStatusBarFPSIndicator {
                    FrameRateStatusView()
                }
            }
        }
        .font(MacIDEATheme.smallFont)
        .foregroundStyle(MacIDEATheme.secondaryText)
        .padding(.horizontal, 9)
        .frame(height: MacIDEATheme.Metrics.statusBarHeight)
        .background(MacIDEATheme.titlebar)
    }

    private var standaloneBreadcrumbs: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                if let fileURL = activeFileURL {
                    let parent = fileURL.deletingLastPathComponent()
                    let parentLabel = (parent.path as NSString).abbreviatingWithTildeInPath
                    Button {
                        model.revealProjectItemInFinder(fileURL)
                    } label: {
                        HStack(spacing: 4) {
                            MacIDEAIcon(kind: .folder, size: 12)
                                .opacity(0.75)
                            Text(verbatim: parentLabel)
                                .lineLimit(1)
                        }
                        .foregroundStyle(MacIDEATheme.secondaryText)
                    }
                    .buttonStyle(.plain)
                    .macideaPointer()
                    .help("Show in Finder")

                    Image(systemName: "chevron.right")
                        .font(.system(size: 7, weight: .semibold))
                        .foregroundStyle(MacIDEATheme.secondaryText.opacity(0.72))

                    HStack(spacing: 4) {
                        MacIDEAIcon(
                            kind: MacIDEAIcons.kind(for: fileURL, isDirectory: false),
                            size: 12
                        )
                        Text(verbatim: fileURL.lastPathComponent)
                            .foregroundStyle(MacIDEATheme.primaryText)
                            .lineLimit(1)
                    }

                    if let document = model.activeDocument {
                        EditorSymbolBreadcrumbsView(
                            chrome: model.editorChrome,
                            documentURL: document.url
                        ) { symbol in
                            model.navigateToEditorLocation(
                                url: document.url,
                                line: symbol.selectionRange.start.line,
                                utf16Column: symbol.selectionRange.start.utf16Column
                            )
                        }
                    }
                }
            }
        }
    }

    // MARK: - Failure State & Drag-Drop

    private func failureView(_ failure: StandaloneFileOpenFailure) -> some View {
        VStack(spacing: 10) {
            MacIDEASystemIcon(systemImage: "doc.text.magnifyingglass")
                .font(.system(size: 26))
                .foregroundStyle(MacIDEATheme.secondaryText)
            Text(failure.title)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(MacIDEATheme.primaryText)
            Text(failure.detail)
                .font(.system(size: 12))
                .foregroundStyle(MacIDEATheme.secondaryText)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)
            HStack(spacing: 8) {
                Button("Try Again") {
                    if let url = model.standaloneFileURL {
                        model.openStandaloneFile(url)
                    }
                }
                .buttonStyle(MacIDEASecondaryButtonStyle())
                Button("Close File") {
                    model.closeStandaloneFile()
                }
                .buttonStyle(MacIDEAPrimaryButtonStyle())
            }
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(32)
    }

    private func handleDroppedFileProviders(_ providers: [NSItemProvider]) -> Bool {
        let matching = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        guard let provider = matching.first else { return false }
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
                let isDirectory = (try? resolvedURL.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
                if isDirectory {
                    model.openProject(resolvedURL)
                } else if model.hasUnsavedDocuments {
                    model.showNotification("Save or discard changes before opening another file.")
                } else {
                    model.openStandaloneFile(resolvedURL)
                }
            }
        }
        return true
    }
}

private struct StandaloneTabDirtyIndicator: View {
    @ObservedObject var document: EditorDocument

    var body: some View {
        if document.isDirty {
            Circle()
                .fill(MacIDEATheme.primaryText)
                .frame(width: 6, height: 6)
        }
    }
}

private struct StandaloneQuickPopupsOverlay: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var settings: AppSettings
    @ObservedObject var quickPopups: QuickPopupsState
    @ObservedObject var chrome: EditorChromeModel

    var body: some View {
        ZStack {
            if quickPopups.isQuickSwitchSchemeVisible {
                QuickSwitchSchemeView()
                    .environmentObject(model)
                    .environmentObject(settings)
            }
            if quickPopups.isFileStructurePopupVisible {
                FileStructurePopoverView(chrome: chrome)
                    .environmentObject(model)
            }
        }
    }
}
