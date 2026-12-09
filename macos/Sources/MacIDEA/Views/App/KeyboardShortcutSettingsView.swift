import MacIDEACoreContracts
import SwiftUI

struct KeyboardShortcutSettingsView: View {
    @ObservedObject var feature: KeyboardShortcutFeatureModel
    @ObservedObject private var localizationCenter = MacIDEALocalizationCenter.shared
    let language: AppLanguage
    @State private var query = ""
    @State private var editingTarget: EditingTarget?
    @State private var validationIssue: ValidationIssue?

    private struct EditingTarget: Equatable {
        let commandID: String
        let bindingIndex: Int?
    }

    private enum ValidationIssue: Equatable {
        case needsActionModifier
        case duplicateBinding
        case conflict(commandTitle: String)
    }

    var body: some View {
        let _ = localizationCenter.revision
        VStack(alignment: .leading, spacing: 0) {
            MacIDEASettingsPageHeader(title: "Keymap") {
                Button("Restore All Defaults") {
                    editingTarget = nil
                    validationIssue = nil
                    feature.resetAll()
                }
                .buttonStyle(MacIDEASecondaryButtonStyle())
            }

            VStack(alignment: .leading, spacing: 10) {
                Text("Customize shortcuts for MacIDEA actions. Changes apply immediately.")
                    .font(MacIDEATheme.smallFont)
                    .foregroundStyle(MacIDEATheme.secondaryText)

                MacIDEASettingsSearchField("Search actions or shortcuts", text: $query) { _ in
                    editingTarget = nil
                    validationIssue = nil
                }
            }
            .padding(.horizontal, MacIDEASettingsLayout.pageHorizontalPadding)
            .padding(.top, 14)
            .padding(.bottom, 12)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: MacIDEASettingsLayout.sectionSpacing) {
                    let sections = feature.groupedCommands(query: query) { command in
                        [
                            Self.localizedString(command.title, language: language),
                            Self.localizedString(command.subtitle, language: language),
                            Self.localizedString(command.group.rawValue, language: language)
                        ].joined(separator: " ")
                    }
                    if sections.isEmpty {
                        emptyState
                    } else {
                        ForEach(sections) { section in
                            commandSection(section)
                        }
                    }
                }
                .padding(.horizontal, MacIDEASettingsLayout.pageHorizontalPadding)
                .padding(.top, 6)
                .padding(.bottom, MacIDEASettingsLayout.pageVerticalPadding)
            }
            .macideaScrollViewChrome(alwaysShowVertical: true, usesCompactScrollers: true)
        }
        .foregroundStyle(MacIDEATheme.primaryText)
        .background(MacIDEATheme.settingsSurface)
    }

    private func commandSection(_ section: KeyboardShortcutCommandSection) -> some View {
        MacIDEASettingsSection(LocalizedStringKey(section.group.rawValue)) {
            VStack(spacing: 0) {
                ForEach(Array(section.commands.enumerated()), id: \.element.id) { index, command in
                    commandRow(command)
                    if index < section.commands.count - 1 {
                        Rectangle().fill(MacIDEATheme.divider).frame(height: 1)
                    }
                }
            }
            .macideaRoundedControlBackground(MacIDEATheme.sidebar)
            .overlay {
                RoundedRectangle(cornerRadius: MacIDEATheme.Metrics.controlCornerRadius)
                    .stroke(MacIDEATheme.divider, lineWidth: 1)
            }
        }
    }

    private func commandRow(_ command: MacIDEACommandDefinition) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(LocalizedStringKey(command.title))
                        .font(.system(size: 12.5, weight: .medium))
                    Text(command.id)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(MacIDEATheme.tertiaryText)
                }
                .frame(minWidth: 160, maxWidth: .infinity, alignment: .leading)

                shortcutControls(for: command)

                if feature.isCustomized(command.id) {
                    Button("Reset") {
                        cancelEditing()
                        feature.resetCommand(command.id)
                    }
                    .buttonStyle(.borderless)
                    .font(.system(size: 11.5))
                    .foregroundStyle(MacIDEATheme.accent)
                    .macideaPointer()
                }
            }

            ForEach(feature.conflicts(for: command.id)) { conflict in
                Label {
                    Text(conflict.binding.displayText) + Text(" is not active; also assigned to ")
                        + Text(conflict.commandIDs.map {
                            Self.localizedString(MacIDEACommandCatalog.command(id: $0)?.title ?? $0, language: language)
                        }.joined(separator: ", "))
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill")
                }
                .font(.system(size: 11))
                .foregroundStyle(MacIDEATheme.warning)
            }

            if editingTarget?.commandID == command.id {
                KeyboardShortcutRecorderView(
                    feature: feature,
                    commandID: command.id,
                    onRecorded: { binding in save(binding, for: command) },
                    onInvalid: {
                        validationIssue = .needsActionModifier
                    },
                    onCancel: cancelEditing
                )
                .id("\(command.id)-\(editingTarget?.bindingIndex ?? -1)")

                if let validationIssue {
                    Label {
                        validationMessage(for: validationIssue)
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill")
                    }
                    .font(.system(size: 11))
                    .foregroundStyle(MacIDEATheme.warning)
                }
            }
        }
        .foregroundStyle(MacIDEATheme.primaryText)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private func shortcutControls(for command: MacIDEACommandDefinition) -> some View {
        let bindings = feature.configuredBindings(for: command.id)
        return HStack(spacing: 6) {
            if bindings.isEmpty {
                Button("Not Assigned") { beginEditing(commandID: command.id, bindingIndex: nil) }
                    .buttonStyle(.borderless)
                    .foregroundStyle(MacIDEATheme.tertiaryText)
                    .macideaPointer()
            } else {
                ForEach(Array(bindings.enumerated()), id: \.offset) { index, binding in
                    bindingChip(binding, commandID: command.id, index: index)
                }
            }

            Button {
                beginEditing(commandID: command.id, bindingIndex: nil)
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 10, weight: .semibold))
            }
            .buttonStyle(.borderless)
            .help("Add Shortcut")
            .macideaPointer()
        }
    }

    private func bindingChip(
        _ binding: KeyboardShortcutBinding,
        commandID: String,
        index: Int
    ) -> some View {
        HStack(spacing: 3) {
            Button(binding.displayText) {
                beginEditing(commandID: commandID, bindingIndex: index)
            }
            .buttonStyle(.borderless)
            .font(.system(size: 11.5, weight: .medium, design: .rounded))
            .macideaPointer()

            Button {
                removeBinding(commandID: commandID, index: index)
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 8, weight: .bold))
            }
            .buttonStyle(.borderless)
            .help("Remove")
            .macideaPointer()
        }
        .padding(.horizontal, 7)
        .frame(height: 24)
        .background(MacIDEATheme.settingsControlBackground)
        .clipShape(RoundedRectangle(cornerRadius: 4))
        .overlay {
            RoundedRectangle(cornerRadius: 4)
                .stroke(MacIDEATheme.inputBorder, lineWidth: 1)
        }
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: "keyboard.badge.ellipsis")
                .font(.system(size: 28))
            Text("No matching commands")
                .font(.system(size: 13, weight: .medium))
        }
        .foregroundStyle(MacIDEATheme.secondaryText)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 64)
    }

    private func beginEditing(commandID: String, bindingIndex: Int?) {
        validationIssue = nil
        editingTarget = EditingTarget(commandID: commandID, bindingIndex: bindingIndex)
    }

    private func cancelEditing() {
        editingTarget = nil
        validationIssue = nil
    }

    private func save(_ binding: KeyboardShortcutBinding, for command: MacIDEACommandDefinition) {
        guard let editingTarget, editingTarget.commandID == command.id else { return }
        var bindings = feature.configuredBindings(for: command.id)
        if let index = editingTarget.bindingIndex, bindings.indices.contains(index) {
            bindings[index] = binding
        } else {
            bindings.append(binding)
        }

        do {
            try feature.replaceBindings(for: command.id, with: bindings)
            cancelEditing()
        } catch KeyboardShortcutUpdateError.conflict(let commandID) {
            let title = MacIDEACommandCatalog.command(id: commandID)?.title ?? commandID
            validationIssue = .conflict(commandTitle: title)
        } catch KeyboardShortcutUpdateError.duplicateBinding {
            validationIssue = .duplicateBinding
        } catch {
            validationIssue = .needsActionModifier
        }
    }

    @ViewBuilder
    private func validationMessage(for issue: ValidationIssue) -> some View {
        switch issue {
        case .needsActionModifier:
            Text("Shortcut needs Command, Control, or Option")
        case .duplicateBinding:
            Text("Shortcut is already assigned to this command")
        case .conflict(let commandTitle):
            Text("Conflicts with \(Text(LocalizedStringKey(commandTitle)))")
        }
    }

    private func removeBinding(commandID: String, index: Int) {
        cancelEditing()
        var bindings = feature.configuredBindings(for: commandID)
        guard bindings.indices.contains(index) else { return }
        bindings.remove(at: index)
        do {
            try feature.replaceBindings(for: commandID, with: bindings)
        } catch KeyboardShortcutUpdateError.conflict(let ownerID) {
            editingTarget = EditingTarget(commandID: commandID, bindingIndex: nil)
            let title = MacIDEACommandCatalog.command(id: ownerID)?.title ?? ownerID
            validationIssue = .conflict(commandTitle: title)
        } catch {
            editingTarget = EditingTarget(commandID: commandID, bindingIndex: nil)
            validationIssue = .needsActionModifier
        }
    }

    /// Resolves shortcut labels through `MacIDEALocalizationRuntime` so active
    /// declarative language packs work seamlessly without requiring host `.lproj` files.
    nonisolated static func localizedString(
        _ key: String,
        language: AppLanguage? = nil,
        runtime: MacIDEALocalizationRuntime = .shared
    ) -> String {
        if let language {
            return MacIDEASettingsLocalization.localizedString(
                key,
                localeID: language.rawValue,
                runtime: runtime
            )
        }
        return MacIDEASettingsLocalization.localizedString(key, runtime: runtime)
    }
}
