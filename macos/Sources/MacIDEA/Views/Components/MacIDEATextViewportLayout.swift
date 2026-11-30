import AppKit

enum MacIDEATextViewportLayout {
    /// Above these thresholds, soft wrap stays unavailable: rewrapping a huge
    /// buffer or a multi-megabyte single minified line on every pane resize
    /// would stall the main thread, so oversized documents keep unwrapped geometry.
    static let softWrapMaximumLineCount = 50_000
    static let softWrapMaximumUTF8Bytes = 4 * 1024 * 1024
    static let softWrapMaximumLineLength = 4_096

    struct TextWrapMetrics: Sendable {
        let lineCount: Int
        let utf8ByteCount: Int
        let maxLineLength: Int
    }

    static func isSoftWrapSupported(
        lineCount: Int,
        utf8ByteCount: Int = 0,
        maxLineLength: Int = 0
    ) -> Bool {
        lineCount <= softWrapMaximumLineCount
            && utf8ByteCount <= softWrapMaximumUTF8Bytes
            && maxLineLength <= softWrapMaximumLineLength
    }

    /// 按编辑器 `TextLineIndex` 的同一套行终止符语义统计文本行数，
    /// 用于在缓冲区尚未替换时判定"本次即将显示的内容"。
    static func lineCount(of text: String) -> Int {
        metrics(of: text).lineCount
    }

    /// Single-pass UTF-8 scan computing logical line count (matching `TextLineIndex`
    /// line-terminator semantics), byte size, and longest line length without
    /// NSString bridging or per-character Obj-C dispatch.
    static func metrics(of text: String) -> TextWrapMetrics {
        let utf8 = text.utf8
        let byteCount = utf8.count
        guard byteCount > 0 else {
            return TextWrapMetrics(lineCount: 1, utf8ByteCount: 0, maxLineLength: 0)
        }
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
        return TextWrapMetrics(
            lineCount: max(1, lines),
            utf8ByteCount: byteCount,
            maxLineLength: maxLineBytes
        )
    }

    /// 一次更新中软换行的最终判定。`incomingLineCount` 是待替换内容
    /// （外部重载、模型驱动整文替换）的行数：替换发生在 chrome 应用
    /// 之后，必须按它而不是旧缓冲区判定，否则大文件会先进入折行布局、
    /// 绕过重排保护；无待替换时用缓冲区 O(1) 行数即可。
    static func resolveSoftWrap(
        enabled: Bool,
        bufferedLineCount: Int,
        incomingLineCount: Int?,
        utf8ByteCount: Int = 0,
        maxLineLength: Int = 0
    ) -> (isAvailable: Bool, isEffective: Bool) {
        let lineCount = incomingLineCount ?? bufferedLineCount
        let isAvailable = isSoftWrapSupported(
            lineCount: lineCount,
            utf8ByteCount: utf8ByteCount,
            maxLineLength: maxLineLength
        )
        return (isAvailable, enabled && isAvailable)
    }

    /// Keep the document wider than the viewport so resizing a surrounding
    /// pane moves the viewport instead of rewrapping every line in the file.
    @MainActor
    static func applyUnwrappedScrolling(
        to textView: NSTextView,
        in scrollView: NSScrollView
    ) {
        scrollView.hasHorizontalScroller = true
        textView.isHorizontallyResizable = true
        textView.isVerticallyResizable = true
        textView.autoresizingMask = [.width]
        textView.minSize = .zero
        textView.maxSize = NSSize(
            width: CGFloat.greatestFiniteMagnitude,
            height: CGFloat.greatestFiniteMagnitude
        )
        textView.textContainer?.containerSize = NSSize(
            width: CGFloat.greatestFiniteMagnitude,
            height: CGFloat.greatestFiniteMagnitude
        )
        textView.textContainer?.widthTracksTextView = false
    }

    /// Applies the editor scroll geometry for the requested wrap mode. Soft
    /// wrap tracks the panel width and hides horizontal scrolling; disabling
    /// it restores the wide-document viewport used for cheap pane resizing.
    @MainActor
    static func apply(
        to textView: NSTextView,
        in scrollView: NSScrollView,
        softWrap: Bool
    ) {
        guard softWrap else {
            applyUnwrappedScrolling(to: textView, in: scrollView)
            return
        }
        scrollView.hasHorizontalScroller = false
        textView.isHorizontallyResizable = false
        textView.isVerticallyResizable = true
        textView.autoresizingMask = [.width]
        textView.minSize = .zero
        textView.maxSize = NSSize(
            width: CGFloat.greatestFiniteMagnitude,
            height: CGFloat.greatestFiniteMagnitude
        )
        textView.textContainer?.containerSize = NSSize(
            width: 0,
            height: CGFloat.greatestFiniteMagnitude
        )
        textView.textContainer?.widthTracksTextView = true
        // Autoresizing only reacts to later clip-view bounds changes; pin the
        // frame width now so toggling wraps immediately. Skip when the scroll
        // view has not been laid out yet (width <= 1) to avoid laying out the
        // entire document at 1pt width before SwiftUI assigns the real frame.
        let contentWidth = scrollView.contentSize.width
        if contentWidth > 1 {
            textView.setFrameSize(
                NSSize(width: contentWidth, height: textView.frame.height)
            )
        }
    }
}
