import AppKit
import MacIDEAAIAgentModule
import MacIDEACoreContracts
import SwiftUI

struct AIAgentTimelineView: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var feature: AIAgentFeatureModel
    @State private var pendingRevertCheckpoint: AIAgentCheckpoint?

    private var turns: [AIAgentTurn] {
        feature.selectedThread?.turns ?? []
    }

    var body: some View {
        Group {
            if turns.isEmpty {
                emptyState
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 14) {
                            ForEach(turns) { turn in
                                AIAgentTurnCardView(
                                    turn: turn,
                                    feature: feature,
                                    onRequestRevert: { checkpoint in
                                        pendingRevertCheckpoint = checkpoint
                                    }
                                )
                                .id(turn.id)
                            }
                            Color.clear
                                .frame(height: 1)
                                .id("timeline-bottom")
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 12)
                    }
                    .macideaScrollViewChrome(alwaysShowVertical: false, usesCompactScrollers: true)
                    .onChange(of: turns.count) { _ in
                        withAnimation(.easeOut(duration: 0.15)) {
                            proxy.scrollTo("timeline-bottom", anchor: .bottom)
                        }
                    }
                    .onChange(of: turns.last?.items.count) { _ in
                        proxy.scrollTo("timeline-bottom", anchor: .bottom)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .confirmationDialog(
            "Revert files to this checkpoint?",
            isPresented: Binding(
                get: { pendingRevertCheckpoint != nil },
                set: { if !$0 { pendingRevertCheckpoint = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Revert Files", role: .destructive) {
                guard let checkpoint = pendingRevertCheckpoint else { return }
                pendingRevertCheckpoint = nil
                Task { await feature.revertToCheckpoint(checkpoint) }
            }
            Button("Cancel", role: .cancel) {
                pendingRevertCheckpoint = nil
            }
        } message: {
            Text(pendingRevertCheckpoint?.label ?? "")
        }
    }

    private var emptyState: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Image(systemName: "sparkles")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(MacIDEATheme.accent)
                            .frame(width: 28, height: 28)
                            .background(MacIDEATheme.accent.opacity(0.14))
                            .clipShape(RoundedRectangle(cornerRadius: 7))

                        VStack(alignment: .leading, spacing: 1) {
                            Text("MacIDEA AI Agent")
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundStyle(MacIDEATheme.primaryText)
                            Text("Multi-provider coding agent with diff review & worktrees")
                                .font(.system(size: 11))
                                .foregroundStyle(MacIDEATheme.secondaryText)
                        }
                    }
                }

                // Backend readiness strip (Codex / Claude / Direct API)
                VStack(alignment: .leading, spacing: 6) {
                    Text("PROVIDERS")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundStyle(MacIDEATheme.tertiaryText)
                    ForEach(AIAgentBackendKind.allCases) { backend in
                        let detection = feature.detection(for: backend)
                        let isSelected = feature.selectedThread?.backend == backend
                        Button {
                            feature.updateSelectedThreadBackend(backend)
                        } label: {
                            HStack(spacing: 8) {
                                Circle()
                                    .fill(detection?.isAvailable == true ? MacIDEATheme.success : MacIDEATheme.warning)
                                    .frame(width: 7, height: 7)
                                Text(backend.title)
                                    .font(.system(size: 11.5, weight: isSelected ? .semibold : .medium))
                                    .foregroundStyle(MacIDEATheme.primaryText)
                                Spacer(minLength: 4)
                                Text(detection?.statusDetail ?? "Checking…")
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(MacIDEATheme.secondaryText)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                                if isSelected {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 10, weight: .bold))
                                        .foregroundStyle(MacIDEATheme.accent)
                                }
                            }
                            .padding(.horizontal, 9)
                            .padding(.vertical, 7)
                            .background(isSelected ? MacIDEATheme.subtleSelection : MacIDEATheme.raised.opacity(0.55))
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                            .overlay(
                                RoundedRectangle(cornerRadius: 6)
                                    .stroke(isSelected ? MacIDEATheme.accent.opacity(0.5) : MacIDEATheme.divider, lineWidth: 1)
                            )
                        }
                        .buttonStyle(.plain)
                        .macideaPointer()
                    }
                }

                // Starter prompts
                VStack(alignment: .leading, spacing: 6) {
                    Text("QUICK START")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundStyle(MacIDEATheme.tertiaryText)

                    starterChip(
                        title: "Explain project architecture",
                        prompt: "Summarize the architecture, key modules, and entry points of this project.",
                        icon: "map"
                    )
                    starterChip(
                        title: "Review local Git changes",
                        prompt: "/review",
                        icon: "eye"
                    )
                    starterChip(
                        title: "Run tests and diagnose failures",
                        prompt: "Run the project's test suite and diagnose any failing tests or warnings.",
                        icon: "checkmark.seal"
                    )
                    starterChip(
                        title: "Switch to Plan mode & design a feature",
                        prompt: "/plan",
                        icon: "list.bullet.rectangle"
                    )
                }
            }
            .padding(14)
        }
    }

    private func starterChip(title: String, prompt: String, icon: String) -> some View {
        Button {
            feature.sendPrompt(prompt, attachments: feature.attachedContexts)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 11.5))
                    .foregroundStyle(MacIDEATheme.accent)
                    .frame(width: 16)
                Text(title)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(MacIDEATheme.primaryText)
                Spacer()
                Image(systemName: "arrow.up.right")
                    .font(.system(size: 10))
                    .foregroundStyle(MacIDEATheme.tertiaryText)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(MacIDEATheme.raised.opacity(0.55))
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(MacIDEATheme.divider, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .macideaPointer()
    }
}

private struct AIAgentTurnCardView: View {
    let turn: AIAgentTurn
    @ObservedObject var feature: AIAgentFeatureModel
    let onRequestRevert: (AIAgentCheckpoint) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // User prompt bubble
            VStack(alignment: .leading, spacing: 5) {
                if !turn.attachments.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 4) {
                            ForEach(turn.attachments) { attachment in
                                HStack(spacing: 3) {
                                    Image(systemName: attachment.imageFilePath != nil ? "photo" : "doc.text")
                                        .font(.system(size: 9))
                                    Text(attachment.displayLabel)
                                        .font(.system(size: 10, design: .monospaced))
                                }
                                .foregroundStyle(MacIDEATheme.accent)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(MacIDEATheme.accent.opacity(0.12))
                                .clipShape(RoundedRectangle(cornerRadius: 4))
                            }
                        }
                    }
                }
                HStack(alignment: .top, spacing: 6) {
                    Text(turn.prompt)
                        .font(.system(size: 12.5))
                        .foregroundStyle(MacIDEATheme.primaryText)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if turn.permissionMode == .plan {
                        Text("PLAN")
                            .font(.system(size: 8.5, weight: .bold))
                            .foregroundStyle(MacIDEATheme.accent)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(MacIDEATheme.accent.opacity(0.14))
                            .clipShape(RoundedRectangle(cornerRadius: 4))
                    }
                }
            }
            .padding(10)
            .background(MacIDEATheme.raised.opacity(0.85))
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(MacIDEATheme.panelBorder, lineWidth: 1))

            // Agent timeline items
            ForEach(turn.items) { item in
                timelineItemView(item)
            }

            // Live running indicator with elapsed timer
            if turn.status == .running {
                TimelineView(.periodic(from: turn.startedAt, by: 1)) { context in
                    let elapsed = max(0, Int(context.date.timeIntervalSince(turn.startedAt)))
                    HStack(spacing: 6) {
                        ProgressView()
                            .controlSize(.mini)
                        Text("Working…")
                            .font(.system(size: 11))
                            .foregroundStyle(MacIDEATheme.secondaryText)
                        Text(Self.formatElapsed(elapsed))
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(MacIDEATheme.tertiaryText)
                    }
                    .padding(.leading, 4)
                }
            }

            // T3-Code Plan Proposal action bar on completed Plan turns
            if turn.isCompletedPlanProposal && !feature.isSelectedThreadRunning {
                planProposalActionBar
            }

            // Changed files summary bar
            if !turn.changedFiles.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 4) {
                        Image(systemName: "doc.badge.gearshape")
                            .font(.system(size: 10))
                            .foregroundStyle(MacIDEATheme.secondaryText)
                        Text("Modified files (\(turn.changedFiles.count))")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(MacIDEATheme.secondaryText)
                        Spacer()
                        Button("Review Diff") {
                            feature.isDiffPanelVisible = true
                            Task { await feature.refreshWorkingTreeDiff() }
                        }
                        .font(.system(size: 10.5, weight: .medium))
                        .buttonStyle(.plain)
                        .foregroundStyle(MacIDEATheme.accent)
                        .macideaPointer()
                    }
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 5) {
                            ForEach(turn.changedFiles) { file in
                                Button {
                                    feature.openFileFromTimeline(file.path)
                                } label: {
                                    HStack(spacing: 4) {
                                        Text(file.kind.badge)
                                            .font(.system(size: 9, weight: .bold, design: .monospaced))
                                            .foregroundStyle(badgeColor(file.kind))
                                        Text((file.path as NSString).lastPathComponent)
                                            .font(.system(size: 10.5, design: .monospaced))
                                            .foregroundStyle(MacIDEATheme.primaryText)
                                    }
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 3)
                                    .background(MacIDEATheme.inputBackground)
                                    .clipShape(RoundedRectangle(cornerRadius: 4))
                                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(MacIDEATheme.divider, lineWidth: 1))
                                }
                                .buttonStyle(.plain)
                                .macideaPointer()
                                .help(file.path)
                            }
                        }
                    }
                }
                .padding(8)
                .background(MacIDEATheme.raised.opacity(0.45))
                .clipShape(RoundedRectangle(cornerRadius: 6))
            }

            // Turn footer: status, usage, checkpoint revert, copy
            if !turn.isInFlight {
                turnFooter
            }
        }
    }

    @ViewBuilder
    private func timelineItemView(_ item: AIAgentTimelineItem) -> some View {
        switch item.kind {
        case .assistantText:
            AIAgentMarkdownBlockView(text: item.content)
                .equatable()

        case .reasoning:
            VStack(alignment: .leading, spacing: 4) {
                Button {
                    feature.toggleItemCollapsed(turnID: turn.id, itemID: item.id)
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: item.isCollapsed ? "chevron.right" : "chevron.down")
                            .font(.system(size: 9, weight: .semibold))
                        Image(systemName: "brain")
                            .font(.system(size: 10.5))
                        Text("Thinking")
                            .font(.system(size: 11, weight: .medium))
                        Spacer()
                    }
                    .foregroundStyle(MacIDEATheme.tertiaryText)
                }
                .buttonStyle(.plain)
                .macideaPointer()

                if !item.isCollapsed {
                    Text(item.content)
                        .font(.system(size: 11))
                        .foregroundStyle(MacIDEATheme.secondaryText)
                        .textSelection(.enabled)
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(MacIDEATheme.inputBackground.opacity(0.7))
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                }
            }

        case .commandExecution:
            VStack(alignment: .leading, spacing: 0) {
                Button {
                    feature.toggleItemCollapsed(turnID: turn.id, itemID: item.id)
                } label: {
                    HStack(spacing: 6) {
                        statusIcon(item.status)
                        Text("$ \(item.title)")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(MacIDEATheme.primaryText)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer(minLength: 4)
                        if let code = item.exitCode {
                            Text("exit \(code)")
                                .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                                .foregroundStyle(code == 0 ? MacIDEATheme.success : MacIDEATheme.error)
                        }
                        Image(systemName: item.isCollapsed ? "chevron.right" : "chevron.down")
                            .font(.system(size: 9))
                            .foregroundStyle(MacIDEATheme.tertiaryText)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                }
                .buttonStyle(.plain)
                .macideaPointer()

                if !item.isCollapsed && !item.output.isEmpty {
                    Rectangle().fill(MacIDEATheme.divider).frame(height: 1)
                    ScrollView([.horizontal, .vertical], showsIndicators: true) {
                        Text(item.output)
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(MacIDEATheme.secondaryText)
                            .textSelection(.enabled)
                            .padding(8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 200)
                }
            }
            .background(MacIDEATheme.inputBackground)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(MacIDEATheme.divider, lineWidth: 1))

        case .toolCall:
            VStack(alignment: .leading, spacing: 0) {
                Button {
                    feature.toggleItemCollapsed(turnID: turn.id, itemID: item.id)
                } label: {
                    HStack(spacing: 6) {
                        statusIcon(item.status)
                        Text(item.title)
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                            .foregroundStyle(MacIDEATheme.primaryText)
                        if !item.content.isEmpty {
                            Text(item.content)
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(MacIDEATheme.secondaryText)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        Spacer(minLength: 4)
                        if !item.output.isEmpty {
                            Image(systemName: item.isCollapsed ? "chevron.right" : "chevron.down")
                                .font(.system(size: 9))
                                .foregroundStyle(MacIDEATheme.tertiaryText)
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                }
                .buttonStyle(.plain)
                .macideaPointer()

                if !item.isCollapsed && !item.output.isEmpty {
                    Rectangle().fill(MacIDEATheme.divider).frame(height: 1)
                    ScrollView([.horizontal, .vertical], showsIndicators: true) {
                        Text(String(item.output.prefix(2000)))
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(MacIDEATheme.secondaryText)
                            .textSelection(.enabled)
                            .padding(8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 180)
                }
            }
            .background(MacIDEATheme.raised.opacity(0.55))
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(MacIDEATheme.divider, lineWidth: 1))

        case .fileChanges:
            HStack(spacing: 6) {
                Image(systemName: "doc.badge.plus")
                    .font(.system(size: 10.5))
                    .foregroundStyle(MacIDEATheme.accent)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        ForEach(item.fileChanges) { change in
                            Button {
                                feature.openFileFromTimeline(change.path)
                            } label: {
                                HStack(spacing: 3) {
                                    Text(change.kind.badge)
                                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                                        .foregroundStyle(badgeColor(change.kind))
                                    Text((change.path as NSString).lastPathComponent)
                                        .font(.system(size: 10.5, design: .monospaced))
                                        .foregroundStyle(MacIDEATheme.primaryText)
                                }
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(MacIDEATheme.inputBackground)
                                .clipShape(RoundedRectangle(cornerRadius: 4))
                            }
                            .buttonStyle(.plain)
                            .macideaPointer()
                            .help(change.path)
                        }
                    }
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(MacIDEATheme.raised.opacity(0.45))
            .clipShape(RoundedRectangle(cornerRadius: 6))

        case .approval:
            if let approval = item.approval {
                approvalCard(approval)
            }

        case .error:
            HStack(alignment: .top, spacing: 7) {
                Image(systemName: "exclamationmark.octagon.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(MacIDEATheme.error)
                Text(item.content)
                    .font(.system(size: 11.5))
                    .foregroundStyle(MacIDEATheme.primaryText)
                    .textSelection(.enabled)
            }
            .padding(9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(MacIDEATheme.error.opacity(0.10))
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(MacIDEATheme.error.opacity(0.35), lineWidth: 1))

        case .systemNotice:
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: "info.circle")
                    .font(.system(size: 11))
                    .foregroundStyle(MacIDEATheme.secondaryText)
                Text(item.content)
                    .font(.system(size: 11))
                    .foregroundStyle(MacIDEATheme.secondaryText)
                    .textSelection(.enabled)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
        }
    }

    private func approvalCard(_ request: AIAgentApprovalRequest) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Image(systemName: "checkmark.shield.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(MacIDEATheme.warning)
                Text(request.title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(MacIDEATheme.primaryText)
                Spacer()
                if let decision = request.decision {
                    Text(decision == .deny ? "Denied" : "Approved")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(decision == .deny ? MacIDEATheme.error : MacIDEATheme.success)
                }
            }
            Text(request.detail)
                .font(.system(size: 11))
                .foregroundStyle(MacIDEATheme.secondaryText)

            if let command = request.command, !command.isEmpty {
                Text("$ \(command)")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(MacIDEATheme.primaryText)
                    .textSelection(.enabled)
                    .padding(7)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(MacIDEATheme.inputBackground)
                    .clipShape(RoundedRectangle(cornerRadius: 5))
            }
            if let preview = request.diffPreview, !preview.isEmpty {
                Text(preview)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(MacIDEATheme.secondaryText)
                    .lineLimit(8)
                    .padding(7)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(MacIDEATheme.inputBackground)
                    .clipShape(RoundedRectangle(cornerRadius: 5))
            }

            if request.decision == nil {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 6) {
                        approvalActionButtons(request)
                        Spacer(minLength: 4)
                        approvalDenyButton(request)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 6) {
                            approvalActionButtons(request)
                            Spacer(minLength: 0)
                        }
                        HStack {
                            approvalDenyButton(request)
                            Spacer(minLength: 0)
                        }
                    }
                }
            }
        }
        .padding(10)
        .background(MacIDEATheme.warning.opacity(0.08))
        .clipShape(RoundedRectangle(cornerRadius: 7))
        .overlay(RoundedRectangle(cornerRadius: 7).stroke(MacIDEATheme.warning.opacity(0.45), lineWidth: 1))
    }

    @ViewBuilder
    private func approvalActionButtons(_ request: AIAgentApprovalRequest) -> some View {
        if request.allowsAllowOnce {
            Button("Allow Once") {
                feature.respondToApproval(requestID: request.id, decision: .allowOnce)
            }
            .buttonStyle(MacIDEAPrimaryButtonStyle(
                backgroundColor: MacIDEATheme.settingsPrimaryAction,
                restingOpacity: 1,
                horizontalPadding: 10,
                height: 24,
                fontSize: 11
            ))
            .fixedSize()
        }
        if request.allowsAllowAlways {
            Button("Allow Always") {
                feature.respondToApproval(requestID: request.id, decision: .allowAlways)
            }
            .buttonStyle(MacIDEASecondaryButtonStyle(horizontalPadding: 10, height: 24, fontSize: 11))
            .fixedSize()
        }
    }

    private func approvalDenyButton(_ request: AIAgentApprovalRequest) -> some View {
        Button("Deny") {
            feature.respondToApproval(requestID: request.id, decision: .deny)
        }
        .buttonStyle(MacIDEASecondaryButtonStyle(horizontalPadding: 10, height: 24, fontSize: 11))
        .fixedSize()
    }

    private var planProposalActionBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "map.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(MacIDEATheme.accent)
                Text("Plan ready to implement")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(MacIDEATheme.primaryText)
                    .lineLimit(1)
                Spacer()
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) {
                    planActionButtons
                    Spacer(minLength: 4)
                    planCopyButton
                }
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        planActionButtons
                        Spacer(minLength: 0)
                    }
                    HStack {
                        Spacer()
                        planCopyButton
                    }
                }
            }
        }
        .padding(9)
        .background(MacIDEATheme.accent.opacity(0.08))
        .clipShape(RoundedRectangle(cornerRadius: 7))
        .overlay(RoundedRectangle(cornerRadius: 7).stroke(MacIDEATheme.accent.opacity(0.35), lineWidth: 1))
    }

    @ViewBuilder
    private var planActionButtons: some View {
        Button {
            feature.implementPlan(from: turn, inNewWorktree: false)
        } label: {
            Label("Implement Plan", systemImage: "play.fill")
        }
        .buttonStyle(MacIDEAPrimaryButtonStyle(
            backgroundColor: MacIDEATheme.settingsPrimaryAction,
            restingOpacity: 1,
            horizontalPadding: 10,
            height: 24,
            fontSize: 11
        ))
        .fixedSize()

        if feature.selectedThread?.worktreePath == nil {
            Button {
                feature.implementPlan(from: turn, inNewWorktree: true)
            } label: {
                Label("Worktree", systemImage: "arrow.triangle.branch")
            }
            .buttonStyle(MacIDEASecondaryButtonStyle(horizontalPadding: 9, height: 24, fontSize: 11))
            .fixedSize()
            .help("Create an isolated Git worktree and implement this plan there")
        }
    }

    private var planCopyButton: some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(turn.assistantResponseText, forType: .string)
        } label: {
            Label("Copy", systemImage: "doc.on.doc")
                .font(.system(size: 10.5))
        }
        .buttonStyle(.plain)
        .foregroundStyle(MacIDEATheme.secondaryText)
        .fixedSize()
        .macideaPointer()
    }

    private var turnFooter: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                turnFooterMetadata
                Spacer(minLength: 4)
                turnFooterActions
            }
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    turnFooterMetadata
                    Spacer(minLength: 0)
                }
                HStack(spacing: 8) {
                    Spacer(minLength: 0)
                    turnFooterActions
                }
            }
        }
        .padding(.horizontal, 2)
    }

    @ViewBuilder
    private var turnFooterMetadata: some View {
        Text(turn.startedAt.formatted(date: .omitted, time: .shortened))
            .font(.system(size: 10))
            .foregroundStyle(MacIDEATheme.tertiaryText)
            .fixedSize()

        if let duration = turn.durationSeconds, duration >= 0.2 {
            Text(Self.formatDuration(duration))
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(MacIDEATheme.tertiaryText)
                .fixedSize()
        }

        if turn.status == .cancelled {
            Text("Cancelled")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(MacIDEATheme.warning)
                .fixedSize()
        } else if let usage = turn.usage, usage.totalTokens > 0 {
            Text("\(usage.inputTokens) in · \(usage.outputTokens) out")
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(MacIDEATheme.tertiaryText)
                .lineLimit(1)
        }
    }

    @ViewBuilder
    private var turnFooterActions: some View {
        if turn.canRevertCheckpoint, let checkpoint = turn.checkpoint {
            Button {
                onRequestRevert(checkpoint)
            } label: {
                Label("Revert", systemImage: "arrow.uturn.backward")
                    .font(.system(size: 10.5, weight: .medium))
            }
            .buttonStyle(.plain)
            .foregroundStyle(MacIDEATheme.warning)
            .fixedSize()
            .macideaPointer()
            .help("Restore workspace files to the pre-turn checkpoint")
        }

        if turn.status == .failed || turn.status == .cancelled {
            Button {
                feature.retryTurn(turn)
            } label: {
                Label("Retry", systemImage: "arrow.clockwise")
                    .font(.system(size: 10.5, weight: .medium))
            }
            .buttonStyle(.plain)
            .foregroundStyle(MacIDEATheme.accent)
            .fixedSize()
            .macideaPointer()
            .help("Retry this prompt")
        }

        Button {
            feature.loadTurnIntoComposer(turn)
        } label: {
            Image(systemName: "arrow.uturn.left")
                .font(.system(size: 10))
        }
        .buttonStyle(.plain)
        .foregroundStyle(MacIDEATheme.tertiaryText)
        .macideaPointer()
        .help("Edit prompt in composer")

        let replyText = turn.assistantResponseText
        if !replyText.isEmpty {
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(replyText, forType: .string)
            } label: {
                Image(systemName: "doc.on.doc")
                    .font(.system(size: 10.5))
            }
            .buttonStyle(.plain)
            .foregroundStyle(MacIDEATheme.tertiaryText)
            .macideaPointer()
            .help("Copy response")
        }
    }

    private static func formatElapsed(_ seconds: Int) -> String {
        if seconds < 60 { return "\(seconds)s" }
        return "\(seconds / 60)m \(seconds % 60)s"
    }

    private static func formatDuration(_ seconds: TimeInterval) -> String {
        if seconds < 10 { return String(format: "%.1fs", seconds) }
        return formatElapsed(Int(seconds.rounded()))
    }

    @ViewBuilder
    private func statusIcon(_ status: AIAgentToolCallStatus) -> some View {
        switch status {
        case .running:
            ProgressView().controlSize(.mini)
        case .waitingApproval:
            Image(systemName: "hand.raised.fill").font(.system(size: 10)).foregroundStyle(MacIDEATheme.warning)
        case .completed:
            Image(systemName: "checkmark.circle.fill").font(.system(size: 10.5)).foregroundStyle(MacIDEATheme.success)
        case .failed:
            Image(systemName: "xmark.circle.fill").font(.system(size: 10.5)).foregroundStyle(MacIDEATheme.error)
        case .denied:
            Image(systemName: "slash.circle.fill").font(.system(size: 10.5)).foregroundStyle(MacIDEATheme.warning)
        }
    }

    private func badgeColor(_ kind: AIAgentFileChangeKind) -> Color {
        switch kind {
        case .added: MacIDEATheme.success
        case .modified: MacIDEATheme.warning
        case .deleted: MacIDEATheme.error
        case .renamed: MacIDEATheme.accent
        }
    }
}
