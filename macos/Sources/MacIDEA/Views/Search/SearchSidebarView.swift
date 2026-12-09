import SwiftUI
import MacIDEASearchModule

struct SearchSidebarView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var settings: AppSettings
    @FocusState private var searchFocused: Bool

    var body: some View {
        let _ = settings.compactModeEnabled
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("Search")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(MacIDEATheme.primaryText)
                Spacer()
                if model.isSearching {
                    ProgressView().controlSize(.mini)
                }
            }
            .padding(.horizontal, 13)
            .frame(height: MacIDEATheme.Metrics.toolWindowHeaderHeight)

            findContent
        }
    }

    private var findContent: some View {
        VStack(spacing: 0) {

            HStack(spacing: 7) {
                MacIDEASystemIcon(systemImage: "magnifyingglass")
                    .foregroundStyle(MacIDEATheme.secondaryText)
                TextField("Search files and contents", text: $model.searchQuery)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5))
                    .focused($searchFocused)
                if !model.searchQuery.isEmpty {
                    Button {
                        model.searchQuery = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                    }
                    .macideaIconButton()
                    .foregroundStyle(MacIDEATheme.secondaryText)
                }
                Button {
                    model.openProjectReplace(inheriting: model.projectSearchOptions)
                } label: {
                    Image(systemName: "arrow.left.arrow.right")
                }
                .macideaIconButton()
                .help("Replace in project")

                searchOptionsMenu
            }
            .padding(.horizontal, 9)
            .frame(height: 32)
            .background(MacIDEATheme.inputBackground)
            .clipShape(RoundedRectangle(cornerRadius: MacIDEATheme.Metrics.controlCornerRadius))
            .overlay {
                RoundedRectangle(cornerRadius: MacIDEATheme.Metrics.controlCornerRadius)
                    .stroke(MacIDEATheme.inputBorder, lineWidth: 1)
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 6)

            fileMaskField
                .padding(.horizontal, 10)
                .padding(.bottom, 10)

            Rectangle().fill(MacIDEATheme.divider).frame(height: 1)

            if model.searchQuery.isEmpty {
                VStack(spacing: 9) {
                    Image(systemName: "text.magnifyingglass")
                        .font(.system(size: 28, weight: .light))
                    Text("Search across the project")
                }
                .font(MacIDEATheme.uiFont)
                .foregroundStyle(MacIDEATheme.secondaryText)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if model.projectSearchMatches.isEmpty && !model.isSearching {
                Text("No matches")
                    .font(MacIDEATheme.uiFont)
                    .foregroundStyle(MacIDEATheme.secondaryText)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(model.projectSearchMatches) { result in
                            Button {
                                model.openSearchResult(result)
                            } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 6) {
                                        MacIDEASystemIcon(systemImage: "doc.text")
                                        Text(result.url.lastPathComponent)
                                            .font(.system(size: 12.5, weight: .medium))
                                        Spacer()
                                        if let line = result.line {
                                            Text(":\(line)")
                                                .foregroundStyle(MacIDEATheme.secondaryText)
                                        }
                                    }
                                    Text(result.preview)
                                        .font(.system(size: 11.5, design: .monospaced))
                                        .foregroundStyle(MacIDEATheme.secondaryText)
                                        .lineLimit(2)
                                }
                                .foregroundStyle(MacIDEATheme.primaryText)
                                .padding(.horizontal, 11)
                                .padding(.vertical, 8)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .macideaPointer()
                            .macideaContextMenu {
                                [
                                    .action("Open", systemImage: "doc.text", action: {
                                        model.openSearchResult(result)
                                    }),
                                    .action("Show in Finder", systemImage: "folder", action: {
                                        model.revealProjectItemInFinder(result.url)
                                    }),
                                    .submenu("Copy Path / Reference", items: [
                                        .action("Copy Path", action: {
                                            model.copyProjectItemPath(result.url, relative: false)
                                        }),
                                        .action("Copy Relative Path", action: {
                                            model.copyProjectItemPath(result.url, relative: true)
                                        })
                                    ])
                                ]
                            }
                            Rectangle().fill(MacIDEATheme.divider).frame(height: 1)
                        }
                    }
                }
            }
        }
        .task(id: "\(model.searchQuery)|\(model.projectSearchOptions.cacheKey)|\(model.isProjectSearchPresented)") {
            guard !model.isProjectSearchPresented else { return }
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            await model.searchProject(options: model.projectSearchOptions)
        }
        .onAppear { searchFocused = true }
        // 侧栏已经打开时再次按 Cmd+Shift+F，靠令牌变化把焦点移回输入框。
        .onChange(of: model.searchSidebarFocusRequest) { _ in searchFocused = true }
    }

    private var fileMaskField: some View {
        HStack(spacing: 7) {
            MacIDEASystemIcon(systemImage: "line.3.horizontal.decrease")
                .foregroundStyle(
                    model.projectSearchOptions.fileMask.isEmpty ? MacIDEATheme.secondaryText : MacIDEATheme.accent
                )
            TextField("File mask, e.g. *.java, *.kt", text: $model.projectSearchOptions.fileMask)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
                .help("Comma-separated glob patterns. Empty searches every file.")
            if !model.projectSearchOptions.fileMask.isEmpty {
                Button {
                    model.projectSearchOptions.fileMask = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                }
                .macideaIconButton()
                .foregroundStyle(MacIDEATheme.secondaryText)
            }
        }
        .padding(.horizontal, 9)
        .frame(height: 28)
        .background(MacIDEATheme.inputBackground)
        .clipShape(RoundedRectangle(cornerRadius: MacIDEATheme.Metrics.controlCornerRadius))
        .overlay {
            RoundedRectangle(cornerRadius: MacIDEATheme.Metrics.controlCornerRadius)
                .stroke(MacIDEATheme.inputBorder, lineWidth: 1)
        }
    }

    private var searchOptionsMenu: some View {
        Menu {
            Toggle("Match Case", isOn: $model.projectSearchOptions.caseSensitive)
            Toggle("Whole Words", isOn: $model.projectSearchOptions.wholeWords)
            Toggle("Regular Expression", isOn: $model.projectSearchOptions.regularExpression)
        } label: {
            Image(systemName: "slider.horizontal.3")
                .foregroundStyle(model.projectSearchOptions == .default ? MacIDEATheme.secondaryText : MacIDEATheme.accent)
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .macideaPointer()
        .help("Search options")
    }
}
