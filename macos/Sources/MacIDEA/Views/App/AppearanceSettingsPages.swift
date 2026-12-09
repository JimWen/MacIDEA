import SwiftUI

// MARK: - Appearance & Behavior › Menus and Toolbars

struct MenusAndToolbarsSettingsPageView: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var settings: AppSettings
    let onNavigate: (SettingsCategory) -> Void

    var body: some View {
        let chrome = settings.workbenchChromeVisibility

        MacIDEASettingsPageContainer(
            title: "Menus and Toolbars",
            breadcrumbTrail: SettingsCategory.menusAndToolbars.breadcrumbTrail
        ) {
            Button("Restore Toolbar Defaults") {
                settings.restoreToolbarDefaults()
            }
            .buttonStyle(MacIDEASecondaryButtonStyle(horizontalPadding: 10, height: 26, fontSize: 12))
        } content: {
            MacIDEASettingsSection(
                "Main Toolbar",
                subtitle: "Choose which widgets appear in the top workbench toolbar. Project Switcher and Quick Settings stay available for navigation."
            ) {
                liveToolbarPreview(chrome: chrome)

                MacIDEASettingsCheckbox(
                    isOn: $settings.workbenchChromeVisibility.showMainToolbar,
                    title: "Show Main Toolbar widgets"
                )

                VStack(alignment: .leading, spacing: 10) {
                    MacIDEASettingsCheckbox(
                        isOn: $settings.workbenchChromeVisibility.showToolbarBranchWidget,
                        title: "Git Branch switcher"
                    )
                    MacIDEASettingsCheckbox(
                        isOn: $settings.workbenchChromeVisibility.showToolbarRunControls,
                        title: "Run and Debug controls"
                    )
                    MacIDEASettingsCheckbox(
                        isOn: $settings.workbenchChromeVisibility.showToolbarUpdateControl,
                        title: "Update status indicator"
                    )
                    MacIDEASettingsCheckbox(
                        isOn: $settings.workbenchChromeVisibility.showToolbarBackgroundPicker,
                        title: "Workbench background picker"
                    )
                    MacIDEASettingsCheckbox(
                        isOn: $settings.workbenchChromeVisibility.showToolbarSearchEverywhere,
                        title: "Search Everywhere button"
                    )
                }
                .padding(.leading, 24)
                .disabled(!chrome.showMainToolbar)
                .opacity(chrome.showMainToolbar ? 1 : 0.5)
            }

            MacIDEASettingsSection("Navigation & Tool Window Bars") {
                MacIDEASettingsCheckbox(
                    isOn: $settings.workbenchChromeVisibility.showToolWindowBars,
                    title: "Show tool window bars (left and right rails)"
                )
                MacIDEASettingsCheckbox(
                    isOn: $settings.workbenchChromeVisibility.showEditorBreadcrumbs,
                    title: "Show editor breadcrumbs in status bar"
                )
                MacIDEASettingsCheckbox(
                    isOn: $settings.compactModeEnabled,
                    title: "Compact mode (tighter toolbars, tabs, and tree rows)"
                )

                let layoutSelection = Binding<WorkbenchLayoutPreset>(
                    get: { settings.workbenchLayoutPreset },
                    set: { model.applyWorkbenchLayoutPreset($0) }
                )
                MacIDEASettingsFormRow("Workspace layout") {
                    MacIDEASettingsSelect(
                        selection: layoutSelection,
                        options: WorkbenchLayoutPreset.allCases,
                        width: 260,
                        accessibilityLabel: "Workspace layout",
                        title: \WorkbenchLayoutPreset.title
                    )
                }
            }

            MacIDEASettingsSection("Status Bar Widgets") {
                MacIDEASettingsCheckbox(
                    isOn: $settings.workbenchChromeVisibility.showStatusBar,
                    title: "Show Status Bar"
                )

                VStack(alignment: .leading, spacing: 10) {
                    MacIDEASettingsCheckbox(
                        isOn: $settings.workbenchChromeVisibility.showStatusBarCaretPosition,
                        title: "Line and column indicator"
                    )
                    MacIDEASettingsCheckbox(
                        isOn: $settings.workbenchChromeVisibility.showStatusBarEncodingAndLineSeparator,
                        title: "Line separator and file encoding"
                    )
                    MacIDEASettingsCheckbox(
                        isOn: $settings.workbenchChromeVisibility.showStatusBarIndentation,
                        title: "Indentation (tabs / spaces)"
                    )
                    MacIDEASettingsCheckbox(
                        isOn: $settings.workbenchChromeVisibility.showStatusBarMemoryIndicator,
                        title: "Memory indicator"
                    )
                    MacIDEASettingsCheckbox(
                        isOn: $settings.workbenchChromeVisibility.showStatusBarFPSIndicator,
                        title: "Frame rate (FPS) indicator"
                    )
                    MacIDEASettingsCheckbox(
                        isOn: $settings.workbenchChromeVisibility.showStatusBarGitStatus,
                        title: "Git change count summary"
                    )
                }
                .padding(.leading, 24)
                .disabled(!chrome.showStatusBar)
                .opacity(chrome.showStatusBar ? 1 : 0.5)
            }

            MacIDEASettingsSection("Menu Actions & Shortcuts") {
                HStack(spacing: 10) {
                    Text("Customize keyboard shortcuts for menu and toolbar actions in Keymap.")
                        .font(MacIDEATheme.smallFont)
                        .foregroundStyle(MacIDEATheme.secondaryText)
                    Spacer(minLength: 8)
                    Button("Open Keymap…") {
                        onNavigate(.keymap)
                    }
                    .buttonStyle(.link)
                    .font(MacIDEATheme.smallFont)
                    .macideaPointer()
                }
            }
        }
    }

    private func liveToolbarPreview(chrome: WorkbenchChromeVisibility) -> some View {
        HStack(spacing: 8) {
            HStack(spacing: 4) {
                Circle().fill(Color.red.opacity(0.7)).frame(width: 7, height: 7)
                Circle().fill(Color.yellow.opacity(0.7)).frame(width: 7, height: 7)
                Circle().fill(Color.green.opacity(0.7)).frame(width: 7, height: 7)
            }
            .padding(.trailing, 4)

            toolbarChip(icon: "folder.fill", title: "Project", active: true)
            if chrome.showMainToolbar && chrome.showToolbarBranchWidget {
                toolbarChip(icon: "arrow.triangle.branch", title: "main", active: true)
            }
            Spacer(minLength: 8)
            if chrome.showMainToolbar {
                if chrome.showToolbarRunControls {
                    toolbarChip(icon: "play.fill", title: nil, active: true, tint: MacIDEATheme.runAction)
                    toolbarChip(icon: "ladybug.fill", title: nil, active: true)
                }
                if chrome.showToolbarUpdateControl {
                    toolbarChip(icon: "arrow.down.circle", title: nil, active: true)
                }
                if chrome.showToolbarBackgroundPicker {
                    toolbarChip(icon: "photo", title: nil, active: true)
                }
                if chrome.showToolbarSearchEverywhere {
                    toolbarChip(icon: "magnifyingglass", title: nil, active: true)
                }
            }
            toolbarChip(icon: "gearshape", title: nil, active: true)
        }
        .padding(.horizontal, 10)
        .frame(height: 32)
        .frame(maxWidth: .infinity)
        .background(MacIDEATheme.inputBackground)
        .clipShape(RoundedRectangle(cornerRadius: MacIDEATheme.Metrics.controlCornerRadius))
        .overlay {
            RoundedRectangle(cornerRadius: MacIDEATheme.Metrics.controlCornerRadius)
                .stroke(MacIDEATheme.inputBorder, lineWidth: 1)
        }
    }

    private func toolbarChip(
        icon: String,
        title: String?,
        active: Bool,
        tint: Color = MacIDEATheme.secondaryText
    ) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(tint)
            if let title {
                Text(verbatim: title)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(MacIDEATheme.primaryText)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, title == nil ? 5 : 7)
        .frame(height: 20)
        .background(MacIDEATheme.settingsControlBackground)
        .clipShape(RoundedRectangle(cornerRadius: 4))
        .opacity(active ? 1 : 0.4)
    }
}

// MARK: - Appearance & Behavior › File Colors

struct FileColorsSettingsPageView: View {
    @ObservedObject var settings: AppSettings
    @State private var newPattern = ""
    @State private var newTint: FileColorTint = .blue

    var body: some View {
        MacIDEASettingsPageContainer(
            title: "File Colors",
            breadcrumbTrail: SettingsCategory.fileColors.breadcrumbTrail
        ) {
            MacIDEASettingsSection(
                "Scope Highlighting",
                subtitle: "Tint matching directories and filename patterns in the Project tree and editor tabs."
            ) {
                MacIDEASettingsCheckbox(
                    isOn: $settings.fileColorsEnabled,
                    title: "Enable File Colors in Project tree and editor tabs"
                )
            }

            MacIDEASettingsSection(
                "Color Rules",
                subtitle: "Matches workspace-relative directory prefixes (such as tests or docs) or wildcard filename patterns (such as *_test.go)."
            ) {
                HStack(spacing: 8) {
                    TextField("Pattern (e.g. tests, *_test.go, docs)", text: $newPattern)
                        .macideaSettingsTextField()
                        .frame(maxWidth: 260)
                        .onSubmit { addRule() }

                    MacIDEASettingsSelect(
                        selection: $newTint,
                        options: FileColorTint.allCases,
                        width: 128,
                        accessibilityLabel: "Color",
                        title: \FileColorTint.title
                    )

                    Button("Add") {
                        addRule()
                    }
                    .buttonStyle(MacIDEASecondaryButtonStyle(horizontalPadding: 12, height: 30, fontSize: 12))
                    .disabled(newPattern.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                    Spacer(minLength: 0)
                }

                if settings.fileColorRules.isEmpty {
                    Text("No file color rules configured yet.")
                        .font(MacIDEATheme.smallFont)
                        .foregroundStyle(MacIDEATheme.tertiaryText)
                        .padding(.vertical, 6)
                } else {
                    VStack(spacing: 0) {
                        ForEach(Array(settings.fileColorRules.enumerated()), id: \.element.id) { index, rule in
                            if index > 0 {
                                Rectangle().fill(MacIDEATheme.divider).frame(height: 1)
                            }
                            HStack(spacing: 10) {
                                Circle()
                                    .fill(rule.tint.dotColor)
                                    .frame(width: 9, height: 9)
                                Text(verbatim: rule.pattern)
                                    .font(.system(size: 12, design: .monospaced))
                                    .foregroundStyle(MacIDEATheme.primaryText)
                                    .lineLimit(1)
                                Spacer(minLength: 8)
                                MacIDEASettingsSelect(
                                    selection: tintBinding(for: rule.id),
                                    options: FileColorTint.allCases,
                                    width: 118,
                                    accessibilityLabel: "Color",
                                    title: \FileColorTint.title
                                )
                                Button {
                                    removeRule(id: rule.id)
                                } label: {
                                    Image(systemName: "trash")
                                        .font(.system(size: 11))
                                        .foregroundStyle(MacIDEATheme.secondaryText)
                                }
                                .macideaIconButton()
                                .help("Remove")
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                        }
                    }
                    .background(MacIDEATheme.inputBackground)
                    .clipShape(RoundedRectangle(cornerRadius: MacIDEATheme.Metrics.controlCornerRadius))
                    .overlay {
                        RoundedRectangle(cornerRadius: MacIDEATheme.Metrics.controlCornerRadius)
                            .stroke(MacIDEATheme.inputBorder, lineWidth: 1)
                    }
                }

                HStack(spacing: 10) {
                    Button("Apply Recommended Scope Colors") {
                        settings.applyRecommendedFileColorPresets()
                    }
                    .buttonStyle(MacIDEASecondaryButtonStyle(horizontalPadding: 12, height: 28, fontSize: 12))

                    if !settings.fileColorRules.isEmpty {
                        Button("Clear All") {
                            settings.fileColorRules = []
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 12))
                        .foregroundStyle(MacIDEATheme.error)
                        .macideaPointer()
                    }

                    Spacer()
                    Text("\(settings.fileColorRules.count) rule(s)")
                        .font(MacIDEATheme.smallFont)
                        .foregroundStyle(MacIDEATheme.secondaryText)
                }
            }
        }
    }

    private func addRule() {
        let trimmed = newPattern.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        settings.setFileColor(forRelativePath: trimmed, tint: newTint)
        settings.fileColorsEnabled = true
        newPattern = ""
    }

    private func removeRule(id: UUID) {
        settings.fileColorRules.removeAll { $0.id == id }
    }

    private func tintBinding(for id: UUID) -> Binding<FileColorTint> {
        Binding(
            get: { settings.fileColorRules.first(where: { $0.id == id })?.tint ?? .blue },
            set: { newValue in
                guard let index = settings.fileColorRules.firstIndex(where: { $0.id == id }) else { return }
                settings.fileColorRules[index].tint = newValue
            }
        )
    }
}

// MARK: - Appearance & Behavior › Notifications

struct NotificationsSettingsPageView: View {
    @ObservedObject var settings: AppSettings

    var body: some View {
        MacIDEASettingsPageContainer(
            title: "Notifications",
            breadcrumbTrail: SettingsCategory.notifications.breadcrumbTrail
        ) {
            MacIDEASettingsSection(
                "Popups & Do Not Disturb",
                subtitle: "Control floating notification balloons. All notifications remain logged in the Notifications tool window."
            ) {
                MacIDEASettingsCheckbox(
                    isOn: $settings.notificationsShowPopups,
                    title: "Display balloon notifications"
                )

                MacIDEASettingsFormRow(
                    "Minimum popup severity",
                    helpText: "Events below this severity are still recorded in the Notifications log without showing a toast."
                ) {
                    MacIDEASettingsSelect(
                        selection: $settings.notificationsMinimumPopupSeverity,
                        options: NotificationPopupSeverity.allCases,
                        width: 240,
                        accessibilityLabel: "Minimum popup severity",
                        title: \NotificationPopupSeverity.title
                    )
                }
                .disabled(!settings.notificationsShowPopups)
                .opacity(settings.notificationsShowPopups ? 1 : 0.5)

                MacIDEASettingsFormRow("Popup duration") {
                    MacIDEASettingsSelect(
                        selection: $settings.notificationsDurationScale,
                        options: NotificationDurationScale.allCases,
                        width: 240,
                        accessibilityLabel: "Popup duration",
                        title: \NotificationDurationScale.title
                    )
                }
                .disabled(!settings.notificationsShowPopups)
                .opacity(settings.notificationsShowPopups ? 1 : 0.5)
            }
        }
    }
}
