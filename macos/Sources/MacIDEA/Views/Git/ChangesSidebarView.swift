import AppKit
import SwiftUI
import MacIDEAGitModule

struct ChangesSidebarView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        if let feature = model.gitFeatureIfActive {
            GitChangesSidebarContent(feature: feature)
        } else {
            ProgressView()
                .task { _ = await model.activateGitModule() }
        }
    }
}

private struct GitChangesSidebarContent: View {
    private let changeRowHeight: CGFloat = 24
    @ObservedObject var feature: GitFeatureModel
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var settings: AppSettings
    @State private var selectedTab = CommitTab.commit
    @State private var trackedExpanded = true
    @State private var untrackedExpanded = true
    @State private var stashMessage = "WIP"
    @State private var includeUntracked = true
    @State private var selectedStash: GitStash?
    @State private var selectedShelf: GitShelfEntry?
    @State private var pendingDropStash: GitStash?
    @State private var pendingDropShelf: GitShelfEntry?
    @State private var pendingDiscardSelection: [GitChange] = []
    @State private var selection = GitChangeSelection()
    @State private var sectionsCache = GitChangeSectionsCache()

    var body: some View {
        let _ = MacIDEASignpost.bodyEvaluated("ChangesSidebarView")
        VStack(spacing: 0) {
            tabHeader
            if model.availableGitRepositoryRoots.count > 1 {
                GitRepositoryPicker()
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
            }
            Rectangle().fill(MacIDEATheme.divider).frame(height: 1)

            GitChangesOperationStatus(feature: feature, editor: feature.interactiveRebase)

            if let conflict = model.pendingStashRestoreConflict {
                if model.isStashRestoreConflictNoticeVisible {
                    GitStashRestoreConflictBanner(conflict: conflict)
                } else {
                    HStack(spacing: 7) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(MacIDEATheme.warning)
                        Text("Stash restore needs attention")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(MacIDEATheme.primaryText)
                        Spacer(minLength: 0)
                        Button("Review") { model.showStashRestoreConflictNotice() }
                            .controlSize(.small)
                            .macideaPointer()
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(MacIDEATheme.raised)
                }
                Rectangle().fill(MacIDEATheme.divider).frame(height: 1)
            }

            if model.gitRepositoryRoot == nil {
                noRepository
            } else if selectedTab == .shelf {
                shelfContent
            } else {
                commitContent
            }
        }
        .background(model.workbenchBackgroundFeature.hasImage ? Color.clear : MacIDEATheme.sidebar)
        .onAppear {
            if let request = model.requestedCommitSidebarTab {
                selectedTab = request.tab == .shelf ? .shelf : .commit
            }
            selectRequestedStashIfNeeded()
            if let id = feature.selectedChange?.id {
                selection.select(id, orderedIDs: visibleChangeIDs, command: false, shift: false)
            }
        }
        .onChange(of: visibleChangeIDs) { selection.retain($0) }
        .onChange(of: model.commitEditorRequestVersion) { _ in selectedTab = .commit }
        .onChange(of: model.requestedCommitSidebarTab) { request in
            guard let request else { return }
            selectedTab = request.tab == .shelf ? .shelf : .commit
        }
        .modifier(GitPatchPresentation(editor: feature.patchExchange, surface: .changes))
        .onChange(of: model.requestedStashReference) { _ in
            selectRequestedStashIfNeeded()
        }
        .confirmationDialog(
            "Discard changes to selected files?",
            isPresented: Binding(get: { !pendingDiscardSelection.isEmpty },
                                 set: { if !$0 { pendingDiscardSelection = [] } }),
            titleVisibility: .visible
        ) {
            Button("Discard Changes", role: .destructive) {
                let changes = pendingDiscardSelection
                pendingDiscardSelection = []
                Task { await feature.discardChanges(changes) }
            }
            Button("Cancel", role: .cancel) { pendingDiscardSelection = [] }
        } message: {
            VStack(alignment: .leading) {
                Text(pendingDiscardSelection.map(\.path).joined(separator: "\n"))
                Text("This action cannot be undone by MacIDEA. Untracked files will be deleted.")
            }
        }
        .confirmationDialog(
            "Drop \(pendingDropStash?.reference ?? "stash")?",
            isPresented: Binding(
                get: { pendingDropStash != nil },
                set: { if !$0 { pendingDropStash = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Drop Stash", role: .destructive) {
                guard let pendingDropStash else { return }
                self.pendingDropStash = nil
                Task { await model.dropStash(pendingDropStash) }
            }
            .macideaPointer()
            Button("Cancel", role: .cancel) {
                pendingDropStash = nil
            }
            .macideaPointer()
        } message: {
            Text("This removes the stash from Git and cannot be undone.")
        }
        .confirmationDialog(
            "Drop this shelf?",
            isPresented: Binding(
                get: { pendingDropShelf != nil },
                set: { if !$0 { pendingDropShelf = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Drop Shelf", role: .destructive) {
                guard let pendingDropShelf else { return }
                self.pendingDropShelf = nil
                Task { await model.dropShelf(pendingDropShelf) }
            }
            .macideaPointer()
            Button("Cancel", role: .cancel) { pendingDropShelf = nil }
                .macideaPointer()
        } message: {
            Text("This removes the saved patch from MacIDEA and cannot be undone.")
        }

    }

    private var tabHeader: some View {
        HStack(spacing: 7) {
            ForEach(CommitTab.allCases) { tab in
                Button {
                    selectedTab = tab
                } label: {
                    Text(LocalizedStringKey(tab.title))
                        .font(.system(size: MacIDEATheme.Commit.toolbarFontSize, weight: tab == selectedTab ? .semibold : .regular))
                        .foregroundStyle(tab == selectedTab ? MacIDEATheme.primaryText : MacIDEATheme.secondaryText)
                        .padding(.horizontal, MacIDEATheme.Commit.tabItemHorizontalPadding)
                        .padding(.vertical, MacIDEATheme.Commit.tabItemVerticalPadding)
                        .macideaRowHover(
                            isActive: tab == selectedTab,
                            cornerRadius: MacIDEATheme.Metrics.cornerRadius,
                            activeBackground: MacIDEATheme.subtleSelection,
                            hoverBackground: MacIDEATheme.hoverBackground
                        )
                }
                .buttonStyle(.plain)
            }
            Spacer()
            GitPatchToolbar(feature: feature)
        }
        .padding(.horizontal, 10)
        .frame(height: MacIDEATheme.Metrics.toolWindowHeaderHeight)
        .background(model.workbenchBackgroundFeature.hasImage ? Color.clear : MacIDEATheme.toolHeader)
    }

    private var commitContent: some View {
        GeometryReader { geometry in
            let toolbarHeight = MacIDEATheme.Commit.toolbarHeight
            let minimumListHeight = MacIDEATheme.Commit.listMinimumHeight
            let minimumCommitHeight = MacIDEATheme.Commit.areaMinimumHeight
            let availableCommitHeight = geometry.size.height
                - toolbarHeight
                - SplitHandleView.thickness
                - minimumListHeight
            let maximumCommitHeight = max(
                minimumCommitHeight,
                availableCommitHeight
            )

            VStack(spacing: 0) {
                commitToolbar
                Rectangle().fill(MacIDEATheme.divider).frame(height: 1)

                MacIDEASplitPaneView(
                    axis: .vertical,
                    placement: .trailing,
                    defaultSize: Self.defaultCommitAreaHeight,
                    minimum: minimumCommitHeight,
                    maximum: maximumCommitHeight,
                    sized: {
                        CommitAreaView(feature: feature)
                    },
                    flexible: { changeList.frame(minHeight: minimumListHeight) }
                )
            }
        }
        .transaction { transaction in
            transaction.animation = nil
            transaction.disablesAnimations = true
        }
    }

    private static let defaultCommitAreaHeight = MacIDEATheme.Commit.areaMinimumHeight

    private var shelfContent: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                TextField("Save message", text: $stashMessage)
                    .textFieldStyle(.plain)
                    .font(.system(size: 11.5))
                    .padding(.horizontal, 7)
                    .frame(height: 27)
                    .macideaRoundedControlBackground(MacIDEATheme.inputBackground, cornerRadius: 4)

                Toggle("Untracked", isOn: $includeUntracked)
                    .toggleStyle(.checkbox)
                    .font(.system(size: 10.5))
                    .fixedSize()

                Button {
                    Task {
                        await model.stashWorkingTree(
                            message: stashMessage,
                            includeUntracked: includeUntracked
                        )
                        selectedStash = nil
                    }
                } label: {
                    HStack(spacing: 5) {
                        if model.isPerformingStashOperation {
                            ProgressView().controlSize(.mini)
                        }
                        Text("Stash")
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .tint(MacIDEATheme.accent)
                .macideaPointer()
                .disabled(!canStash)

                Button {
                    Task {
                        await model.shelveWorkingTree(message: stashMessage)
                        selectedShelf = nil
                    }
                } label: {
                    HStack(spacing: 5) {
                        if model.isPerformingShelfOperation {
                            ProgressView().controlSize(.mini)
                        }
                        Text("Shelf")
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .macideaPointer()
                .disabled(!canShelf)
            }
            .padding(8)
            .background(model.workbenchBackgroundFeature.hasImage ? Color.clear : MacIDEATheme.toolHeader)

            Rectangle().fill(MacIDEATheme.divider).frame(height: 1)

            if model.gitStashes.isEmpty && model.gitShelves.isEmpty {
                VStack(spacing: 9) {
                    Image(systemName: "archivebox")
                        .font(.system(size: 28, weight: .light))
                    Text("No saved changes")
                    Text("Stash or shelf changes here to switch branches safely.")
                        .font(.system(size: 11.5))
                        .multilineTextAlignment(.center)
                }
                .font(MacIDEATheme.uiFont)
                .foregroundStyle(MacIDEATheme.secondaryText)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(20)
            } else {
                ScrollView {
                    LazyVStack(spacing: 1) {
                        if !model.gitShelves.isEmpty {
                            savedChangesSectionHeader("MacIDEA Shelves")
                            ForEach(model.gitShelves) { shelf in
                                shelfRow(shelf)
                            }
                        }
                        if !model.gitStashes.isEmpty {
                            savedChangesSectionHeader("Git Stashes")
                            ForEach(model.gitStashes) { stash in
                                stashRow(stash)
                            }
                        }
                    }
                    .padding(7)
                }
            }
        }
    }

    private func stashRow(_ stash: GitStash) -> some View {
        Button {
            selectedStash = stash
        } label: {
            HStack(spacing: 8) {
                MacIDEASystemIcon(systemImage: "archivebox")
                    .foregroundStyle(MacIDEATheme.accent)
                    .frame(width: 18)
                VStack(alignment: .leading, spacing: 2) {
                    Text(stash.message.isEmpty ? stash.reference : stash.message)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(MacIDEATheme.primaryText)
                        .lineLimit(1)
                    HStack(spacing: 5) {
                        Text(stash.reference)
                        if let branch = stash.branch, !branch.isEmpty {
                            Text("·")
                            Text(branch)
                        }
                        Text("·")
                        Text(stash.date)
                    }
                    .font(.system(size: 10))
                    .foregroundStyle(MacIDEATheme.secondaryText)
                    .lineLimit(1)
                }
                Spacer(minLength: 4)
            }
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .background(
                selectedStash?.id == stash.id
                    ? MacIDEATheme.subtleSelection
                    : MacIDEATheme.sidebar
            )
            .clipShape(RoundedRectangle(cornerRadius: 4))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .macideaPointer()
        .macideaContextMenu {
            [
                .action("Apply", systemImage: "arrow.down.circle", action: {
                    Task { await model.applyStash(stash) }
                }),
                .action("Pop", systemImage: "arrow.up.circle", action: {
                    Task { await model.applyStash(stash, pop: true) }
                }),
                .separator,
                .action("Drop", role: .destructive, action: { pendingDropStash = stash })
            ]
        }
    }

    private func savedChangesSectionHeader(_ title: String) -> some View {
        HStack {
            Text(LocalizedStringKey(title))
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(MacIDEATheme.secondaryText)
            Spacer()
        }
        .padding(.horizontal, 8)
        .padding(.top, 6)
        .padding(.bottom, 3)
    }

    private func shelfRow(_ shelf: GitShelfEntry) -> some View {
        Button {
            selectedShelf = shelf
        } label: {
            HStack(spacing: 8) {
                MacIDEASystemIcon(systemImage: "shippingbox")
                    .foregroundStyle(MacIDEATheme.accent)
                    .frame(width: 18)
                VStack(alignment: .leading, spacing: 2) {
                    Text(shelf.message)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(MacIDEATheme.primaryText)
                        .lineLimit(1)
                    Text("\(shelf.paths.count) file(s) · \(shelf.createdAt.formatted(date: .abbreviated, time: .shortened))")
                        .font(.system(size: 10))
                        .foregroundStyle(MacIDEATheme.secondaryText)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
            }
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .background(
                selectedShelf?.id == shelf.id
                    ? MacIDEATheme.subtleSelection
                    : MacIDEATheme.sidebar
            )
            .clipShape(RoundedRectangle(cornerRadius: 4))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .macideaPointer()
        .macideaContextMenu {
            [
                .action("Restore", systemImage: "arrow.uturn.backward", action: {
                    Task { await model.applyShelf(shelf) }
                }),
                .action("Drop", role: .destructive, action: { pendingDropShelf = shelf })
            ]
        }
    }

    private var commitToolbar: some View {
        HStack(spacing: 2) {
            Button {
                Task { await model.refreshGit() }
            } label: {
                MacIDEASystemIcon(systemImage: "arrow.clockwise")
            }
            .macideaIconButton()
            .help("Refresh changes")

            Button {
                pendingDiscardSelection = selectedChanges
            } label: {
                MacIDEASystemIcon(systemImage: "arrow.uturn.backward", size: MacIDEATheme.Commit.actionIconSize)
            }
            .macideaIconButton()
            .disabled(selectedChanges.isEmpty)
            .help("Discard selected change")

            Button {
                Task { await model.stageAllChanges() }
            } label: {
                MacIDEASystemIcon(systemImage: "square.and.arrow.down", size: MacIDEATheme.Commit.actionIconSize)
            }
            .macideaIconButton()
            .disabled(model.gitChanges.isEmpty)
            .help("Stage all changes")

            Button {
                if let first = model.gitChanges.first {
                    model.selectChange(first)
                }
            } label: {
                MacIDEASystemIcon(systemImage: "eye", size: MacIDEATheme.Commit.actionIconSize)
            }
            .macideaIconButton()
            .disabled(model.gitChanges.isEmpty)
            .help("Preview first change")

            Spacer()

            if !model.gitConflictFilterPaths.isEmpty {
                Button {
                    model.clearGitConflictFilter()
                } label: {
                    Label("Clear conflict filter", systemImage: "line.3.horizontal.decrease.circle")
                }
                .buttonStyle(.borderless)
                .font(.system(size: 10.5))
                .foregroundStyle(MacIDEATheme.warning)
                .macideaPointer()
            }

            Text(model.currentBranch)
                .font(.system(size: 10.5))
                .foregroundStyle(MacIDEATheme.secondaryText)
                .lineLimit(1)
        }
        .padding(.horizontal, 7)
        .frame(height: MacIDEATheme.Commit.toolbarHeight)
    }

    private var changeList: some View {
        Group {
            if model.gitChanges.isEmpty {
                VStack(spacing: 9) {
                    Image(systemName: "checkmark.circle")
                        .font(.system(size: 27, weight: .light))
                        .foregroundStyle(MacIDEATheme.success)
                    Text("Working tree is clean")
                }
                .font(MacIDEATheme.uiFont)
                .foregroundStyle(MacIDEATheme.secondaryText)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if displayedChanges.isEmpty {
                VStack(spacing: 9) {
                    Image(systemName: "line.3.horizontal.decrease.circle")
                        .font(.system(size: 27, weight: .light))
                        .foregroundStyle(MacIDEATheme.warning)
                    Text("No files match the conflict filter")
                    Button("Show all changes") { model.clearGitConflictFilter() }
                        .buttonStyle(.borderless)
                        .macideaPointer()
                }
                .font(MacIDEATheme.uiFont)
                .foregroundStyle(MacIDEATheme.secondaryText)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                GeometryReader { geometry in
                    ScrollView(.vertical) {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            changeSection(
                                "Changes",
                                changes: trackedChanges,
                                expanded: $trackedExpanded,
                                showsParentPaths: geometry.size.width >= 300,
                                joinsNextHeader: !trackedExpanded && !addedChanges.isEmpty
                            )
                            changeSection(
                                "Unversioned Files",
                                changes: addedChanges,
                                expanded: $untrackedExpanded,
                                showsParentPaths: geometry.size.width >= 300,
                                joinsPreviousHeader: !trackedExpanded && !trackedChanges.isEmpty
                            )
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 8)
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                    }
                }
            }
        }
        .frame(maxHeight: .infinity)
    }

    @ViewBuilder
    private func changeSection(
        _ title: String,
        changes: [GitChange],
        expanded: Binding<Bool>,
        showsParentPaths: Bool,
        joinsPreviousHeader: Bool = false,
        joinsNextHeader: Bool = false
    ) -> some View {
        if !changes.isEmpty {
            HStack(spacing: 7) {
                Button {
                    expanded.wrappedValue.toggle()
                } label: {
                    Image(systemName: expanded.wrappedValue ? "chevron.down" : "chevron.right")
                        .font(.system(size: 8, weight: .bold))
                        .frame(width: 10, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(LocalizedStringKey(expanded.wrappedValue ? "Collapse section" : "Expand section"))

                Button {
                    model.setStaging(changes, staged: !allChangesStaged(changes))
                } label: {
                    Image(systemName: stagingSymbol(for: changes))
                        .font(.system(size: 16))
                        .foregroundStyle(changes.contains(where: isEffectivelyStaged) ? MacIDEATheme.accent : MacIDEATheme.secondaryText)
                        .frame(width: 18, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(LocalizedStringKey(allChangesStaged(changes) ? "Unstage all files" : "Stage all files"))

                Button {
                    expanded.wrappedValue.toggle()
                } label: {
                    HStack(spacing: 7) {
                        Text(LocalizedStringKey(title))
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(MacIDEATheme.primaryText)
                        Text("\(changes.count) files")
                            .font(.system(size: 11))
                            .foregroundStyle(MacIDEATheme.secondaryText)
                        Spacer()
                    }
                    .frame(maxWidth: .infinity, minHeight: 24)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 7)
            .frame(maxWidth: .infinity)
            .frame(height: changeRowHeight)
            .background {
                MacIDEATheme.subtleSelection.opacity(0.72)
                    .mask {
                        RoundedRectangle(cornerRadius: 4)
                            .overlay(alignment: .top) {
                                if joinsPreviousHeader { Rectangle().frame(height: 4) }
                            }
                            .overlay(alignment: .bottom) {
                                if joinsNextHeader { Rectangle().frame(height: 4) }
                            }
                    }
            }

            if expanded.wrappedValue {
                ForEach(Array(changes.enumerated()), id: \.element.id) { index, change in
                    changeRow(
                        change,
                        showsParentPath: showsParentPaths,
                        joinsPrevious: index > 0 && selection.ids.contains(changes[index - 1].id),
                        joinsNext: index + 1 < changes.count && selection.ids.contains(changes[index + 1].id)
                    )
                }
            }
        }
    }

    private func changeRow(
        _ change: GitChange,
        showsParentPath: Bool,
        joinsPrevious: Bool,
        joinsNext: Bool
    ) -> some View {
        HStack(spacing: 6) {
            Button {
                let targets = selection.actionTargets(in: displayedChanges, clicked: change)
                model.setStaging(targets, staged: !isEffectivelyStaged(change))
            } label: {
                Image(systemName: isEffectivelyStaged(change) ? "checkmark.square.fill" : "square")
                    .font(.system(size: 16))
                    .foregroundStyle(isEffectivelyStaged(change) ? MacIDEATheme.accent : MacIDEATheme.secondaryText)
                    .frame(width: 28, height: changeRowHeight)
                    .contentShape(Rectangle())
            }
            .buttonStyle(MacIDEATreeRowButtonStyle())
            .help(LocalizedStringKey(isEffectivelyStaged(change) ? "Unstage file" : "Stage file"))

            Button {
                selectRow(change)
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: change.kind.symbol)
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(statusColor(change))
                        .frame(width: 17, height: 17)
                        .background(statusColor(change).opacity(0.12))
                        .clipShape(RoundedRectangle(cornerRadius: 3))
                        .help(LocalizedStringKey(change.kind.title))
                    Text(changeDisplayName(change))
                        .font(.system(size: 12.5))
                        .foregroundStyle(fileNameColor(change))
                        .strikethrough(change.kind == .deleted, color: statusColor(change))
                        .lineLimit(1)
                        .layoutPriority(1)
                    let parent = parentPathText(change)
                    if showsParentPath, !parent.isEmpty {
                        Text(parent)
                            .font(.system(size: 10.5))
                            .foregroundStyle(MacIDEATheme.secondaryText)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 8)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: changeRowHeight)
                .contentShape(Rectangle())
            }
            .buttonStyle(MacIDEATreeRowButtonStyle())
        }
        .padding(.leading, 30)
        .padding(.trailing, 6)
        .frame(maxWidth: .infinity)
        .frame(height: changeRowHeight)
        .background {
            if selection.ids.contains(change.id) {
                RoundedRectangle(cornerRadius: 4)
                    .fill(MacIDEATheme.subtleSelection)
                    .overlay(alignment: .top) {
                        if joinsPrevious { MacIDEATheme.subtleSelection.frame(height: 4) }
                    }
                    .overlay(alignment: .bottom) {
                        if joinsNext { MacIDEATheme.subtleSelection.frame(height: 4) }
                    }
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { selectRow(change) }
        .accessibilityAddTraits(selection.ids.contains(change.id) ? .isSelected : [])
        .transaction { $0.animation = nil }
        .macideaContextMenu {
            changeContextMenuItems(for: change)
        }
    }

    private var selectedChanges: [GitChange] {
        selection.actionTargets(in: displayedChanges)
    }

    private var visibleChangeIDs: [String] {
        ((trackedExpanded ? trackedChanges : []) + (untrackedExpanded ? addedChanges : [])).map(\.id)
    }

    private func selectRow(_ change: GitChange) {
        let modifiers = NSEvent.modifierFlags
        let command = modifiers.contains(.command)
        let shift = modifiers.contains(.shift)
        selection.select(change.id, orderedIDs: visibleChangeIDs, command: command, shift: shift)
        // Extending a selection must not rebuild the diff or launch Git reads.
        if !command && !shift && feature.selectedChange != change {
            model.selectChange(change)
        }
    }

    private func changeContextMenuItems(for change: GitChange) -> [MacIDEAContextMenuItem] {
        let targets = selection.actionTargets(in: displayedChanges, clicked: change)
        let shouldStage = !targets.allSatisfy(isEffectivelyStaged)
        var items: [MacIDEAContextMenuItem] = []
        if change.kind != .deleted {
            items.append(.action("Open", systemImage: "doc.text", action: {
                model.openFile(change.url, displayPath: change.path)
            }))
        }
        items.append(.action("Show Diff", systemImage: "doc.text.magnifyingglass", action: {
            model.selectChange(change)
        }))
        items.append(.separator)
        items.append(.action(
            shouldStage ? "Stage Files" : "Unstage Files",
            systemImage: shouldStage ? "plus.square" : "arrow.uturn.backward",
            action: { model.setStaging(targets, staged: shouldStage) }
        ))
        if targets.contains(where: \.hasWorkingTreeChange) {
            items.append(.action(
                "Discard Changes",
                systemImage: "trash",
                role: .destructive,
                action: { pendingDiscardSelection = targets }
            ))
        }
        items += [
            .separator,
            .action(
                "Local History…",
                systemImage: "clock.arrow.circlepath",
                isEnabled: change.kind != .deleted,
                action: { model.showLocalHistory(for: change.url) }
            ),
            .action("Show in Finder", systemImage: "folder", action: {
                let url = change.kind == .deleted
                    ? change.url.deletingLastPathComponent()
                    : change.url
                model.revealProjectItemInFinder(url)
            }),
            .submenu("Copy Path / Reference", items: [
                .action("Copy Path", action: { model.copyProjectItemPath(change.url, relative: false) }),
                .action("Copy Relative Path", action: { model.copyProjectItemPath(change.url, relative: true) })
            ])
        ]
        return items
    }

    private var noRepository: some View {
        GitRepositoryEmptyView(
            feature: feature,
            setup: feature.repositorySetup,
            openSettings: { model.showSettings(category: .git) },
            openChanges: { selectedTab = .commit }
        )
    }

    /// All four sections come from one pass over `gitChanges`; see
    /// `GitChangeSectionsCache`.
    private var changeSections: GitChangeSectionsCache.Sections {
        sectionsCache.sections(
            changes: model.gitChanges,
            conflictFilterPaths: model.gitConflictFilterPaths
        )
    }

    private var trackedChanges: [GitChange] {
        changeSections.tracked
    }

    private var addedChanges: [GitChange] {
        changeSections.added
    }

    private var displayedChanges: [GitChange] {
        changeSections.displayed
    }

    private func isEffectivelyStaged(_ change: GitChange) -> Bool {
        model.effectiveStagingState(for: change)
    }

    private func allChangesStaged(_ changes: [GitChange]) -> Bool {
        changes.allSatisfy(isEffectivelyStaged)
    }

    private func stagingSymbol(for changes: [GitChange]) -> String {
        if allChangesStaged(changes) { return "checkmark.square.fill" }
        return changes.contains(where: isEffectivelyStaged) ? "minus.square.fill" : "square"
    }

    private var canStash: Bool {
        !model.activeGitRepositoryChanges.isEmpty && !model.isPerformingStashOperation
    }

    private var canShelf: Bool {
        !model.activeGitRepositoryChanges.isEmpty && !model.isPerformingShelfOperation
    }

    private func statusColor(_ change: GitChange) -> Color {
        switch change.kind {
        case .added: MacIDEATheme.success
        case .modified: MacIDEATheme.warning
        case .deleted: .red.opacity(0.86)
        case .moved: MacIDEATheme.accent
        case .copied: Color(red: 0.46, green: 0.72, blue: 0.92)
        case .conflicted: .red
        }
    }

    private func fileNameColor(_ change: GitChange) -> Color {
        change.kind == .modified ? MacIDEATheme.primaryText : statusColor(change)
    }

    private func selectRequestedStashIfNeeded() {
        guard let reference = model.requestedStashReference else { return }
        selectedTab = .shelf
        selectedStash = model.gitStashes.first(where: { $0.reference == reference })
    }

    private func changeDisplayName(_ change: GitChange) -> String {
        guard let originalPath = change.originalPath else { return change.url.lastPathComponent }
        let oldName = (originalPath as NSString).lastPathComponent
        return "\(oldName) → \(change.url.lastPathComponent)"
    }

    private func parentPathText(_ change: GitChange) -> String {
        let parent = (change.path as NSString).deletingLastPathComponent
        let prefix = (model.gitFeatureIfActive?.availableRepositoryRoots.count ?? 0) > 1
            ? change.repositoryRoot.path + "/" : ""
        guard let originalPath = change.originalPath else { return prefix + parent }
        let originalParent = (originalPath as NSString).deletingLastPathComponent
        guard originalParent != parent else { return prefix + parent }
        return "\(prefix)\(originalParent) → \(parent)"
    }

    private func constrained(_ value: CGFloat, minimum: CGFloat, maximum: CGFloat) -> CGFloat {
        min(maximum, max(minimum, value))
    }
}

/// Persistent banner for a merge, rebase, cherry-pick, or revert that Git stopped
/// partway through. Deliberately not a dialog: resolving conflicts means editing
/// files, so the controls have to stay reachable rather than block the window.
private struct GitChangesOperationStatus: View {
    @ObservedObject var feature: GitFeatureModel
    @ObservedObject var editor: GitInteractiveRebaseFeatureModel

    var body: some View {
        if editor.session?.isActive == true || (editor.session != nil && feature.gitOperationState == nil) {
            GitInteractiveRebaseStatusView(editor: editor) { name, session in
                await feature.createHistoryRecoveryBranch(named: name, from: session)
            }
            Rectangle().fill(MacIDEATheme.divider).frame(height: 1)
        } else if let operation = feature.gitOperationState {
            GitOperationBanner(operation: operation)
            Rectangle().fill(MacIDEATheme.divider).frame(height: 1)
        }
    }
}

private struct GitOperationBanner: View {
    @EnvironmentObject private var model: AppModel
    let operation: GitOperationState

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(MacIDEATheme.warning)
                Text(LocalizedStringKey(operation.kind.inProgressTitle))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(MacIDEATheme.primaryText)
                if let reference = operation.reference {
                    Text(verbatim: "— \(reference)")
                        .font(.system(size: 12))
                        .foregroundStyle(MacIDEATheme.secondaryText)
                }
                Spacer(minLength: 0)
            }

            VStack(alignment: .leading, spacing: 3) {
                if let step = operation.step, let total = operation.total {
                    Text("Step \(step) of \(total)")
                }
                if operation.hasConflicts {
                    Text("Resolve \(operation.conflictedPaths.count) conflicted file(s), stage them, then continue.")
                } else {
                    Text("All conflicts resolved. Continue to finish, or abort to undo.")
                }
            }
            .font(.system(size: 11))
            .foregroundStyle(MacIDEATheme.secondaryText)
            .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                Button(LocalizedStringKey(operation.kind.continueTitle)) {
                    Task { await model.continueGitOperation() }
                }
                .buttonStyle(.borderedProminent)
                .tint(MacIDEATheme.accent)
                .disabled(model.isResolvingGitOperation || operation.hasConflicts)
                .macideaPointer()

                if operation.kind.canSkip {
                    Button("Skip Commit") {
                        Task { await model.skipGitOperationStep() }
                    }
                    .disabled(model.isResolvingGitOperation)
                    .macideaPointer()
                }

                Button("Abort") {
                    Task { await model.abortGitOperation() }
                }
                .disabled(model.isResolvingGitOperation)
                .macideaPointer()

                Spacer(minLength: 0)
            }
            .font(.system(size: 11))
            .controlSize(.small)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(MacIDEATheme.raised)
    }

}

private struct GitStashRestoreConflictBanner: View {
    @EnvironmentObject private var model: AppModel
    let conflict: GitStashRestoreConflictRequest

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(MacIDEATheme.warning)
                Text("Local changes were restored with conflicts")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(MacIDEATheme.primaryText)
                Spacer(minLength: 0)
            }

            Text("Your local changes are safe in \(conflict.stashReference). The \(Text(LocalizedStringKey(conflict.operationTitle))) is incomplete. Resolve the conflicts, then drop this stash manually.")
                .font(.system(size: 10.5))
                .foregroundStyle(MacIDEATheme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 7) {
                Button("Show Conflict Files") {
                    model.showStashRestoreConflictFiles()
                }
                .buttonStyle(.borderedProminent)
                .tint(MacIDEATheme.accent)
                .macideaPointer()

                Button("View Saved Changes") {
                    model.showStashRestoreConflictStash()
                }
                .macideaPointer()

                Spacer(minLength: 0)

                Button("Later") {
                    model.dismissStashRestoreConflictNotice()
                }
                .macideaPointer()
            }
            .controlSize(.small)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(MacIDEATheme.raised)
    }
}

private enum CommitTab: String, CaseIterable, Identifiable {
    case commit
    case shelf

    var id: String { rawValue }
    var title: String { rawValue.capitalized }
}
