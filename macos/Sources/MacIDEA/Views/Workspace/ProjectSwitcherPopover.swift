import SwiftUI

enum ProjectSwitcherLayoutMetrics {
    static let width: CGFloat = 390
    static let maximumHeight: CGFloat = 520
}

struct ProjectSwitcherPopover: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var projectSessions: ProjectSessionManager
    @Binding var isPresented: Bool
    let onNewProject: () -> Void
    let onOpenProject: () -> Void
    let onCloneRepository: () -> Void
    let onOpenRecentProject: (RecentProject) -> Void

    private var openProjectPaths: Set<String> {
        Set(projectSessions.switcherProjects.compactMap { $0.workspaceURL?.standardizedFileURL.path })
    }

    private var recentProjects: [RecentProject] {
        model.recentProjects.filter { !openProjectPaths.contains($0.url.standardizedFileURL.path) }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                VStack(spacing: 2) {
                    actionRow(icon: "plus", title: "New Project…", action: onNewProject)
                    actionRow(icon: "folder", title: "Open…", action: onOpenProject)
                    actionRow(
                        icon: "point.3.connected.trianglepath.dotted",
                        title: "Clone Repository…",
                        action: onCloneRepository
                    )
                }

                divider

                sectionTitle("Open Projects")
                ForEach(projectSessions.switcherProjects) { projectModel in
                    openProjectRow(projectModel)
                }

                divider

                sectionTitle("Recent Projects")
                if recentProjects.isEmpty {
                    Text("No recent projects")
                        .font(.system(size: 12))
                        .foregroundStyle(MacIDEATheme.secondaryText)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 12)
                } else {
                    ForEach(recentProjects) { project in
                        recentProjectRow(project)
                    }
                }
            }
            .padding(8)
        }
        .frame(width: ProjectSwitcherLayoutMetrics.width)
        .frame(maxHeight: ProjectSwitcherLayoutMetrics.maximumHeight)
    }

    private var divider: some View {
        Rectangle()
            .fill(MacIDEATheme.divider)
            .frame(height: 1)
            .padding(.vertical, 8)
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(LocalizedStringKey(title))
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(MacIDEATheme.secondaryText)
            .padding(.horizontal, 10)
            .padding(.bottom, 5)
    }

    private func actionRow(icon: String, title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                MacIDEASystemIcon(systemImage: icon)
                    .font(.system(size: 16, weight: .regular))
                    .frame(width: 20)
                Text(LocalizedStringKey(title))
                    .font(.system(size: 13, weight: .medium))
                Spacer(minLength: 0)
            }
            .foregroundStyle(MacIDEATheme.primaryText)
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: 30)
            .contentShape(Rectangle())
            .macideaRowHover(cornerRadius: 5)
        }
        .buttonStyle(.plain)
        .macideaPointer()
    }

    private func openProjectRow(_ projectModel: AppModel) -> some View {
        let isCurrent = projectModel.id == projectSessions.activeSessionID
        return Button {
            isPresented = false
            if let url = projectModel.workspaceURL {
                model.openProject(url)
            }
        } label: {
            projectRowContent(
                name: projectModel.projectName,
                path: projectModel.workspaceURL?.path ?? "",
                isCurrent: isCurrent
            )
        }
        .buttonStyle(.plain)
        .macideaPointer()
        .macideaRowHover(
            isActive: isCurrent,
            cornerRadius: 5,
            activeBackground: MacIDEATheme.subtleSelection
        )
    }

    private func recentProjectRow(_ project: RecentProject) -> some View {
        let exists = model.fileExists(at: project.url)
        return Button {
            guard exists else { return }
            onOpenRecentProject(project)
        } label: {
            projectRowContent(
                name: project.name,
                path: project.path,
                isCurrent: false
            )
        }
        .buttonStyle(.plain)
        .disabled(!exists)
        .macideaPointer()
        .macideaRowHover(cornerRadius: 5)
    }

    private func projectRowContent(
        name: String,
        path: String,
        isCurrent: Bool
    ) -> some View {
        HStack(spacing: 10) {
            ProjectBadge(name: name, size: 24)

            VStack(alignment: .leading, spacing: 2) {
                Text(name)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(model.fileExists(at: URL(fileURLWithPath: path)) ? MacIDEATheme.primaryText : MacIDEATheme.secondaryText)
                    .lineLimit(1)
                Text(path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                    .font(.system(size: 11))
                    .foregroundStyle(MacIDEATheme.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: 6)

            if isCurrent {
                Image(systemName: "checkmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(MacIDEATheme.accent)
            }
        }
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity, minHeight: 46, alignment: .leading)
        .contentShape(Rectangle())
    }
}
