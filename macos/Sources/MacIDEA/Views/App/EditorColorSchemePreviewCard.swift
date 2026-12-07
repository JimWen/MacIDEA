import AppKit
import SwiftUI

/// Live mini editor preview used in Settings → Editor → Color Scheme.
/// Renders representative Go/Rust/Python tokens using the active `EditorColorScheme`.
struct EditorColorSchemePreviewCard: View {
    let scheme: EditorColorScheme

    private func color(_ hex: String, fallback: Color = MacIDEATheme.primaryText) -> Color {
        if let ns = NSColor.fromHex(hex) {
            return Color(nsColor: ns)
        }
        return fallback
    }

    private func tokenText(
        _ text: String,
        style: SyntaxTokenStyle
    ) -> Text {
        var styled = Text(verbatim: text)
            .foregroundColor(color(style.foreground))
        if style.isBold {
            styled = styled.bold()
        }
        if style.isItalic {
            styled = styled.italic()
        }
        return styled
    }

    var body: some View {
        let bg = color(scheme.chrome.background)
        let gutter = color(scheme.chrome.gutterBackground)
        let divider = color(scheme.chrome.gutterDivider)
        let lineNum = color(scheme.chrome.lineNumber)
        let currentLine = color(scheme.chrome.currentLine)
        let s = scheme.syntax

        VStack(alignment: .leading, spacing: 0) {
            previewLine(1, gutter: gutter, divider: divider, lineNum: lineNum, highlight: nil) {
                tokenText("// GoLand-style decoupled scheme preview", style: s.comment)
            }
            previewLine(2, gutter: gutter, divider: divider, lineNum: lineNum, highlight: nil) {
                tokenText("package ", style: s.keyword)
                    + tokenText("workspace", style: s.text)
            }
            previewLine(3, gutter: gutter, divider: divider, lineNum: lineNum, highlight: currentLine) {
                tokenText("func ", style: s.keyword)
                    + tokenText("IndexFiles", style: s.functionDeclaration)
                    + tokenText("(root ", style: s.text)
                    + tokenText("string", style: s.type)
                    + tokenText(", limit ", style: s.text)
                    + tokenText("int", style: s.type)
                    + tokenText(") ", style: s.text)
                    + tokenText("error", style: s.type)
                    + tokenText(" {", style: s.text)
            }
            previewLine(4, gutter: gutter, divider: divider, lineNum: lineNum, highlight: nil) {
                tokenText("    cfg := ", style: s.text)
                    + tokenText("Config", style: s.type)
                    + tokenText("{", style: s.text)
                    + tokenText("MaxDepth", style: s.property)
                    + tokenText(": ", style: s.text)
                    + tokenText("64", style: s.number)
                    + tokenText(", ", style: s.text)
                    + tokenText("Tag", style: s.property)
                    + tokenText(": ", style: s.text)
                    + tokenText("\"v0.4\"", style: s.string)
                    + tokenText("}", style: s.text)
            }
            previewLine(5, gutter: gutter, divider: divider, lineNum: lineNum, highlight: nil) {
                tokenText("    return ", style: s.keyword)
                    + tokenText("scan", style: s.functionCall)
                    + tokenText("(root, cfg.", style: s.text)
                    + tokenText("MaxDepth", style: s.property)
                    + tokenText(")", style: s.text)
            }
            previewLine(6, gutter: gutter, divider: divider, lineNum: lineNum, highlight: nil) {
                tokenText("}", style: s.text)
            }
        }
        .font(.custom("JetBrainsMono-Regular", size: 11.5))
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(bg)
        .clipShape(RoundedRectangle(cornerRadius: MacIDEATheme.Metrics.controlCornerRadius))
        .overlay {
            RoundedRectangle(cornerRadius: MacIDEATheme.Metrics.controlCornerRadius)
                .stroke(MacIDEATheme.panelBorder, lineWidth: 1)
        }
    }

    private func previewLine(
        _ number: Int,
        gutter: Color,
        divider: Color,
        lineNum: Color,
        highlight: Color?,
        content: () -> Text
    ) -> some View {
        HStack(spacing: 0) {
            Text(verbatim: "\(number)")
                .foregroundColor(lineNum)
                .frame(width: 28, alignment: .trailing)
                .padding(.trailing, 8)
                .background(gutter)
            Rectangle()
                .fill(divider)
                .frame(width: 1)
            content()
                .lineLimit(1)
                .padding(.horizontal, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(highlight ?? Color.clear)
        }
        .frame(height: 19)
    }
}
