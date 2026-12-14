import Foundation

/// Performance tier assigned to an open `EditorDocument`.
///
/// - `standard`: <= 2 MiB, <= 50,000 lines, and <= 4,096 chars per line. Full IDE
///   intelligence (LSP, folding, diagnostics, soft wrap, symbols, runnables).
/// - `fastNative`: 2–20 MiB, > 50,000 lines, or > 4,096 chars on a single line.
///   Uses native `NSTextView` with LSP/folding/symbols/runnables/soft-wrap paused
///   and viewport-bounded highlighting for smooth editing and scrolling.
/// - `virtualized`: > 20 MiB (up to 2 GiB). Backed by Rust `memmap2` + `memchr`
///   handle (`VirtualizedDocumentBridge`) with O(1) viewport rendering.
enum EditorDocumentTier: Equatable, Sendable {
    static let fastNativeByteThreshold = 2 * 1024 * 1024
    static let virtualizedThresholdBytes = 20 * 1024 * 1024
    static let fastNativeLineThreshold = 50_000
    static let fastNativeMaxLineLengthThreshold = 4_096

    case standard
    case fastNative(byteCount: Int, lineCount: Int, maxLineLength: Int)
    case virtualized(handle: UInt64, byteCount: Int64, lineCount: Int)

    var isLargeFileMode: Bool {
        switch self {
        case .standard: return false
        case .fastNative, .virtualized: return true
        }
    }

    var isVirtualized: Bool {
        if case .virtualized = self { return true }
        return false
    }

    var virtualHandle: UInt64? {
        if case let .virtualized(handle, _, _) = self { return handle }
        return nil
    }

    static func classify(text: String) -> EditorDocumentTier {
        let utf8 = text.utf8
        let utf8Count = utf8.count
        guard utf8Count > 0 else { return .standard }

        // Match `MacIDEATextViewportLayout.metrics(of:)` / `TextLineIndex` line
        // terminator semantics (LF, CRLF, and lone CR) so exact-threshold buffers
        // classify consistently across editor layout and tier policy.
        var lines = 0
        var currentLineBytes = 0
        var maxLineBytes = 0
        var index = utf8.startIndex
        while index < utf8.endIndex {
            let byte = utf8[index]
            utf8.formIndex(after: &index)
            if byte == 0x0A {
                if currentLineBytes > maxLineBytes { maxLineBytes = currentLineBytes }
                currentLineBytes = 0
                lines += 1
            } else if byte == 0x0D {
                if index < utf8.endIndex && utf8[index] == 0x0A {
                    utf8.formIndex(after: &index)
                }
                if currentLineBytes > maxLineBytes { maxLineBytes = currentLineBytes }
                currentLineBytes = 0
                lines += 1
            } else {
                currentLineBytes += 1
            }
        }
        if currentLineBytes > 0 {
            if currentLineBytes > maxLineBytes { maxLineBytes = currentLineBytes }
            lines += 1
        }
        let lineCount = max(1, lines)
        return classify(metrics: .init(lineCount: lineCount, utf8ByteCount: utf8Count, maxLineLength: maxLineBytes))
    }

    static func classify(metrics: EditorTextWrapMetrics) -> EditorDocumentTier {
        let (utf8Count, lineCount, maxLineBytes) = (metrics.utf8ByteCount, metrics.lineCount, metrics.maxLineLength)
        if utf8Count > fastNativeByteThreshold
            || lineCount > fastNativeLineThreshold
            || maxLineBytes > fastNativeMaxLineLengthThreshold {
            return .fastNative(
                byteCount: utf8Count,
                lineCount: lineCount,
                maxLineLength: maxLineBytes
            )
        }
        return .standard
    }
}
