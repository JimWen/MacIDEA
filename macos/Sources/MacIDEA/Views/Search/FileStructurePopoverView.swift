import AppKit
import MacIDEACoreContracts
import SwiftUI

/// GoLand-aligned `File Structure (⌘F12)` filterable floating outline popup.
/// Displays active LSP document symbols or, for structured formats (JSON/YAML/XML/TOML),
/// the offline Rust `structuredInspect` outline with instant jump-to-line navigation.
struct FileStructurePopoverView: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var chrome: EditorChromeModel

    private struct OutlineEntry: Identifiable {
        let id: String
        let name: String
        let detail: String?
        let kindBadge: SymbolKindBadge.Style
        let depth: Int
        let line: Int
        let utf16Column: Int
    }

    @State private var query = ""
    @State private var selectedIndex = 0
    @State private var structuredEntries: [OutlineEntry] = []

    private var activeDocument: EditorDocument? { model.activeDocument }

    private var entries: [OutlineEntry] {
        guard let document = activeDocument else { return [] }
        let normalizedURL = document.url.standardizedFileURL
        var all: [OutlineEntry] = []
        if chrome.documentSymbolsURL == normalizedURL && !chrome.documentSymbols.isEmpty {
            flattenLspSymbols(chrome.documentSymbols, depth: 0, into: &all)
        } else {
            all = structuredEntries
        }
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return all }
        return all.filter {
            $0.name.lowercased().contains(needle)
                || ($0.detail?.lowercased().contains(needle) == true)
        }
    }

    var body: some View {
        ZStack {
            Color.clear
                .contentShape(Rectangle())
                .ignoresSafeArea()
                .onTapGesture { model.dismissFileStructurePopup() }

            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Image(systemName: "list.bullet.indent")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(MacIDEATheme.accent)
                    Text(activeDocument?.displayName ?? "File Structure")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(MacIDEATheme.primaryText)
                        .lineLimit(1)
                    QuickPopupFilterField(
                        target: .fileStructure,
                        placeholder: "Filter symbols or keys…",
                        text: $query,
                        onKeyEvent: handleKeyEvent
                    )
                    .frame(height: 20)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)

                Rectangle().fill(MacIDEATheme.divider).frame(height: 1)

                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        let visible = entries
                        if visible.isEmpty {
                            Text("No structure symbols found")
                                .font(MacIDEATheme.uiFont)
                                .foregroundStyle(MacIDEATheme.secondaryText)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 24)
                        } else {
                            ForEach(Array(visible.enumerated()), id: \.element.id) { index, item in
                                let isSelected = index == selectedIndex
                                HStack(spacing: 8) {
                                    Text(item.kindBadge.letter)
                                        .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                                        .foregroundStyle(isSelected ? Color.white : item.kindBadge.color)
                                        .frame(width: 16, height: 16)
                                        .background(
                                            RoundedRectangle(cornerRadius: 3)
                                                .fill(
                                                    isSelected
                                                        ? Color.white.opacity(0.2)
                                                        : item.kindBadge.color.opacity(0.16)
                                                )
                                        )
                                    Text(item.name)
                                        .font(.system(size: 12.5))
                                        .foregroundStyle(isSelected ? Color.white : MacIDEATheme.primaryText)
                                        .lineLimit(1)
                                    if let detail = item.detail, !detail.isEmpty {
                                        Text(detail)
                                            .font(.system(size: 11))
                                            .foregroundStyle(isSelected ? Color.white.opacity(0.8) : MacIDEATheme.tertiaryText)
                                            .lineLimit(1)
                                    }
                                    Spacer(minLength: 8)
                                    Text(":\(item.line + 1)")
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundStyle(isSelected ? Color.white.opacity(0.8) : MacIDEATheme.tertiaryText)
                                }
                                .padding(.leading, CGFloat(min(item.depth, 6)) * 14 + 10)
                                .padding(.trailing, 10)
                                .padding(.vertical, 5)
                                .background(
                                    RoundedRectangle(cornerRadius: 5)
                                        .fill(isSelected ? MacIDEATheme.accent : Color.clear)
                                )
                                .contentShape(Rectangle())
                                .onTapGesture { jump(to: item) }
                            }
                        }
                    }
                    .padding(6)
                }
                .frame(height: 360)
            }
            .frame(width: 520)
            .macideaPopupChrome()
            .padding(.top, 84)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .onChange(of: query) { _ in selectedIndex = 0 }
        .task(id: "\(activeDocument?.id.uuidString ?? "none"):\(activeDocument?.bufferRevision ?? 0)") {
            await loadStructure()
        }
    }

    private func loadStructure() async {
        structuredEntries = []
        guard let document = activeDocument else { return }
        let docID = document.id
        let expectedRevision = document.bufferRevision
        if !document.documentTier.isVirtualized,
           model.isStructuredDataDocument(document.url),
           document.text.utf8.count <= 4 * 1024 * 1024 {
            let payload = await model.inspectStructuredData(
                path: document.url.path,
                source: document.text,
                line: 0,
                utf16Column: 0
            )
            guard activeDocument?.id == docID,
                  activeDocument?.bufferRevision == expectedRevision else { return }
            let outlineItems = payload?.outline ?? []
            var flattened: [OutlineEntry] = []
            flattenStructuredOutline(outlineItems, depth: 0, into: &flattened)
            structuredEntries = flattened
        } else {
            model.refreshDocumentSymbols(for: document)
        }
    }

    private func flattenStructuredOutline(
        _ items: [RustCoreBridge.StructuredOutlineItemPayload],
        depth: Int,
        into output: inout [OutlineEntry]
    ) {
        for (idx, item) in items.enumerated() {
            let badge: SymbolKindBadge.Style = switch item.kind {
            case "object", "table": SymbolKindBadge.Style(letter: "{}", color: Color(red: 0.40, green: 0.66, blue: 0.96))
            case "array": SymbolKindBadge.Style(letter: "[]", color: Color(red: 0.85, green: 0.68, blue: 0.30))
            case "element": SymbolKindBadge.Style(letter: "<>", color: Color(red: 0.36, green: 0.78, blue: 0.62))
            default: SymbolKindBadge.Style(letter: "k", color: Color(red: 0.68, green: 0.52, blue: 0.92))
            }
            output.append(
                OutlineEntry(
                    id: "sd:\(depth):\(idx):\(item.line):\(item.path)",
                    name: item.name,
                    detail: item.detail,
                    kindBadge: badge,
                    depth: depth,
                    line: item.line,
                    utf16Column: item.utf16Column
                )
            )
            if let children = item.children, !children.isEmpty {
                flattenStructuredOutline(children, depth: depth + 1, into: &output)
            }
        }
    }

    private func flattenLspSymbols(
        _ symbols: [LanguageServerDocumentSymbol],
        depth: Int,
        into output: inout [OutlineEntry]
    ) {
        for symbol in symbols {
            output.append(
                OutlineEntry(
                    id: "lsp:\(depth):\(symbol.id)",
                    name: symbol.name,
                    detail: symbol.detail,
                    kindBadge: SymbolKindBadge.badge(for: symbol.kind),
                    depth: depth,
                    line: symbol.selectionRange.start.line,
                    utf16Column: symbol.selectionRange.start.utf16Column
                )
            )
            flattenLspSymbols(symbol.children, depth: depth + 1, into: &output)
        }
    }

    private func handleKeyEvent(_ event: NSEvent) -> Bool {
        let visible = entries
        switch event.keyCode {
        case 53: // Escape
            model.dismissFileStructurePopup()
            return true
        case 125: // Down
            guard !visible.isEmpty else { return true }
            selectedIndex = (selectedIndex + 1) % visible.count
            return true
        case 126: // Up
            guard !visible.isEmpty else { return true }
            selectedIndex = (selectedIndex - 1 + visible.count) % visible.count
            return true
        case 36, 76: // Return / Enter
            if visible.indices.contains(selectedIndex) {
                jump(to: visible[selectedIndex])
            }
            return true
        default:
            return false
        }
    }

    private func jump(to item: OutlineEntry) {
        guard let url = activeDocument?.url else { return }
        model.dismissFileStructurePopup()
        model.editorNavigationTarget = EditorNavigationTarget(
            url: url.standardizedFileURL,
            line: item.line,
            utf16Column: item.utf16Column,
            selectsWholeLine: false
        )
    }
}
