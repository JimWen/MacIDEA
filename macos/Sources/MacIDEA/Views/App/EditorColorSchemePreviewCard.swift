import AppKit
import SwiftUI

/// Live mini editor preview used in Settings → Editor → Color Scheme and Editor → Font.
/// Uses real CoreText/AppKit attributed drawing so font family, size, line height, and
/// OpenType ligatures (`!=`, `===`, `=>`, `->`, `:=`) match `CodeEditorView` verbatim.
struct EditorColorSchemePreviewCard: View {
    let scheme: EditorColorScheme
    var fontFamily: String? = nil
    var fontSize: CGFloat = 12
    var lineHeightMultiple: Double = 1.2
    var enableLigatures: Bool = false
    var showLigatureSample: Bool = false

    private func color(_ hex: String, fallback: Color = MacIDEATheme.primaryText) -> Color {
        if let ns = NSColor.fromHex(hex) {
            return Color(nsColor: ns)
        }
        return fallback
    }

    private var rowHeight: CGFloat {
        max(18, ceil(fontSize * CGFloat(lineHeightMultiple) * 1.18))
    }

    var body: some View {
        let bg = color(scheme.chrome.background)
        let gutter = color(scheme.chrome.gutterBackground)
        let divider = color(scheme.chrome.gutterDivider)
        let lineNum = color(scheme.chrome.lineNumber)
        let currentLine = color(scheme.chrome.currentLine)
        let s = scheme.syntax
        let lines = sampleLines(syntax: s)

        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                HStack(spacing: 0) {
                    Text(verbatim: "\(index + 1)")
                        .font(MacIDEATheme.editorSwiftUIFont(size: max(9, fontSize - 1), fontNameOverride: fontFamily))
                        .foregroundStyle(lineNum)
                        .frame(width: 30, alignment: .trailing)
                        .padding(.trailing, 8)
                        .frame(maxHeight: .infinity)
                        .background(gutter)
                    Rectangle()
                        .fill(divider)
                        .frame(width: 1)
                    EditorPreviewAttributedLine(
                        segments: line.segments,
                        fontFamily: fontFamily,
                        fontSize: fontSize,
                        enableLigatures: enableLigatures
                    )
                    .padding(.horizontal, 10)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                    .background(line.isHighlighted ? currentLine : Color.clear)
                }
                .frame(height: rowHeight)
            }
        }
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(bg)
        .clipShape(RoundedRectangle(cornerRadius: MacIDEATheme.Metrics.controlCornerRadius))
        .overlay {
            RoundedRectangle(cornerRadius: MacIDEATheme.Metrics.controlCornerRadius)
                .stroke(MacIDEATheme.panelBorder, lineWidth: 1)
        }
    }

    private struct PreviewSegment: Equatable {
        let text: String
        let hexColor: String
        let isBold: Bool
        let isItalic: Bool

        init(_ text: String, style: SyntaxTokenStyle) {
            self.text = text
            self.hexColor = style.foreground
            self.isBold = style.isBold
            self.isItalic = style.isItalic
        }
    }

    private struct PreviewLine {
        let isHighlighted: Bool
        let segments: [PreviewSegment]
    }

    private func sampleLines(syntax s: EditorSyntaxTokens) -> [PreviewLine] {
        var lines: [PreviewLine] = [
            PreviewLine(isHighlighted: false, segments: [
                PreviewSegment("// Editor typography & syntax preview", style: s.comment)
            ]),
            PreviewLine(isHighlighted: false, segments: [
                PreviewSegment("package ", style: s.keyword),
                PreviewSegment("workspace", style: s.text)
            ]),
            PreviewLine(isHighlighted: true, segments: [
                PreviewSegment("func ", style: s.keyword),
                PreviewSegment("IndexFiles", style: s.functionDeclaration),
                PreviewSegment("(root ", style: s.text),
                PreviewSegment("string", style: s.type),
                PreviewSegment(", limit ", style: s.text),
                PreviewSegment("int", style: s.type),
                PreviewSegment(") ", style: s.text),
                PreviewSegment("error", style: s.type),
                PreviewSegment(" {", style: s.text)
            ]),
            PreviewLine(isHighlighted: false, segments: [
                PreviewSegment("    cfg := ", style: s.text),
                PreviewSegment("Config", style: s.type),
                PreviewSegment("{", style: s.text),
                PreviewSegment("MaxDepth", style: s.property),
                PreviewSegment(": ", style: s.text),
                PreviewSegment("64", style: s.number),
                PreviewSegment(", ", style: s.text),
                PreviewSegment("Tag", style: s.property),
                PreviewSegment(": ", style: s.text),
                PreviewSegment("\"v0.4\"", style: s.string),
                PreviewSegment("}", style: s.text)
            ]),
            PreviewLine(isHighlighted: false, segments: [
                PreviewSegment("    if ", style: s.keyword),
                PreviewSegment("limit != ", style: s.text),
                PreviewSegment("0", style: s.number),
                PreviewSegment(" && cfg.", style: s.text),
                PreviewSegment("MaxDepth", style: s.property),
                PreviewSegment(" >= ", style: s.text),
                PreviewSegment("1", style: s.number),
                PreviewSegment(" { ", style: s.text),
                PreviewSegment("return ", style: s.keyword),
                PreviewSegment("scan", style: s.functionCall),
                PreviewSegment("(root) }", style: s.text)
            ])
        ]
        if showLigatureSample {
            lines.append(PreviewLine(isHighlighted: false, segments: [
                PreviewSegment("    // Ligatures: != === <= >= => -> := :: !== |>", style: s.comment)
            ]))
        }
        lines.append(PreviewLine(isHighlighted: false, segments: [
            PreviewSegment("}", style: s.text)
        ]))
        return lines
    }

    private struct EditorPreviewAttributedLine: NSViewRepresentable {
        let segments: [PreviewSegment]
        let fontFamily: String?
        let fontSize: CGFloat
        let enableLigatures: Bool

        func makeNSView(context: Context) -> PreviewLineNSView {
            PreviewLineNSView()
        }

        func updateNSView(_ nsView: PreviewLineNSView, context: Context) {
            nsView.configure(
                segments: segments,
                fontFamily: fontFamily,
                fontSize: fontSize,
                enableLigatures: enableLigatures
            )
        }
    }

    private final class PreviewLineNSView: NSView {
        private var attributedText = NSAttributedString()
        private var lastKey = ""

        override var isFlipped: Bool { true }

        func configure(
            segments: [PreviewSegment],
            fontFamily: String?,
            fontSize: CGFloat,
            enableLigatures: Bool
        ) {
            let key = "\(fontFamily ?? "")|\(fontSize)|\(enableLigatures)|\(segments.map { $0.text + $0.hexColor }.joined())"
            guard key != lastKey else { return }
            lastKey = key

            let result = NSMutableAttributedString()
            let ligatureValue = enableLigatures ? 1 : 0
            for seg in segments {
                var font = MacIDEATheme.editorFont(
                    size: fontSize,
                    weight: seg.isBold ? .bold : .regular,
                    fontNameOverride: fontFamily
                )
                if seg.isItalic {
                    font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask)
                }
                let color = NSColor.fromHex(seg.hexColor) ?? NSColor.labelColor
                result.append(NSAttributedString(string: seg.text, attributes: [
                    .font: font,
                    .foregroundColor: color,
                    .ligature: ligatureValue
                ]))
            }
            attributedText = result
            needsDisplay = true
        }

        override func draw(_ dirtyRect: NSRect) {
            let size = attributedText.size()
            let y = max(0, (bounds.height - size.height) * 0.5)
            attributedText.draw(at: NSPoint(x: 0, y: y))
        }
    }
}
