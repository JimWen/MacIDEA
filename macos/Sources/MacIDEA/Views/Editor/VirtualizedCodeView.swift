import AppKit
import SwiftUI

/// Native AppKit virtualized large-file viewer backed by Rust `memmap2` + `memchr`
/// (`VirtualizedDocumentBridge`). Renders only visible viewport lines on demand so
/// files from 20 MiB up to 2 GiB open in milliseconds with flat memory usage.
struct VirtualizedCodeView: View {
    @EnvironmentObject private var settings: AppSettings
    @ObservedObject var document: EditorDocument
    let handle: UInt64
    let byteCount: Int64
    let lineCount: Int

    @State private var findQuery = ""
    @State private var caseSensitive = false
    @State private var findMatches: [VirtualizedDocumentBridge.FindMatch] = []
    @State private var findTruncated = false
    @State private var activeMatchIndex = 0
    @State private var isSearching = false
    @State private var searchGeneration: UInt64 = 0
    @State private var goToLineInput = ""
    @State private var targetLine: Int?
    @State private var highlightMatch: VirtualizedDocumentBridge.FindMatch?

    var body: some View {
        VStack(spacing: 0) {
            topBanner
            Divider().overlay(MacIDEATheme.divider)
            VirtualizedCodeCanvas(
                firstPage: document.firstVirtualPage,
                handle: handle,
                lineCount: lineCount,
                fontSize: CGFloat(settings.editorFontSize),
                showLineNumbers: settings.editorShowLineNumbers,
                colorTheme: settings.colorTheme,
                editorColorSchemeID: settings.editorColorSchemeID,
                themeRevision: settings.themeRevision,
                targetLine: targetLine,
                highlightMatch: highlightMatch,
                highlightQueryLength: findQuery.utf8.count
            )
        }
        .background(MacIDEATheme.editor)
        .onChange(of: handle) { _ in
            searchGeneration &+= 1
            isSearching = false
            findMatches = []
            findTruncated = false
            highlightMatch = nil
            targetLine = nil
        }
        .onChange(of: findQuery) { newValue in
            if newValue.isEmpty {
                searchGeneration &+= 1
                isSearching = false
                findMatches = []
                findTruncated = false
                highlightMatch = nil
            }
        }
    }

    private var topBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "bolt.shield.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(MacIDEATheme.accent)
            Text(formattedBannerTitle)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(MacIDEATheme.primaryText)
                .lineLimit(1)

            Spacer(minLength: 8)

            HStack(spacing: 5) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11))
                    .foregroundStyle(MacIDEATheme.secondaryText)
                TextField("Find in large file…", text: $findQuery)
                    .textFieldStyle(.plain)
                    .font(.system(size: 11.5))
                    .frame(width: 170)
                    .onSubmit { runStreamingFind() }
                Button(action: { caseSensitive.toggle(); if !findQuery.isEmpty { runStreamingFind() } }) {
                    Text("Aa")
                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                        .padding(.horizontal, 4)
                        .padding(.vertical, 2)
                        .background(
                            RoundedRectangle(cornerRadius: 3)
                                .fill(caseSensitive ? MacIDEATheme.accent.opacity(0.24) : Color.clear)
                        )
                        .foregroundStyle(caseSensitive ? MacIDEATheme.accent : MacIDEATheme.secondaryText)
                }
                .buttonStyle(.plain)
                .help("Match Case")
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(
                RoundedRectangle(cornerRadius: 5)
                    .fill(MacIDEATheme.editor.opacity(0.75))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 5)
                    .stroke(MacIDEATheme.divider, lineWidth: 1)
            )

            if isSearching {
                ProgressView()
                    .controlSize(.small)
            } else if !findMatches.isEmpty {
                HStack(spacing: 4) {
                    Text("\(activeMatchIndex + 1)/\(findMatches.count)\(findTruncated ? "+" : "")")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(MacIDEATheme.secondaryText)
                    Button(action: { stepMatch(-1) }) {
                        Image(systemName: "chevron.up")
                            .font(.system(size: 10, weight: .semibold))
                    }
                    .buttonStyle(.plain)
                    Button(action: { stepMatch(1) }) {
                        Image(systemName: "chevron.down")
                            .font(.system(size: 10, weight: .semibold))
                    }
                    .buttonStyle(.plain)
                }
            }

            HStack(spacing: 4) {
                Text("Line:")
                    .font(.system(size: 11))
                    .foregroundStyle(MacIDEATheme.secondaryText)
                TextField("1", text: $goToLineInput)
                    .textFieldStyle(.plain)
                    .font(.system(size: 11.5, design: .monospaced))
                    .frame(width: 64)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(
                        RoundedRectangle(cornerRadius: 4)
                            .fill(MacIDEATheme.editor.opacity(0.75))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 4)
                            .stroke(MacIDEATheme.divider, lineWidth: 1)
                    )
                    .onSubmit {
                        if let line = Int(goToLineInput.trimmingCharacters(in: .whitespaces)), line >= 1 {
                            targetLine = min(max(0, line - 1), max(0, lineCount - 1))
                        }
                    }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(MacIDEATheme.sidebar.opacity(0.88))
    }

    private var formattedBannerTitle: String {
        let mb = Double(byteCount) / (1024.0 * 1024.0)
        return String(
            format: "Virtualized Large-File Mode · %.1f MB · %d lines · Read-only",
            mb,
            lineCount
        )
    }

    private func runStreamingFind() {
        searchGeneration &+= 1
        let generation = searchGeneration
        let query = findQuery
        guard !query.isEmpty else {
            isSearching = false
            findMatches = []
            findTruncated = false
            highlightMatch = nil
            return
        }
        let currentHandle = handle
        let sensitive = caseSensitive
        isSearching = true
        Task.detached(priority: .userInitiated) {
            let outcome = VirtualizedDocumentBridge.find(
                handle: currentHandle,
                query: query,
                caseSensitive: sensitive,
                maxMatches: 1_000
            )
            await MainActor.run {
                guard generation == searchGeneration else { return }
                isSearching = false
                if case let .success(result) = outcome {
                    findMatches = result.matches
                    findTruncated = result.truncated
                    activeMatchIndex = 0
                    if let first = result.matches.first {
                        highlightMatch = first
                        targetLine = Int(first.line)
                    } else {
                        highlightMatch = nil
                    }
                }
            }
        }
    }

    private func stepMatch(_ delta: Int) {
        guard !findMatches.isEmpty else { return }
        activeMatchIndex = (activeMatchIndex + delta + findMatches.count) % findMatches.count
        let match = findMatches[activeMatchIndex]
        highlightMatch = match
        targetLine = Int(match.line)
    }
}

private struct VirtualizedCodeCanvas: NSViewRepresentable {
    let firstPage: [VirtualizedDocumentBridge.LineItem]?
    let handle: UInt64
    let lineCount: Int
    let fontSize: CGFloat
    let showLineNumbers: Bool
    let colorTheme: AppColorTheme
    let editorColorSchemeID: String
    let themeRevision: UInt64
    let targetLine: Int?
    let highlightMatch: VirtualizedDocumentBridge.FindMatch?
    let highlightQueryLength: Int

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false

        let docView = VirtualizedDocumentNSView(
            firstPage: firstPage,
            handle: handle,
            lineCount: lineCount,
            fontSize: fontSize,
            showLineNumbers: showLineNumbers,
            colorTheme: colorTheme,
            editorColorSchemeID: editorColorSchemeID
        )
        scrollView.documentView = docView
        scrollView.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            docView,
            selector: #selector(VirtualizedDocumentNSView.viewportDidScroll(_:)),
            name: NSView.boundsDidChangeNotification,
            object: scrollView.contentView
        )
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        guard let docView = scrollView.documentView as? VirtualizedDocumentNSView else { return }
        _ = themeRevision
        docView.configure(
            handle: handle,
            lineCount: lineCount,
            fontSize: fontSize,
            showLineNumbers: showLineNumbers,
            colorTheme: colorTheme,
            editorColorSchemeID: editorColorSchemeID,
            themeRevision: themeRevision,
            highlightMatch: highlightMatch,
            highlightQueryLength: highlightQueryLength
        )
        if let targetLine, context.coordinator.lastScrolledTargetLine != targetLine {
            context.coordinator.lastScrolledTargetLine = targetLine
            docView.scrollToLine(targetLine)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator {
        var lastScrolledTargetLine: Int?
    }
}

final class VirtualizedDocumentNSView: NSView {
    private var handle: UInt64
    private var lineCount: Int
    private var fontSize: CGFloat
    private var showLineNumbers: Bool
    private var colorTheme: AppColorTheme
    private var editorColorSchemeID: String
    private var themeRevision: UInt64 = 0
    private var highlightMatch: VirtualizedDocumentBridge.FindMatch?
    private var highlightQueryLength: Int = 0
    private var selectedLineRange: ClosedRange<Int>?
    private var dragAnchorLine: Int?

    // Small bounded page cache (128 lines per page, max 8 pages = ~1024 cached lines).
    // All Rust FFI page reads run asynchronously off the AppKit drawing path.
    private static let pageSize = VirtualizedDocumentBridge.pageSize
    private static let maxCachedPages = 8
    private var pageCache: [Int: [VirtualizedDocumentBridge.LineItem]] = [:]
    private var pageOrder: [Int] = []
    private var inFlightPages: Set<Int> = []
    private var loadGeneration: UInt64 = 0

    func hasFirstPage(handle: UInt64, minimumLines: Int) -> Bool {
        self.handle == handle && (pageCache[0]?.count ?? 0) >= minimumLines
    }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    init(
        firstPage: [VirtualizedDocumentBridge.LineItem]? = nil,
        handle: UInt64,
        lineCount: Int,
        fontSize: CGFloat,
        showLineNumbers: Bool,
        colorTheme: AppColorTheme,
        editorColorSchemeID: String
    ) {
        self.handle = handle
        self.lineCount = max(1, lineCount)
        self.fontSize = fontSize
        self.showLineNumbers = showLineNumbers
        self.colorTheme = colorTheme
        self.editorColorSchemeID = editorColorSchemeID
        super.init(frame: .zero)
        if let firstPage, !firstPage.isEmpty {
            pageCache[0] = firstPage
            pageOrder = [0]
        }
        updateDocumentFrame()
        requestPageLoad(0)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    private var lineHeight: CGFloat {
        ceil(fontSize * max(1.15, MacIDEATheme.editorLineHeightMultiple * 1.22))
    }

    private var gutterWidth: CGFloat {
        guard showLineNumbers else { return 12 }
        let digits = max(4, String(lineCount).count)
        return CGFloat(digits) * (fontSize * 0.65) + 26
    }

    func configure(
        handle: UInt64,
        lineCount: Int,
        fontSize: CGFloat,
        showLineNumbers: Bool,
        colorTheme: AppColorTheme,
        editorColorSchemeID: String,
        themeRevision: UInt64,
        highlightMatch: VirtualizedDocumentBridge.FindMatch?,
        highlightQueryLength: Int
    ) {
        var needsReset = false
        if self.handle != handle {
            self.handle = handle
            loadGeneration &+= 1
            pageCache.removeAll()
            pageOrder.removeAll()
            inFlightPages.removeAll()
            selectedLineRange = nil
            needsReset = true
        }
        if self.lineCount != max(1, lineCount)
            || self.fontSize != fontSize
            || self.showLineNumbers != showLineNumbers
            || self.themeRevision != themeRevision {
            self.lineCount = max(1, lineCount)
            self.fontSize = fontSize
            self.showLineNumbers = showLineNumbers
            self.themeRevision = themeRevision
            needsReset = true
        }
        self.colorTheme = colorTheme
        self.editorColorSchemeID = editorColorSchemeID
        self.highlightMatch = highlightMatch
        self.highlightQueryLength = highlightQueryLength
        if needsReset {
            updateDocumentFrame()
            prefetchVisiblePages()
        }
        needsDisplay = true
    }

    private func updateDocumentFrame() {
        let totalHeight = max(400, CGFloat(lineCount) * lineHeight + 32)
        let width = max(enclosingScrollView?.contentSize.width ?? 1200, 4_000)
        setFrameSize(NSSize(width: width, height: totalHeight))
    }

    func scrollToLine(_ line: Int) {
        let clamped = min(max(0, line), max(0, lineCount - 1))
        let y = max(0, CGFloat(clamped) * lineHeight - 80)
        scroll(NSPoint(x: 0, y: y))
        selectedLineRange = clamped...clamped
        let pageIndex = clamped / Self.pageSize
        requestPageLoad(pageIndex)
        if pageIndex > 0 { requestPageLoad(pageIndex - 1) }
        requestPageLoad(pageIndex + 1)
        needsDisplay = true
    }

    @objc func viewportDidScroll(_ notification: Notification) {
        prefetchVisiblePages()
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let point = convert(event.locationInWindow, from: nil)
        let line = min(max(0, Int(point.y / lineHeight)), max(0, lineCount - 1))
        dragAnchorLine = line
        selectedLineRange = line...line
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard let anchor = dragAnchorLine else { return }
        let point = convert(event.locationInWindow, from: nil)
        let current = min(max(0, Int(point.y / lineHeight)), max(0, lineCount - 1))
        selectedLineRange = min(anchor, current)...max(anchor, current)
        needsDisplay = true
    }

    override func keyDown(with event: NSEvent) {
        if event.modifierFlags.contains(.command),
           event.charactersIgnoringModifiers?.lowercased() == "c" {
            copySelectionToPasteboard()
            return
        }
        super.keyDown(with: event)
    }

    @objc func copy(_ sender: Any?) {
        copySelectionToPasteboard()
    }

    private func copySelectionToPasteboard() {
        guard let range = selectedLineRange else { return }
        let count = min(5_000, range.upperBound - range.lowerBound + 1)
        guard count > 0 else { return }
        let currentHandle = handle
        let startLine = UInt64(range.lowerBound)
        let requestedCount = UInt64(count)
        Task.detached(priority: .userInitiated) {
            guard case let .success(page) = VirtualizedDocumentBridge.readLines(
                handle: currentHandle,
                startLine: startLine,
                lineCount: requestedCount,
                maxCharsPerLine: 16_384
            ) else { return }
            let joined = page.lines.map(\.text).joined(separator: "\n")
            await MainActor.run {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(joined, forType: .string)
            }
        }
    }

    private func prefetchVisiblePages() {
        let rect = enclosingScrollView?.documentVisibleRect ?? visibleRect
        let lh = lineHeight
        let firstLine = max(0, Int(floor(rect.minY / lh)))
        let lastLine = min(max(0, lineCount - 1), Int(ceil(rect.maxY / lh)))
        let firstPage = firstLine / Self.pageSize
        let lastPage = lastLine / Self.pageSize
        let maxPage = max(0, (max(1, lineCount) - 1) / Self.pageSize)
        for page in max(0, firstPage - 1)...min(maxPage, lastPage + 1) {
            requestPageLoad(page)
        }
    }

    private func requestPageLoad(_ pageIndex: Int) {
        guard pageIndex >= 0 else { return }
        let startLine = pageIndex * Self.pageSize
        guard startLine < lineCount else { return }
        guard pageCache[pageIndex] == nil, !inFlightPages.contains(pageIndex) else { return }
        inFlightPages.insert(pageIndex)
        let currentHandle = handle
        let generation = loadGeneration
        let pageSize = Self.pageSize
        Task.detached(priority: .userInitiated) { [weak self] in
            let outcome = VirtualizedDocumentBridge.readLines(
                handle: currentHandle,
                startLine: UInt64(startLine),
                lineCount: UInt64(pageSize),
                maxCharsPerLine: 2_048
            )
            await MainActor.run { [weak self] in
                guard let self,
                      self.handle == currentHandle,
                      self.loadGeneration == generation else { return }
                self.inFlightPages.remove(pageIndex)
                if case let .success(page) = outcome {
                    self.pageCache[pageIndex] = page.lines
                    self.pageOrder.removeAll { $0 == pageIndex }
                    self.pageOrder.append(pageIndex)
                    while self.pageOrder.count > Self.maxCachedPages {
                        let evicted = self.pageOrder.removeFirst()
                        self.pageCache.removeValue(forKey: evicted)
                    }
                    self.needsDisplay = true
                }
            }
        }
    }

    /// Reads strictly from the in-memory page cache; never blocks AppKit drawing on FFI.
    private func cachedLineItem(at lineIndex: Int) -> VirtualizedDocumentBridge.LineItem? {
        let pageIndex = lineIndex / Self.pageSize
        let offsetInPage = lineIndex % Self.pageSize
        if let cached = pageCache[pageIndex] {
            return offsetInPage < cached.count ? cached[offsetInPage] : nil
        }
        requestPageLoad(pageIndex)
        return nil
    }

    override func draw(_ dirtyRect: NSRect) {
        let isDark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let resolvedTheme = MacIDEATheme.resolvedUITheme(isDark: isDark)
        let palette = CodeEditorPalette(
            isDark: isDark,
            theme: resolvedTheme,
            schemeID: editorColorSchemeID
        )
        palette.background.setFill()
        dirtyRect.fill()

        let gWidth = gutterWidth
        let gutterRect = NSRect(x: dirtyRect.minX, y: dirtyRect.minY, width: max(0, gWidth - dirtyRect.minX), height: dirtyRect.height)
        if gutterRect.width > 0 {
            palette.gutterBackground.setFill()
            gutterRect.fill()
            palette.gutterDivider.setFill()
            NSRect(x: gWidth - 1, y: dirtyRect.minY, width: 1, height: dirtyRect.height).fill()
        }

        let lh = lineHeight
        let firstLine = max(0, Int(floor(dirtyRect.minY / lh)))
        let lastLine = min(lineCount - 1, Int(ceil(dirtyRect.maxY / lh)))
        guard firstLine <= lastLine else { return }

        let codeFont = MacIDEATheme.editorFont(size: fontSize, weight: .regular)
        let gutterFont = MacIDEATheme.editorFont(size: max(10, fontSize - 1), weight: .regular)
        let rightAlign = NSMutableParagraphStyle()
        rightAlign.alignment = .right
        let codeAttrs: [NSAttributedString.Key: Any] = [
            .font: codeFont,
            .ligature: MacIDEATheme.editorLigatureAttribute,
            .foregroundColor: palette.text
        ]
        let truncatedAttrs: [NSAttributedString.Key: Any] = [
            .font: MacIDEATheme.editorFont(size: max(10, fontSize - 1.5), weight: .medium),
            .foregroundColor: NSColor.systemOrange
        ]
        let gutterAttrs: [NSAttributedString.Key: Any] = [
            .font: gutterFont,
            .foregroundColor: palette.unusedCode,
            .paragraphStyle: rightAlign
        ]

        let textX = gWidth + 10
        let baselinePad = max(1, (lh - fontSize) * 0.25)

        for line in firstLine...lastLine {
            let y = CGFloat(line) * lh
            let rowRect = NSRect(x: gWidth, y: y, width: bounds.width - gWidth, height: lh)

            if let selected = selectedLineRange, selected.contains(line) {
                palette.selection.withAlphaComponent(0.45).setFill()
                rowRect.fill()
            } else if let match = highlightMatch, Int(match.line) == line {
                palette.currentLine.setFill()
                rowRect.fill()
            }

            if showLineNumbers {
                let lineNumberStr = "\(line + 1)" as NSString
                lineNumberStr.draw(
                    in: NSRect(x: 4, y: y + baselinePad, width: gWidth - 14, height: lh),
                    withAttributes: gutterAttrs
                )
            }

            guard let item = cachedLineItem(at: line) else { continue }
            if let match = highlightMatch, Int(match.line) == line {
                let matchBytes = Int(match.matchByteLength ?? UInt64(max(0, highlightQueryLength)))
                if matchBytes > 0 {
                    let utf8 = item.text.utf8
                    let startByte = min(Int(match.column), utf8.count)
                    let endByte = min(startByte + matchBytes, utf8.count)
                    if startByte < endByte,
                       let startIndex = utf8.index(utf8.startIndex, offsetBy: startByte, limitedBy: utf8.endIndex),
                       let endIndex = utf8.index(utf8.startIndex, offsetBy: endByte, limitedBy: utf8.endIndex) {
                        let prefixWidth = (String(item.text[..<startIndex]) as NSString)
                            .size(withAttributes: codeAttrs).width
                        let matchedWidth = max(
                            4,
                            (String(item.text[startIndex..<endIndex]) as NSString)
                                .size(withAttributes: codeAttrs).width
                        )
                        NSColor.systemYellow.withAlphaComponent(isDark ? 0.32 : 0.45).setFill()
                        NSRect(x: textX + prefixWidth, y: y + 1, width: matchedWidth, height: lh - 2).fill()
                    }
                }
            }

            (item.text as NSString).draw(
                at: NSPoint(x: textX, y: y + baselinePad),
                withAttributes: codeAttrs
            )
            if item.truncated {
                let textWidth = (item.text as NSString).size(withAttributes: codeAttrs).width
                let badge = " … [\(item.fullByteLength) bytes]" as NSString
                badge.draw(
                    at: NSPoint(x: textX + textWidth + 6, y: y + baselinePad + 1),
                    withAttributes: truncatedAttrs
                )
            }
        }
    }
}
