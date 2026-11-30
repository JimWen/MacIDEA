import AppKit
import Testing
@testable import MacIDEA

@Suite("Text viewport layout")
@MainActor
struct TextViewportLayoutTests {
    @Test
    func unwrappedViewportKeepsDocumentWidthIndependentFromViewport() throws {
        let scrollView = NSScrollView()
        let textView = NSTextView()

        MacIDEATextViewportLayout.applyUnwrappedScrolling(to: textView, in: scrollView)

        #expect(scrollView.hasHorizontalScroller)
        #expect(textView.isHorizontallyResizable)
        let textContainer = try #require(textView.textContainer)
        #expect(!textContainer.widthTracksTextView)
        #expect(textContainer.containerSize.width == CGFloat.greatestFiniteMagnitude)
    }

    @Test
    func disabledSoftWrapReusesTheUnwrappedScrollingGeometry() throws {
        let scrollView = NSScrollView()
        let textView = NSTextView()
        textView.isHorizontallyResizable = false

        MacIDEATextViewportLayout.apply(to: textView, in: scrollView, softWrap: false)

        #expect(scrollView.hasHorizontalScroller)
        #expect(textView.isHorizontallyResizable)
        let textContainer = try #require(textView.textContainer)
        #expect(!textContainer.widthTracksTextView)
        #expect(textContainer.containerSize.width == CGFloat.greatestFiniteMagnitude)
    }

    @Test
    func enabledSoftWrapTracksPanelWidthAndHidesHorizontalScrolling() throws {
        let scrollView = NSScrollView()
        let textView = NSTextView()

        MacIDEATextViewportLayout.apply(to: textView, in: scrollView, softWrap: true)

        #expect(!scrollView.hasHorizontalScroller)
        #expect(!textView.isHorizontallyResizable)
        #expect(textView.isVerticallyResizable)
        #expect(textView.autoresizingMask.contains(.width))
        let textContainer = try #require(textView.textContainer)
        #expect(textContainer.widthTracksTextView)
    }

    @Test
    func togglingBackToUnwrappedRestoresWideDocumentGeometry() throws {
        let scrollView = NSScrollView()
        let textView = NSTextView()

        MacIDEATextViewportLayout.apply(to: textView, in: scrollView, softWrap: true)
        MacIDEATextViewportLayout.apply(to: textView, in: scrollView, softWrap: false)

        let textContainer = try #require(textView.textContainer)
        #expect(scrollView.hasHorizontalScroller)
        #expect(textView.isHorizontallyResizable)
        #expect(!textContainer.widthTracksTextView)
        #expect(textContainer.containerSize.width == CGFloat.greatestFiniteMagnitude)
    }

    @Test
    func softWrapAvailabilityFallsBackBeyondTheLargeFileLineThreshold() {
        #expect(MacIDEATextViewportLayout.isSoftWrapSupported(lineCount: 0))
        #expect(MacIDEATextViewportLayout.isSoftWrapSupported(lineCount: 1))
        #expect(
            MacIDEATextViewportLayout.isSoftWrapSupported(
                lineCount: MacIDEATextViewportLayout.softWrapMaximumLineCount
            )
        )
        #expect(
            !MacIDEATextViewportLayout.isSoftWrapSupported(
                lineCount: MacIDEATextViewportLayout.softWrapMaximumLineCount + 1
            )
        )
    }

    @Test
    func lineCountMatchesTheEditorLineIndexSemantics() {
        // 与 TextLineIndex 一致：\n 或独立 \r 结束一行，CRLF 只算一次，
        // 结尾换行不产生新行，空文本按 1 行。
        #expect(MacIDEATextViewportLayout.lineCount(of: "") == 1)
        #expect(MacIDEATextViewportLayout.lineCount(of: "single") == 1)
        #expect(MacIDEATextViewportLayout.lineCount(of: "a\nb") == 2)
        #expect(MacIDEATextViewportLayout.lineCount(of: "a\nb\n") == 2)
        #expect(MacIDEATextViewportLayout.lineCount(of: "\n\n") == 2)
        #expect(MacIDEATextViewportLayout.lineCount(of: "a\r\nb") == 2)
        #expect(MacIDEATextViewportLayout.lineCount(of: "a\r\nb\r\n") == 2)
        #expect(MacIDEATextViewportLayout.lineCount(of: "a\rb") == 2)
        #expect(MacIDEATextViewportLayout.lineCount(of: "a\r") == 1)
    }

    @Test
    func lineCountCrossesTheLargeFileThresholdInBothDirections() {
        let threshold = MacIDEATextViewportLayout.softWrapMaximumLineCount
        let atThreshold = String(repeating: "line\n", count: threshold - 1) + "last"
        #expect(MacIDEATextViewportLayout.lineCount(of: atThreshold) == threshold)
        #expect(MacIDEATextViewportLayout.isSoftWrapSupported(lineCount: MacIDEATextViewportLayout.lineCount(of: atThreshold)))

        // 外部重载把小文件换成超限内容：新内容本身要越过阈值。
        let overThreshold = atThreshold + "\nextra"
        #expect(MacIDEATextViewportLayout.lineCount(of: overThreshold) == threshold + 1)
        #expect(
            !MacIDEATextViewportLayout.isSoftWrapSupported(
                lineCount: MacIDEATextViewportLayout.lineCount(of: overThreshold)
            )
        )
    }

    @Test
    func softWrapResolutionJudgesTheIncomingContentOnPendingReplacement() {
        // 外部重载向上跨越：旧缓冲区很小，待显示内容超限 → 不生效。
        let threshold = MacIDEATextViewportLayout.softWrapMaximumLineCount
        let growCrossing = MacIDEATextViewportLayout.resolveSoftWrap(
            enabled: true,
            bufferedLineCount: 1,
            incomingLineCount: threshold + 1
        )
        #expect(!growCrossing.isEffective)
        #expect(!growCrossing.isAvailable)

        // 反向下跨越：旧缓冲区超大导致禁用，待显示内容回到阈值内 → 生效。
        let shrinkCrossing = MacIDEATextViewportLayout.resolveSoftWrap(
            enabled: true,
            bufferedLineCount: threshold + 1,
            incomingLineCount: 1
        )
        #expect(shrinkCrossing.isEffective)
        #expect(shrinkCrossing.isAvailable)

        // 无待替换时按缓冲区行数判定；开关关闭时永不生效。
        let bufferedDecision = MacIDEATextViewportLayout.resolveSoftWrap(
            enabled: true,
            bufferedLineCount: 1,
            incomingLineCount: nil
        )
        #expect(bufferedDecision.isEffective)
        #expect(bufferedDecision.isAvailable)

        let disabledDecision = MacIDEATextViewportLayout.resolveSoftWrap(
            enabled: false,
            bufferedLineCount: 1,
            incomingLineCount: 1
        )
        #expect(!disabledDecision.isEffective)
        #expect(disabledDecision.isAvailable)
    }

    @Test
    func softWrapDisablesForOversizedBytesOrLongSingleLines() {
        let longLine = String(repeating: "a", count: MacIDEATextViewportLayout.softWrapMaximumLineLength + 1)
        let metrics = MacIDEATextViewportLayout.metrics(of: longLine)
        #expect(metrics.lineCount == 1)
        #expect(metrics.maxLineLength == MacIDEATextViewportLayout.softWrapMaximumLineLength + 1)
        #expect(!MacIDEATextViewportLayout.isSoftWrapSupported(
            lineCount: metrics.lineCount,
            utf8ByteCount: metrics.utf8ByteCount,
            maxLineLength: metrics.maxLineLength
        ))

        let oversizedBytes = MacIDEATextViewportLayout.resolveSoftWrap(
            enabled: true,
            bufferedLineCount: 100,
            incomingLineCount: 100,
            utf8ByteCount: MacIDEATextViewportLayout.softWrapMaximumUTF8Bytes + 1,
            maxLineLength: 80
        )
        #expect(!oversizedBytes.isAvailable)
        #expect(!oversizedBytes.isEffective)
    }
}
