import Foundation
import MacIDEACoreContracts
import SwiftUI

/// Shared layout geometry for the GoLand / JetBrains New UI Settings design system.
/// Keeps every settings page left-aligned on the same 164pt label grid with crisp
/// spacing and sticky breadcrumb headers.
enum MacIDEASettingsLayout {
    static let pageHeaderHeight: CGFloat = 46
    static let pageHorizontalPadding: CGFloat = 24
    static let pageVerticalPadding: CGFloat = 20
    static let pageMaxWidth: CGFloat = 740
    static let sectionSpacing: CGFloat = 22
    static let sectionBodySpacing: CGFloat = 12
    static let formLabelWidth: CGFloat = 164
    static let formColumnGap: CGFloat = 14
    static let formControlLeadingOffset: CGFloat = formLabelWidth + formColumnGap
}

/// Runtime-backed localization lookup for settings controls that cross native AppKit
/// boundaries (menus, formatted text, search indexing) where `zh-Hans.lproj` does not
/// exist inside `Bundle.main` and translations live in `MacIDEALocalizationRuntime`.
enum MacIDEASettingsLocalization {
    static func localizedString(
        _ key: String,
        localeID: String? = nil,
        runtime: MacIDEALocalizationRuntime = .shared
    ) -> String {
        if let localeID {
            let normalized = localeID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if normalized == "en" || normalized.hasPrefix("en-") || normalized.hasPrefix("en_") {
                return englishHostString(forKey: key)
            }
            let translated = runtime.translate(key, locale: localeID, fallback: nil)
            if translated != key {
                return translated
            }
            return englishHostString(forKey: key)
        }
        if let translated = runtime.translateIfActive(key) {
            return translated
        }
        return Bundle.main.localizedString(forKey: key, value: key, table: nil)
    }

    static func format(_ key: String, _ arguments: CVarArg...) -> String {
        let template = localizedString(key)
        return String(format: template, arguments: arguments)
    }

    private static func englishHostString(forKey key: String) -> String {
        if let path = Bundle.main.path(forResource: "en", ofType: "lproj"),
           let enBundle = Bundle(path: path) {
            return enBundle.localizedString(forKey: key, value: key, table: nil)
        }
        return key
    }
}

/// Sticky 46pt top header with GoLand-style breadcrumb trail (`Parent › Subparent › Current`),
/// optional trailing action slot, and a crisp 1pt bottom divider.
struct MacIDEASettingsPageHeader<Trailing: View>: View {
    private let title: LocalizedStringKey
    private let breadcrumbTrail: [String]
    private let trailing: Trailing

    init(
        title: LocalizedStringKey,
        breadcrumbTrail: [String],
        @ViewBuilder trailing: () -> Trailing
    ) {
        self.title = title
        self.breadcrumbTrail = breadcrumbTrail
        self.trailing = trailing()
    }

    init(
        title: LocalizedStringKey,
        parentTitle: LocalizedStringKey? = nil,
        @ViewBuilder trailing: () -> Trailing
    ) {
        self.title = title
        if let parentTitle {
            // Preserve convenience initializer for single-parent 2-level pages.
            self.breadcrumbTrail = []
            self.singleParentTitle = parentTitle
        } else {
            self.breadcrumbTrail = []
            self.singleParentTitle = nil
        }
        self.trailing = trailing()
    }

    private var singleParentTitle: LocalizedStringKey? = nil

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    if !breadcrumbTrail.isEmpty {
                        ForEach(Array(breadcrumbTrail.enumerated()), id: \.offset) { _, segment in
                            Text(LocalizedStringKey(segment))
                                .font(.system(size: 12, weight: .regular))
                                .foregroundStyle(MacIDEATheme.secondaryText)
                                .lineLimit(1)
                            Image(systemName: "chevron.right")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(MacIDEATheme.tertiaryText)
                                .accessibilityHidden(true)
                        }
                    } else if let singleParentTitle {
                        Text(singleParentTitle)
                            .font(.system(size: 12, weight: .regular))
                            .foregroundStyle(MacIDEATheme.secondaryText)
                            .lineLimit(1)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(MacIDEATheme.tertiaryText)
                            .accessibilityHidden(true)
                    }
                    Text(title)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(MacIDEATheme.primaryText)
                        .lineLimit(1)
                }

                Spacer(minLength: 12)

                trailing
            }
            .padding(.horizontal, MacIDEASettingsLayout.pageHorizontalPadding)
            .frame(height: MacIDEASettingsLayout.pageHeaderHeight)
            .background(MacIDEATheme.settingsSurface)

            Rectangle()
                .fill(MacIDEATheme.divider)
                .frame(height: 1)
        }
    }
}

extension MacIDEASettingsPageHeader where Trailing == EmptyView {
    init(
        title: LocalizedStringKey,
        parentTitle: LocalizedStringKey? = nil
    ) {
        self.init(title: title, parentTitle: parentTitle) {
            EmptyView()
        }
    }

    init(
        title: LocalizedStringKey,
        breadcrumbTrail: [String]
    ) {
        self.init(title: title, breadcrumbTrail: breadcrumbTrail) {
            EmptyView()
        }
    }
}

/// Standard scrollable settings page shell combining a sticky breadcrumb header
/// with uniform 24pt/20pt padding and left-aligned 740pt max content width.
struct MacIDEASettingsPageContainer<Trailing: View, Content: View>: View {
    private let title: LocalizedStringKey
    private let parentTitle: LocalizedStringKey?
    private let breadcrumbTrail: [String]
    private let maxWidth: CGFloat?
    private let trailing: Trailing
    private let content: Content

    init(
        title: LocalizedStringKey,
        breadcrumbTrail: [String],
        maxWidth: CGFloat? = MacIDEASettingsLayout.pageMaxWidth,
        @ViewBuilder trailing: () -> Trailing,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.parentTitle = nil
        self.breadcrumbTrail = breadcrumbTrail
        self.maxWidth = maxWidth
        self.trailing = trailing()
        self.content = content()
    }

    init(
        title: LocalizedStringKey,
        parentTitle: LocalizedStringKey? = nil,
        maxWidth: CGFloat? = MacIDEASettingsLayout.pageMaxWidth,
        @ViewBuilder trailing: () -> Trailing,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.parentTitle = parentTitle
        self.breadcrumbTrail = []
        self.maxWidth = maxWidth
        self.trailing = trailing()
        self.content = content()
    }

    var body: some View {
        VStack(spacing: 0) {
            if !breadcrumbTrail.isEmpty {
                MacIDEASettingsPageHeader(title: title, breadcrumbTrail: breadcrumbTrail) {
                    trailing
                }
            } else {
                MacIDEASettingsPageHeader(title: title, parentTitle: parentTitle) {
                    trailing
                }
            }

            ScrollView {
                VStack(alignment: .leading, spacing: MacIDEASettingsLayout.sectionSpacing) {
                    content
                }
                .padding(.horizontal, MacIDEASettingsLayout.pageHorizontalPadding)
                .padding(.vertical, MacIDEASettingsLayout.pageVerticalPadding)
                .frame(maxWidth: maxWidth ?? .infinity, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .macideaScrollViewChrome(alwaysShowVertical: true, usesCompactScrollers: true)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(MacIDEATheme.settingsSurface)
    }
}

extension MacIDEASettingsPageContainer where Trailing == EmptyView {
    init(
        title: LocalizedStringKey,
        parentTitle: LocalizedStringKey? = nil,
        maxWidth: CGFloat? = MacIDEASettingsLayout.pageMaxWidth,
        @ViewBuilder content: () -> Content
    ) {
        self.init(
            title: title,
            parentTitle: parentTitle,
            maxWidth: maxWidth,
            trailing: { EmptyView() },
            content: content
        )
    }

    init(
        title: LocalizedStringKey,
        breadcrumbTrail: [String],
        maxWidth: CGFloat? = MacIDEASettingsLayout.pageMaxWidth,
        @ViewBuilder content: () -> Content
    ) {
        self.init(
            title: title,
            breadcrumbTrail: breadcrumbTrail,
            maxWidth: maxWidth,
            trailing: { EmptyView() },
            content: content
        )
    }
}

/// GoLand / IntelliJ-style titled separator section (`13pt semibold` title + hairline
/// divider across the remaining width, optional subtitle, and clean `12pt`-spaced body).
struct MacIDEASettingsSection<Content: View>: View {
    private let titleKey: LocalizedStringKey?
    private let verbatimTitle: String?
    private let subtitle: LocalizedStringKey?
    private let content: Content

    init(
        _ title: LocalizedStringKey,
        subtitle: LocalizedStringKey? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.titleKey = title
        self.verbatimTitle = nil
        self.subtitle = subtitle
        self.content = content()
    }

    init(
        verbatimTitle: String,
        subtitle: LocalizedStringKey? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.titleKey = nil
        self.verbatimTitle = verbatimTitle
        self.subtitle = subtitle
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: MacIDEASettingsLayout.sectionBodySpacing) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 10) {
                    if let titleKey {
                        Text(titleKey)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(MacIDEATheme.primaryText)
                            .fixedSize(horizontal: true, vertical: false)
                    } else if let verbatimTitle {
                        Text(verbatim: verbatimTitle)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(MacIDEATheme.primaryText)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    Rectangle()
                        .fill(MacIDEATheme.divider)
                        .frame(height: 1)
                }

                if let subtitle {
                    Text(subtitle)
                        .font(MacIDEATheme.smallFont)
                        .foregroundStyle(MacIDEATheme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            VStack(alignment: .leading, spacing: MacIDEASettingsLayout.sectionBodySpacing) {
                content
            }
        }
        .font(.system(size: 13))
        .foregroundStyle(MacIDEATheme.primaryText)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Unified settings form row enforcing a 164pt leading-aligned label column, 14pt gap,
/// and right-column control container with optional aligned helper caption.
struct MacIDEASettingsFormRow<Content: View>: View {
    private let labelKey: LocalizedStringKey?
    private let verbatimLabel: String?
    private let isMonospacedLabel: Bool
    private let helpText: LocalizedStringKey?
    private let helpColor: Color
    private let content: Content

    init(
        _ label: LocalizedStringKey,
        helpText: LocalizedStringKey? = nil,
        helpColor: Color = MacIDEATheme.secondaryText,
        @ViewBuilder content: () -> Content
    ) {
        self.labelKey = label
        self.verbatimLabel = nil
        self.isMonospacedLabel = false
        self.helpText = helpText
        self.helpColor = helpColor
        self.content = content()
    }

    init(
        verbatimLabel: String,
        isMonospaced: Bool = false,
        helpText: LocalizedStringKey? = nil,
        helpColor: Color = MacIDEATheme.secondaryText,
        @ViewBuilder content: () -> Content
    ) {
        self.labelKey = nil
        self.verbatimLabel = verbatimLabel
        self.isMonospacedLabel = isMonospaced
        self.helpText = helpText
        self.helpColor = helpColor
        self.content = content()
    }

    var body: some View {
        HStack(alignment: .top, spacing: MacIDEASettingsLayout.formColumnGap) {
            labelView
                .frame(
                    minWidth: MacIDEASettingsLayout.formLabelWidth,
                    maxWidth: MacIDEASettingsLayout.formLabelWidth,
                    minHeight: 30,
                    alignment: .leading
                )

            VStack(alignment: .leading, spacing: 4) {
                content
                    .frame(minHeight: 30, alignment: .leading)

                if let helpText {
                    Text(helpText)
                        .font(MacIDEATheme.smallFont)
                        .foregroundStyle(helpColor)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private var labelView: some View {
        if let labelKey {
            Text(labelKey)
                .font(.system(size: 12.5))
                .foregroundStyle(MacIDEATheme.secondaryText)
        } else if let verbatimLabel {
            Text(verbatim: verbatimLabel)
                .font(isMonospacedLabel ? .system(size: 12, design: .monospaced) : .system(size: 12.5))
                .foregroundStyle(MacIDEATheme.secondaryText)
        }
    }
}

struct MacIDEASettingsSearchField: View {
    private let placeholder: LocalizedStringKey
    @Binding private var text: String
    private let onTextChanged: ((String) -> Void)?

    init(
        _ placeholder: LocalizedStringKey,
        text: Binding<String>,
        onTextChanged: ((String) -> Void)? = nil
    ) {
        self.placeholder = placeholder
        _text = text
        self.onTextChanged = onTextChanged
    }

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(MacIDEATheme.tertiaryText)

            TextField(placeholder, text: $text)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))

            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(MacIDEATheme.tertiaryText)
                }
                .buttonStyle(.plain)
                .macideaPointer()
                .help("Clear search")
            }
        }
        .padding(.horizontal, 9)
        .frame(height: 28)
        .macideaRoundedControlBackground(MacIDEATheme.inputBackground)
        .overlay {
            RoundedRectangle(cornerRadius: MacIDEATheme.Metrics.controlCornerRadius)
                .stroke(MacIDEATheme.inputBorder, lineWidth: 1)
        }
        .onChange(of: text) { value in
            onTextChanged?(value)
        }
    }
}

struct MacIDEASettingsSelect<Value: Hashable>: View {
    @Environment(\.locale) private var locale
    @ObservedObject private var localizationCenter = MacIDEALocalizationCenter.shared
    @Binding private var selection: Value
    private let options: [Value]
    private let width: CGFloat
    private let accessibilityLabel: String
    private let title: (Value) -> String
    private let isAvailable: (Value) -> Bool
    private let onUnavailableSelection: ((Value) -> Void)?

    init(
        selection: Binding<Value>,
        options: [Value],
        width: CGFloat,
        accessibilityLabel: String,
        title: @escaping (Value) -> String,
        isAvailable: @escaping (Value) -> Bool = { _ in true },
        onUnavailableSelection: ((Value) -> Void)? = nil
    ) {
        _selection = selection
        self.options = options
        self.width = width
        self.accessibilityLabel = accessibilityLabel
        self.title = title
        self.isAvailable = isAvailable
        self.onUnavailableSelection = onUnavailableSelection
    }

    var body: some View {
        let _ = localizationCenter.revision
        let _ = locale.identifier
        return Menu {
            ForEach(options, id: \.self) { option in
                Button {
                    if isAvailable(option) { selection = option }
                    else { onUnavailableSelection?(option) }
                } label: {
                    HStack {
                        Text(verbatim: localizedTitle(option))
                            .foregroundStyle(isAvailable(option) ? MacIDEATheme.primaryText : MacIDEATheme.tertiaryText)
                        if selection == option { Image(systemName: "checkmark") }
                    }
                }
            }
        } label: {
            Text(verbatim: localizedTitle(selection))
                .lineLimit(1)
        }
        .font(.system(size: 13))
        .foregroundStyle(isAvailable(selection) ? MacIDEATheme.primaryText : MacIDEATheme.tertiaryText)
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        // AppKit extracts the native menu label. Size and chrome must wrap
        // the menu itself instead of being discarded inside that label.
        .padding(.leading, 9)
        .padding(.trailing, 22)
        .frame(width: width, height: 30, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: MacIDEATheme.Metrics.controlCornerRadius)
                .fill(MacIDEATheme.settingsControlBackground)
        )
        .overlay(alignment: .trailing) {
            Image(systemName: "chevron.down")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(MacIDEATheme.secondaryText)
                .padding(.trailing, 9)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .overlay {
            RoundedRectangle(cornerRadius: MacIDEATheme.Metrics.controlCornerRadius)
                .stroke(MacIDEATheme.inputBorder, lineWidth: 1)
                .allowsHitTesting(false)
        }
        .contentShape(Rectangle())
        .macideaPointer()
        .accessibilityLabel(Text(LocalizedStringKey(accessibilityLabel)))
    }

    private func localizedTitle(_ option: Value) -> String {
        // Resolve against MacIDEALocalizationRuntime first so declarative
        // language packs (e.g., zh-Hans) render inside native AppKit menus.
        Self.resolveLocalizedTitle(title(option))
    }

    nonisolated static func resolveLocalizedTitle(
        _ key: String,
        runtime: MacIDEALocalizationRuntime = .shared
    ) -> String {
        MacIDEASettingsLocalization.localizedString(key, runtime: runtime)
    }
}

struct MacIDEASettingsSegmentedControl<Value: Hashable>: View {
    @Binding private var selection: Value
    private let options: [Value]
    private let width: CGFloat?
    private let title: (Value) -> String

    init(
        selection: Binding<Value>,
        options: [Value],
        width: CGFloat? = nil,
        title: @escaping (Value) -> String
    ) {
        _selection = selection
        self.options = options
        self.width = width
        self.title = title
    }

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.self) { option in
                Button {
                    selection = option
                } label: {
                    Text(LocalizedStringKey(title(option)))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(selection == option ? Color.white : MacIDEATheme.secondaryText)
                        .lineLimit(1)
                        .padding(.horizontal, width == nil ? 12 : 4)
                        .frame(maxWidth: width == nil ? nil : .infinity, minHeight: 26)
                        .contentShape(Rectangle())
                        .macideaRowHover(
                            isActive: selection == option,
                            cornerRadius: MacIDEATheme.Metrics.cornerRadius,
                            activeBackground: MacIDEATheme.settingsSelection
                        )
                }
                .buttonStyle(MacIDEATreeRowButtonStyle())
                .macideaPointer()
            }
        }
        .padding(2)
        .frame(width: width, height: 30)
        .background(
            RoundedRectangle(cornerRadius: MacIDEATheme.Metrics.controlCornerRadius)
                .fill(MacIDEATheme.settingsControlBackground)
        )
        .overlay {
            RoundedRectangle(cornerRadius: MacIDEATheme.Metrics.controlCornerRadius)
                .stroke(MacIDEATheme.inputBorder, lineWidth: 1)
        }
    }
}

struct MacIDEASettingsCheckbox: View {
    @Binding var isOn: Bool
    private let title: LocalizedStringKey?
    private let accessibilityLabel: LocalizedStringKey

    init(isOn: Binding<Bool>, title: LocalizedStringKey) {
        _isOn = isOn
        self.title = title
        accessibilityLabel = title
    }

    init(isOn: Binding<Bool>, accessibilityLabel: LocalizedStringKey) {
        _isOn = isOn
        title = nil
        self.accessibilityLabel = accessibilityLabel
    }

    var body: some View {
        Button {
            isOn.toggle()
        } label: {
            HStack(alignment: .top, spacing: 8) {
                ZStack {
                    RoundedRectangle(cornerRadius: 4)
                        .fill(isOn ? MacIDEATheme.accent : MacIDEATheme.inputBackground)
                    RoundedRectangle(cornerRadius: 4)
                        .stroke(isOn ? MacIDEATheme.accent : MacIDEATheme.inputBorder, lineWidth: 1)
                    Image(systemName: "checkmark")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(Color.white)
                        .opacity(isOn ? 1 : 0)
                }
                .frame(width: 16, height: 16)
                .padding(.top, 1)

                if let title {
                    Text(title)
                        .font(.system(size: 12.5))
                        .foregroundStyle(MacIDEATheme.primaryText)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(MacIDEATreeRowButtonStyle())
        .macideaPointer()
        .accessibilityLabel(Text(accessibilityLabel))
    }
}

struct MacIDEASettingsStepper<Value>: View where Value: Strideable & Comparable, Value.Stride: SignedNumeric & Comparable {
    @Binding private var value: Value
    private let range: ClosedRange<Value>
    private let step: Value.Stride
    private let width: CGFloat
    private let accessibilityLabel: LocalizedStringKey
    private let title: (Value) -> String

    init(
        value: Binding<Value>,
        in range: ClosedRange<Value>,
        step: Value.Stride,
        width: CGFloat,
        accessibilityLabel: LocalizedStringKey,
        title: @escaping (Value) -> String
    ) {
        _value = value
        self.range = range
        self.step = step
        self.width = width
        self.accessibilityLabel = accessibilityLabel
        self.title = title
    }

    var body: some View {
        HStack(spacing: 0) {
            Text(title(value))
                .font(.system(size: 12.5))
                .foregroundStyle(MacIDEATheme.primaryText)
                .monospacedDigit()
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.horizontal, 8)

            Rectangle()
                .fill(MacIDEATheme.inputBorder)
                .frame(width: 1, height: 20)

            stepButton(systemImage: "minus", isDisabled: value <= range.lowerBound) {
                value = max(range.lowerBound, value.advanced(by: -step))
            }

            stepButton(systemImage: "plus", isDisabled: value >= range.upperBound) {
                value = min(range.upperBound, value.advanced(by: step))
            }
        }
        .frame(width: width, height: 30)
        .background(
            RoundedRectangle(cornerRadius: MacIDEATheme.Metrics.controlCornerRadius)
                .fill(MacIDEATheme.inputBackground)
        )
        .overlay {
            RoundedRectangle(cornerRadius: MacIDEATheme.Metrics.controlCornerRadius)
                .stroke(MacIDEATheme.inputBorder, lineWidth: 1)
        }
        .clipShape(RoundedRectangle(cornerRadius: MacIDEATheme.Metrics.controlCornerRadius))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(accessibilityLabel))
    }

    private func stepButton(
        systemImage: String,
        isDisabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(isDisabled ? MacIDEATheme.tertiaryText : MacIDEATheme.secondaryText)
                .frame(width: 26, height: 28)
                .contentShape(Rectangle())
                .macideaRowHover(cornerRadius: 0)
        }
        .buttonStyle(MacIDEATreeRowButtonStyle())
        .disabled(isDisabled)
        .macideaPointer()
    }
}

private struct MacIDEASettingsTextFieldModifier: ViewModifier {
    @Environment(\.isEnabled) private var isEnabled

    func body(content: Content) -> some View {
        content
            .textFieldStyle(.plain)
            .font(.system(size: 12.5))
            .padding(.horizontal, 9)
            .frame(height: 30)
            .macideaRoundedControlBackground(MacIDEATheme.inputBackground)
            .overlay {
                RoundedRectangle(cornerRadius: MacIDEATheme.Metrics.controlCornerRadius)
                    .stroke(MacIDEATheme.inputBorder, lineWidth: 1)
            }
            .opacity(isEnabled ? 1 : 0.55)
    }
}

extension View {
    func macideaSettingsTextField() -> some View {
        modifier(MacIDEASettingsTextFieldModifier())
    }
}
