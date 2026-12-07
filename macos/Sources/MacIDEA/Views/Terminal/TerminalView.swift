import SwiftUI
import MacIDEATerminalModule

struct TerminalView: View {
    @Environment(\.controlActiveState) private var controlActiveState
    @EnvironmentObject private var model: AppModel
    @State private var hoveredSessionID: UUID?

    var body: some View {
        VStack(spacing: 0) {
            terminalToolbar
            terminalCanvas
        }
        .contentShape(Rectangle())
        .onDrop(
            of: [TerminalTabDragPayload.type],
            delegate: TerminalBarDropDelegate { sessionID in
                guard model.editorTerminalSessions.contains(where: { $0.id == sessionID }) else {
                    return
                }
                model.moveTerminalToTool(sessionID)
            }
        )
        .macideaWorkbenchSurface(MacIDEATheme.editor)
    }

    private var terminalToolbar: some View {
        HStack(spacing: 8) {
            Text("Terminal")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(MacIDEATheme.primaryText)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 0) {
                    ForEach(model.toolTerminalSessions) { terminalSession in
                        terminalTab(terminalSession)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .onDrop(
                of: [TerminalTabDragPayload.type],
                delegate: TerminalBarDropDelegate { sessionID in
                    model.moveTerminalToTool(sessionID)
                }
            )

            if let session = model.activeToolTerminalSession,
               session.isManagedProcess || session.lastExitCode != nil {
                TerminalStatusView(session: session)
            }

            Button {
                _ = model.createTerminalSession()
            } label: {
                Image(systemName: "plus")
            }
            .macideaIconButton()
            .help("New terminal session")

            Menu {
                ForEach(model.availableTerminalShells, id: \.self) { shell in
                    Button("New \(shellLabel(for: shell))") {
                        _ = model.createTerminalSession(shellPath: shell)
                    }
                }
                Divider()
                Button("Detect Installed Shells") { model.terminalFeature?.refreshAvailableShells() }
            } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 10))
            }
            .menuStyle(.borderlessButton)
            .macideaPointer()
            .menuIndicator(.hidden)
            .frame(width: 26, height: 28)
            .contentShape(Rectangle())
            .foregroundStyle(MacIDEATheme.secondaryText)
            .help("Detect shells and create a new terminal")
            .accessibilityLabel("New terminal with shell")

            Menu {
                if let session = model.activeToolTerminalSession {
                    Button("Interrupt", action: session.interrupt)
                    Button("Restart") {
                        session.restart()
                        session.focus()
                    }
                    .disabled(session.isManagedProcess)
                    Button("Clear", action: session.clear)
                    Divider()
                    Button("Move to Editor") {
                        model.moveTerminalToEditor(session.id)
                    }
                    Button("Close Terminal") {
                        model.requestCloseTerminalSession(session)
                    }
                } else {
                    Button("No Terminal Sessions") {}
                        .disabled(true)
                }
            } label: {
                MacIDEASystemIcon(systemImage: "ellipsis.vertical")
                    .font(.system(size: MacIDEATheme.Metrics.toolbarIconSize))
            }
            .menuStyle(.borderlessButton)
            .macideaPointer()
            .menuIndicator(.hidden)
            .frame(width: 28, height: 28)
            .contentShape(Rectangle())
            .foregroundStyle(MacIDEATheme.secondaryText)
            .help("Terminal actions")

            Button {
                model.closeDockedTool(.terminal, defaultZone: model.terminalDefaultDockZone)
            } label: {
                Image(systemName: "minus")
            }
            .macideaIconButton()
            .help("Hide Terminal tool window")
        }
        .padding(.leading, 12)
        .padding(.trailing, 7)
        .frame(height: MacIDEATheme.Metrics.toolWindowHeaderHeight)
        .macideaWorkbenchSurface(MacIDEATheme.toolHeader)
        .overlay(alignment: .bottom) {
            Rectangle().fill(MacIDEATheme.divider).frame(height: 1)
        }
    }

    private func terminalTab(_ session: TerminalSession) -> some View {
        let isActive = model.activeToolTerminalSession?.id == session.id

        return HStack(spacing: 1) {
            HStack(spacing: 6) {
                TerminalToolTabTitle(
                    session: session,
                    fallbackTitle: model.terminalTitle(for: session),
                    isActive: isActive
                )
            }
            .foregroundStyle(isActive ? MacIDEATheme.primaryText : MacIDEATheme.secondaryText)
            .padding(.leading, 12)
            .padding(.trailing, 6)
            .frame(height: MacIDEATheme.Metrics.toolWindowHeaderHeight)
            .contentShape(Rectangle())
            .contentShape(
                .dragPreview,
                RoundedRectangle(cornerRadius: MacIDEATheme.Metrics.cornerRadius)
            )
            .onTapGesture {
                model.selectTerminalSession(session)
                session.focus()
            }
            .onDrag {
                TerminalTabDragPayload.provider(for: session.id)
            } preview: {
                terminalTabDragPreview(session)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(model.terminalTitle(for: session))
            .accessibilityAddTraits(.isButton)
            .accessibilityAction {
                model.selectTerminalSession(session)
            }

            Button {
                model.requestCloseTerminalSession(session)
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(MacIDEATheme.secondaryText)
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Close \(model.terminalTitle(for: session))")
            .accessibilityLabel("Close \(model.terminalTitle(for: session))")
            .opacity(isActive || hoveredSessionID == session.id ? 1 : 0)
        }
        .padding(.trailing, 6)
        .frame(height: MacIDEATheme.Metrics.toolWindowHeaderHeight)
        .background(hoveredSessionID == session.id ? MacIDEATheme.subtleSelection : .clear)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(isActive ? (controlActiveState == .inactive ? MacIDEATheme.secondaryText.opacity(0.6) : MacIDEATheme.tabUnderline) : .clear)
                .frame(height: MacIDEATheme.Metrics.tabUnderlineHeight)
        }
        .onHover { isHovering in
            hoveredSessionID = isHovering ? session.id : nil
        }
        .background {
            GeometryReader { geometry in
                Color.clear
                    .contentShape(Rectangle())
                    .onDrop(
                        of: [TerminalTabDragPayload.type],
                        delegate: TerminalTabDropDelegate(
                            targetSessionID: session.id,
                            targetWidth: geometry.size.width,
                            moveBefore: { sourceID in
                                model.moveTerminalToTool(sourceID, before: session.id)
                            },
                            moveAfter: { sourceID in
                                model.moveTerminalToTool(sourceID, after: session.id)
                            }
                        )
                    )
            }
        }
        .macideaContextMenu {
            [
                .action("Move to Editor", systemImage: "rectangle.center.inset.filled", action: {
                    model.moveTerminalToEditor(session.id)
                }),
                .separator,
                .action("Close", systemImage: "xmark", action: {
                    model.requestCloseTerminalSession(session)
                })
            ]
        }
        .macideaPointer()
    }

    @ViewBuilder
    private var terminalCanvas: some View {
        if let session = model.activeToolTerminalSession {
            TerminalSurfaceView(session: session)
                .id(session.id)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(8)
        } else {
            Image(systemName: "terminal")
                .font(.system(size: 34, weight: .ultraLight))
                .foregroundStyle(MacIDEATheme.tertiaryText)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
                .onDrop(
                    of: [TerminalTabDragPayload.type],
                    delegate: TerminalBarDropDelegate { sessionID in
                        model.moveTerminalToTool(sessionID)
                    }
                )
        }
    }

    private func terminalTabDragPreview(_ session: TerminalSession) -> some View {
        HStack(spacing: 7) {
            Image(systemName: "terminal")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(MacIDEATheme.accent)
            Text(model.terminalTitle(for: session))
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(MacIDEATheme.primaryText)
                .lineLimit(1)
        }
        .padding(.horizontal, 10)
        .frame(height: MacIDEATheme.Metrics.tabHeight)
        .background(MacIDEATheme.activeTabBackground)
        .clipShape(RoundedRectangle(cornerRadius: MacIDEATheme.Metrics.cornerRadius))
        .shadow(color: .black.opacity(0.42), radius: 10, y: 6)
    }

    private func shellLabel(for path: String) -> String {
        let name = URL(fileURLWithPath: path).lastPathComponent
        return path == "/bin/\(name)" ? name : "\(name) (\(path))"
    }
}

private struct TerminalStatusView: View {
    @ObservedObject var session: TerminalSession

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            HStack(spacing: 5) {
                Circle()
                    .fill(session.isRunning ? Color.green : MacIDEATheme.secondaryText)
                    .frame(width: 6, height: 6)

                Text(session.displayTitle)
                    .lineLimit(1)

                if let directory = session.displayDirectory {
                    Text(directory)
                        .foregroundStyle(MacIDEATheme.tertiaryText)
                        .lineLimit(1)
                }

                if let exitCode = session.lastExitCode {
                    Text("Exit \(exitCode)")
                        .foregroundStyle(exitCode == 0 ? Color.green : Color.orange)
                }

                if let elapsed = session.elapsedDescription(at: context.date) {
                    Text(elapsed)
                        .monospacedDigit()
                        .foregroundStyle(MacIDEATheme.tertiaryText)
                }
            }
            .font(.system(size: 10.5, weight: .medium))
            .foregroundStyle(MacIDEATheme.secondaryText)
            .lineLimit(1)
            .frame(maxWidth: 240, alignment: .trailing)
            .help("Command-click a file path or URL to open it")
        }
    }
}

private struct TerminalToolTabTitle: View {
    @ObservedObject var session: TerminalSession
    let fallbackTitle: String
    let isActive: Bool

    var body: some View {
        Text(session.isManagedProcess ? (session.processTitle ?? fallbackTitle) : fallbackTitle)
            .font(.system(size: 13))
            .lineLimit(1)
            .truncationMode(.middle)
            .frame(maxWidth: 240, alignment: .leading)
            .help(session.displayTitle)
    }
}

private struct TerminalBarDropDelegate: DropDelegate {
    let receive: @MainActor (UUID) -> Void

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }

    func validateDrop(info: DropInfo) -> Bool {
        !info.itemProviders(for: [TerminalTabDragPayload.type]).isEmpty
    }

    func performDrop(info: DropInfo) -> Bool {
        TerminalTabDragPayload.loadSessionID(
            from: info.itemProviders(for: [TerminalTabDragPayload.type]),
            completion: receive
        )
    }
}

private struct TerminalTabDropDelegate: DropDelegate {
    let targetSessionID: UUID
    let targetWidth: CGFloat
    let moveBefore: @MainActor (UUID) -> Void
    let moveAfter: @MainActor (UUID) -> Void

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }

    func validateDrop(info: DropInfo) -> Bool {
        !info.itemProviders(for: [TerminalTabDragPayload.type]).isEmpty
    }

    func performDrop(info: DropInfo) -> Bool {
        let insertAfter = info.location.x >= targetWidth / 2
        return TerminalTabDragPayload.loadSessionID(
            from: info.itemProviders(for: [TerminalTabDragPayload.type])
        ) { sourceSessionID in
            guard sourceSessionID != targetSessionID else { return }
            if insertAfter {
                moveAfter(sourceSessionID)
            } else {
                moveBefore(sourceSessionID)
            }
        }
    }
}
