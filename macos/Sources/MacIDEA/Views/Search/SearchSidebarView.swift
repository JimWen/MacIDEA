import SwiftUI
import MacIDEASearchModule

struct SearchSidebarView: View {
    private enum Mode: String, CaseIterable {
        case find
        case todo
    }

    @EnvironmentObject private var model: AppModel
    @FocusState private var searchFocused: Bool
    @State private var mode: Mode = .find
    @State private var todoItems: [TodoItem] = []
    @State private var todoScannedFiles = 0
    @State private var todoTruncated = false
    @State private var isScanningTodos = false
    @State private var todoFilterKind: TodoMarkerKind?
    @State private var todoQuery = ""
    @State private var todoScanTask: Task<Void, Never>?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                HStack(spacing: 4) {
                    modeTab("Search", mode: .find)
                    modeTab("TODO", mode: .todo)
                }
                Spacer()
                if mode == .find, model.isSearching {
                    ProgressView().controlSize(.mini)
                } else if mode == .todo {
                    if isScanningTodos {
                        ProgressView().controlSize(.mini)
                    } else {
                        Button {
                            refreshTodos()
                        } label: {
                            Image(systemName: "arrow.clockwise")
                        }
                        .macideaIconButton()
                        .help("Rescan TODOs")
                    }
                }
            }
            .padding(.horizontal, 13)
            .frame(height: MacIDEATheme.Metrics.toolWindowHeaderHeight)

            if mode == .todo {
                todoContent
            } else {
                findContent
            }
        }
        .onChange(of: mode) { nextMode in
            if nextMode == .todo, todoItems.isEmpty, !isScanningTodos {
                refreshTodos()
            }
        }
        .onChange(of: model.workspaceURL) { _ in
            todoItems = []
            if mode == .todo {
                refreshTodos()
            }
        }
        .onDisappear {
            todoScanTask?.cancel()
        }
    }

    private func modeTab(_ title: LocalizedStringKey, mode target: Mode) -> some View {
        let isSelected = mode == target
        return Button {
            mode = target
        } label: {
            Text(title)
                .font(.system(size: 12.5, weight: isSelected ? .semibold : .regular))
                .foregroundStyle(isSelected ? MacIDEATheme.primaryText : MacIDEATheme.secondaryText)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: MacIDEATheme.Metrics.cornerRadius)
                        .fill(isSelected ? MacIDEATheme.subtleSelection : Color.clear)
                )
        }
        .buttonStyle(.plain)
        .macideaPointer()
    }

    private func refreshTodos() {
        todoScanTask?.cancel()
        guard let workspaceURL = model.workspaceURL else {
            todoItems = []
            todoScannedFiles = 0
            todoTruncated = false
            isScanningTodos = false
            return
        }
        isScanningTodos = true
        todoScanTask = Task {
            let result = await MacTodoScanner.scan(workspaceURL: workspaceURL)
            guard !Task.isCancelled else { return }
            todoItems = result.items
            todoScannedFiles = result.scannedFileCount
            todoTruncated = result.truncated
            isScanningTodos = false
        }
    }

    private var filteredTodoItems: [TodoItem] {
        let query = todoQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        return todoItems.filter { item in
            if let kind = todoFilterKind, item.kind != kind { return false }
            if !query.isEmpty {
                return item.text.localizedCaseInsensitiveContains(query)
                    || item.relativePath.localizedCaseInsensitiveContains(query)
            }
            return true
        }
    }

    private var todoContent: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                MacIDEASystemIcon(systemImage: "magnifyingglass")
                    .foregroundStyle(MacIDEATheme.secondaryText)
                TextField("Filter TODOs", text: $todoQuery)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5))
                if !todoQuery.isEmpty {
                    Button { todoQuery = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                    }
                    .macideaIconButton()
                    .foregroundStyle(MacIDEATheme.secondaryText)
                }
            }
            .padding(.horizontal, 9)
            .frame(height: 30)
            .background(MacIDEATheme.inputBackground)
            .clipShape(RoundedRectangle(cornerRadius: MacIDEATheme.Metrics.controlCornerRadius))
            .overlay {
                RoundedRectangle(cornerRadius: MacIDEATheme.Metrics.controlCornerRadius)
                    .stroke(MacIDEATheme.inputBorder, lineWidth: 1)
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 6)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 5) {
                    todoFilterPill("All", count: todoItems.count, kind: nil)
                    ForEach(TodoMarkerKind.allCases) { kind in
                        let count = todoItems.filter { $0.kind == kind }.count
                        todoFilterPill(kind.rawValue, count: count, kind: kind)
                    }
                }
                .padding(.horizontal, 10)
            }
            .padding(.bottom, 8)

            Rectangle().fill(MacIDEATheme.divider).frame(height: 1)

            if todoTruncated {
                HStack(spacing: 6) {
                    Image(systemName: "info.circle")
                        .font(.system(size: 10.5))
                        .foregroundStyle(MacIDEATheme.warning)
                    Text("TODO scan truncated after \(todoScannedFiles) files (\(todoItems.count) items shown)")
                        .font(.system(size: 11))
                        .foregroundStyle(MacIDEATheme.secondaryText)
                        .lineLimit(2)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(MacIDEATheme.warning.opacity(0.08))
                Rectangle().fill(MacIDEATheme.divider).frame(height: 1)
            }

            let matches = filteredTodoItems
            if isScanningTodos && todoItems.isEmpty {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if matches.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "checklist")
                        .font(.system(size: 24, weight: .light))
                    Text("No TODO items found")
                }
                .font(MacIDEATheme.uiFont)
                .foregroundStyle(MacIDEATheme.secondaryText)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(matches) { item in
                            Button {
                                model.openTodoItem(item)
                            } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 6) {
                                        Text(verbatim: item.kind.rawValue)
                                            .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                                            .foregroundStyle(todoKindColor(item.kind))
                                            .padding(.horizontal, 4)
                                            .padding(.vertical, 1)
                                            .background(todoKindColor(item.kind).opacity(0.16))
                                            .clipShape(RoundedRectangle(cornerRadius: 3))
                                        Text(verbatim: item.relativePath)
                                            .font(.system(size: 11.5, weight: .medium))
                                            .foregroundStyle(MacIDEATheme.primaryText)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                        Spacer(minLength: 4)
                                        Text(verbatim: ":\(item.line)")
                                            .font(.system(size: 10.5, design: .monospaced))
                                            .foregroundStyle(MacIDEATheme.tertiaryText)
                                    }
                                    Text(verbatim: item.text)
                                        .font(.system(size: 11.5))
                                        .foregroundStyle(MacIDEATheme.secondaryText)
                                        .lineLimit(2)
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                                .macideaRowHover(cornerRadius: 0)
                            }
                            .buttonStyle(MacIDEATreeRowButtonStyle())
                            .macideaPointer()
                        }
                    }
                }
                .macideaScrollViewChrome(usesCompactScrollers: true)
            }
        }
    }

    private func todoFilterPill(_ title: String, count: Int, kind: TodoMarkerKind?) -> some View {
        let isSelected = todoFilterKind == kind
        return Button {
            todoFilterKind = kind
        } label: {
            Text(verbatim: "\(title) (\(count))")
                .font(.system(size: 10.5, weight: isSelected ? .semibold : .regular))
                .foregroundStyle(isSelected ? Color.white : MacIDEATheme.secondaryText)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(
                    RoundedRectangle(cornerRadius: 4)
                        .fill(isSelected ? MacIDEATheme.accent : MacIDEATheme.badgeBackground)
                )
        }
        .buttonStyle(.plain)
        .macideaPointer()
    }

    private func todoKindColor(_ kind: TodoMarkerKind) -> Color {
        switch kind {
        case .todo: MacIDEATheme.accent
        case .fixme: MacIDEATheme.error
        case .hack: MacIDEATheme.warning
        case .note: MacIDEATheme.success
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
