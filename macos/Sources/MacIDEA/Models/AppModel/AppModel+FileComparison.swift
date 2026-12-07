import Foundation
import MacIDEAGitModule
import MacIDEALocalHistoryModule

struct FileComparisonSession: Identifiable {
    let id: UUID
    let title: String
    let leftTitle: String
    let rightTitle: String
    let fileExtension: String
    let rows: [DiffRow]

    init(
        id: UUID = UUID(),
        title: String,
        leftTitle: String,
        rightTitle: String,
        fileExtension: String,
        rows: [DiffRow]
    ) {
        self.id = id
        self.title = title
        self.leftTitle = leftTitle
        self.rightTitle = rightTitle
        self.fileExtension = fileExtension
        self.rows = rows
    }
}

@MainActor
extension AppModel {
    func selectFileForCompare(_ url: URL) {
        let normalized = url.standardizedFileURL
        guard !services.fileOperations.isDirectory(at: normalized) else { return }
        pendingCompareFileURL = normalized
        showNotification("Selected \(normalized.lastPathComponent) for comparison")
    }

    func clearPendingCompareFile() {
        pendingCompareFileURL = nil
    }

    func compareWithSelectedFile(_ secondURL: URL) async {
        guard let firstURL = pendingCompareFileURL else { return }
        pendingCompareFileURL = nil
        await compareFiles(left: firstURL, right: secondURL)
    }

    func compareFileWithChosenFile(_ leftURL: URL) async {
        guard let rightURL = platformUI.chooseFile(title: "Compare With File", prompt: "Compare") else {
            return
        }
        await compareFiles(left: leftURL, right: rightURL)
    }

    private static let maxComparisonBytes = 16 * 1024 * 1024
    private static let maxComparisonLines = 200_000

    func compareFileWithClipboard(_ url: URL) async {
        let normalized = url.standardizedFileURL
        guard let clipboardText = platformUI.readClipboardString() else {
            showNotification("Clipboard does not contain text to compare")
            return
        }
        guard let fileText = await loadComparableText(for: normalized) else {
            showNotification("Could not read text from \(normalized.lastPathComponent)")
            return
        }
        guard Self.isWithinComparisonBudget(left: clipboardText, right: fileText) else {
            showNotification("Comparison skipped: content exceeds 16 MB or 200,000-line interactive diff limit")
            return
        }
        let maxLines = Self.maxComparisonLines
        let rows = await Task.detached(priority: .userInitiated) {
            Self.computeComparisonRows(old: clipboardText, current: fileText, maxLines: maxLines)
        }.value
        presentFileComparison(FileComparisonSession(
            title: "\(normalized.lastPathComponent) ↔ Clipboard",
            leftTitle: "Clipboard",
            rightTitle: displayComparisonPath(for: normalized),
            fileExtension: normalized.pathExtension,
            rows: rows
        ))
    }

    func compareFiles(left leftURL: URL, right rightURL: URL) async {
        let leftNormalized = leftURL.standardizedFileURL
        let rightNormalized = rightURL.standardizedFileURL
        guard let leftText = await loadComparableText(for: leftNormalized) else {
            showNotification("Could not read text from \(leftNormalized.lastPathComponent)")
            return
        }
        guard let rightText = await loadComparableText(for: rightNormalized) else {
            showNotification("Could not read text from \(rightNormalized.lastPathComponent)")
            return
        }
        guard Self.isWithinComparisonBudget(left: leftText, right: rightText) else {
            showNotification("Comparison skipped: files exceed 16 MB or 200,000-line interactive diff limit")
            return
        }
        let maxLines = Self.maxComparisonLines
        let rows = await Task.detached(priority: .userInitiated) {
            Self.computeComparisonRows(old: leftText, current: rightText, maxLines: maxLines)
        }.value
        presentFileComparison(FileComparisonSession(
            title: "\(leftNormalized.lastPathComponent) ↔ \(rightNormalized.lastPathComponent)",
            leftTitle: displayComparisonPath(for: leftNormalized),
            rightTitle: displayComparisonPath(for: rightNormalized),
            fileExtension: rightNormalized.pathExtension.isEmpty
                ? leftNormalized.pathExtension
                : rightNormalized.pathExtension,
            rows: rows
        ))
    }

    private nonisolated static func computeComparisonRows(
        old: String,
        current: String,
        maxLines: Int
    ) -> [DiffRow] {
        if let computed = RustCoreBridge().computeDiff(
            oldText: old,
            newText: current,
            includeIntraline: true,
            maxLines: maxLines
        ) {
            IntralineDiffHighlighter.seedCache(from: computed)
            return computed.rows.enumerated().map { index, row in
                let kind: DiffRowKind = switch row.kind {
                case "changed": .changed
                case "addition": .addition
                case "removal": .removal
                case "information": .information
                default: .context
                }
                return DiffRow(
                    oldLine: row.oldLine,
                    newLine: row.newLine,
                    left: row.left,
                    right: row.right,
                    kind: kind,
                    hunkID: row.hunkId,
                    sequence: index
                )
            }
        }
        return LocalHistoryDiffBuilder.rows(old: old, current: current).map(DiffRow.init)
    }

    private static func isWithinComparisonBudget(left: String, right: String) -> Bool {
        guard left.utf8.count <= maxComparisonBytes,
              right.utf8.count <= maxComparisonBytes else { return false }
        let leftLines = left.utf8.reduce(1) { $0 + ($1 == 10 ? 1 : 0) }
        let rightLines = right.utf8.reduce(1) { $0 + ($1 == 10 ? 1 : 0) }
        return leftLines <= maxComparisonLines && rightLines <= maxComparisonLines
    }

    func closeFileComparison() {
        activeFileComparison = nil
    }

    private func presentFileComparison(_ session: FileComparisonSession) {
        selectedChange = nil
        closeGitCommitDiff()
        closeBranchComparison()
        activeFileComparison = session
    }

    private func displayComparisonPath(for url: URL) -> String {
        let relative = relativePath(for: url)
        return relative.isEmpty ? url.lastPathComponent : relative
    }

    private func loadComparableText(for url: URL) async -> String? {
        if let openDocument = openDocuments.first(where: { $0.url.standardizedFileURL == url }) {
            return openDocument.text
        }
        let fileOperations = services.fileOperations
        return await Task.detached(priority: .userInitiated) {
            try? fileOperations.readDocumentText(from: url)
        }.value
    }
}
