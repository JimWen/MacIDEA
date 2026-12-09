import AppKit
import SwiftUI

enum MacIDEATheme {
    private struct RGBA {
        let red: CGFloat
        let green: CGFloat
        let blue: CGFloat
        let alpha: CGFloat

        init(_ hex: UInt32, alpha: CGFloat = 1) {
            red = CGFloat((hex >> 16) & 0xff) / 255
            green = CGFloat((hex >> 8) & 0xff) / 255
            blue = CGFloat(hex & 0xff) / 255
            self.alpha = alpha
        }

        func withAlpha(_ alpha: CGFloat) -> RGBA {
            RGBA(red: red, green: green, blue: blue, alpha: alpha)
        }

        func mixed(with other: RGBA, amount: CGFloat) -> RGBA {
            let amount = min(max(amount, 0), 1)
            return RGBA(
                red: red + (other.red - red) * amount,
                green: green + (other.green - green) * amount,
                blue: blue + (other.blue - blue) * amount,
                alpha: alpha + (other.alpha - alpha) * amount
            )
        }

        init(red: CGFloat, green: CGFloat, blue: CGFloat, alpha: CGFloat) {
            self.red = red
            self.green = green
            self.blue = blue
            self.alpha = alpha
        }

        var nsColor: NSColor {
            NSColor(srgbRed: red, green: green, blue: blue, alpha: alpha)
        }
    }

    private struct Palette {
        let window: RGBA
        let titlebar: RGBA
        let toolHeader: RGBA
        let toolHeaderInactive: RGBA
        let sidebar: RGBA
        let editor: RGBA
        let raised: RGBA
        let notification: RGBA
        let selection: RGBA
        let subtleSelection: RGBA
        let hoverBackground: RGBA
        let pressedBackground: RGBA
        let activeTabBackground: RGBA
        let tabUnderline: RGBA
        let diffInformationBackground: RGBA
        let diffInformationText: RGBA
        let divider: RGBA
        let panelBorder: RGBA
        let inputBackground: RGBA
        let inputBorder: RGBA
        let inputFocusBorder: RGBA
        let popupBackground: RGBA
        let popupShadow: RGBA
        let badgeBackground: RGBA
        let primaryText: RGBA
        let secondaryText: RGBA
        let tertiaryText: RGBA
        let toolWindowText: RGBA
        let toolWindowSelectedText: RGBA
        let accent: RGBA
        let runAction: RGBA
        let success: RGBA
        let warning: RGBA
        let error: RGBA
        let skill: RGBA
        let link: RGBA
        let guide: RGBA
        let activeGuide: RGBA

        static func make(theme: AppColorTheme, isDark: Bool) -> Palette {
            let surface: RGBA
            let ink: RGBA
            let accent: RGBA
            let diffAdded: RGBA
            let diffRemoved: RGBA
            let skill: RGBA
            let contrast: CGFloat

            switch (theme, isDark) {
            case (.macidea, _):
                return macidea(isDark: isDark)
            case (.islandsDark, true), (.islandsLight, true):
                return islandsDark()
            case (.islandsDark, false), (.islandsLight, false):
                return islandsLight()
            case (.darcula, true), (.intellijLight, true):
                return darcula()
            case (.darcula, false), (.intellijLight, false):
                return intellijLight()
            case (.highContrast, _):
                return highContrast()
            case (.codex, true):
                surface = RGBA(0x111111)
                ink = RGBA(0xfcfcfc)
                accent = RGBA(0x0169cc)
                diffAdded = RGBA(0x00a240)
                diffRemoved = RGBA(0xe02e2a)
                skill = RGBA(0xb06dff)
                contrast = 0.60
            case (.codex, false):
                surface = RGBA(0xffffff)
                ink = RGBA(0x0d0d0d)
                accent = RGBA(0x0169cc)
                diffAdded = RGBA(0x00a240)
                diffRemoved = RGBA(0xe02e2a)
                skill = RGBA(0x751ed9)
                contrast = 0.45
            case (.linear, true):
                surface = RGBA(0x0f0f11)
                ink = RGBA(0xe3e4e6)
                accent = RGBA(0x606acc)
                diffAdded = RGBA(0x69c967)
                diffRemoved = RGBA(0xff7e78)
                skill = RGBA(0xc2a1ff)
                contrast = 0.60
            case (.linear, false):
                surface = RGBA(0xfcfcfd)
                ink = RGBA(0x1b1b1b)
                accent = RGBA(0x5e6ad2)
                diffAdded = RGBA(0x52a450)
                diffRemoved = RGBA(0xc94446)
                skill = RGBA(0x8160d8)
                contrast = 0.45
            }

            let strongChromeAmount = (isDark ? 0.075 : 0.055) * (contrast / 0.45)
            let subtleAccent = surface.mixed(with: accent, amount: isDark ? 0.20 : 0.11)

            return Palette(
                window: surface,
                titlebar: surface.mixed(with: ink, amount: strongChromeAmount),
                toolHeader: surface,
                toolHeaderInactive: surface,
                sidebar: surface,
                editor: surface,
                raised: surface.mixed(with: ink, amount: isDark ? 0.085 : 0.018),
                notification: surface.mixed(with: ink, amount: isDark ? 0.085 : 0.018),
                selection: accent,
                subtleSelection: subtleAccent,
                hoverBackground: ink.withAlpha(isDark ? 0.065 : 0.055),
                pressedBackground: ink.withAlpha(isDark ? 0.11 : 0.095),
                activeTabBackground: surface.mixed(with: ink, amount: isDark ? 0.075 : 0.012),
                tabUnderline: accent,
                diffInformationBackground: surface.mixed(with: accent, amount: isDark ? 0.18 : 0.10),
                diffInformationText: accent,
                divider: ink.withAlpha(isDark ? 0.10 : 0.12),
                panelBorder: ink.withAlpha(isDark ? 0.16 : 0.16),
                inputBackground: isDark
                    ? surface.mixed(with: RGBA(0x000000), amount: 0.15)
                    : surface,
                inputBorder: ink.withAlpha(isDark ? 0.15 : 0.18),
                inputFocusBorder: accent.withAlpha(0.90),
                popupBackground: surface.mixed(with: ink, amount: isDark ? 0.065 : 0.008),
                popupShadow: RGBA(0x000000, alpha: isDark ? 0.55 : 0.20),
                badgeBackground: ink.withAlpha(isDark ? 0.12 : 0.08),
                primaryText: ink,
                secondaryText: ink.withAlpha(isDark ? 0.62 : 0.60),
                tertiaryText: ink.withAlpha(isDark ? 0.43 : 0.42),
                toolWindowText: ink,
                toolWindowSelectedText: RGBA(0xffffff),
                accent: accent,
                runAction: isDark ? RGBA(0x59a869) : RGBA(0x2e7d32),
                success: diffAdded,
                warning: isDark ? RGBA(0xe6a23c) : RGBA(0xa96500),
                error: diffRemoved,
                skill: skill,
                link: accent,
                guide: ink.withAlpha(isDark ? 0.10 : 0.11),
                activeGuide: ink.withAlpha(isDark ? 0.26 : 0.27)
            )
        }

        private static func macidea(isDark: Bool) -> Palette {
            typealias Components = (CGFloat, CGFloat, CGFloat, CGFloat)
            func adaptive(light: Components, dark: Components) -> RGBA {
                let value = isDark ? dark : light
                return RGBA(red: value.0, green: value.1, blue: value.2, alpha: value.3)
            }

            return Palette(
                window: adaptive(light: (0.933, 0.945, 0.961, 1), dark: (0.157, 0.161, 0.173, 1)),
                titlebar: adaptive(light: (0.910, 0.922, 0.937, 1), dark: (0.157, 0.161, 0.173, 1)),
                toolHeader: adaptive(light: (0.984, 0.984, 0.988, 1), dark: (0.110, 0.114, 0.122, 1)),
                toolHeaderInactive: adaptive(light: (0.969, 0.973, 0.980, 1), dark: (0.110, 0.114, 0.122, 1)),
                sidebar: adaptive(light: (1, 1, 1, 1), dark: (0.110, 0.114, 0.122, 1)),
                editor: adaptive(light: (1, 1, 1, 1), dark: (0.110, 0.114, 0.122, 1)),
                raised: adaptive(light: (0.969, 0.973, 0.980, 1), dark: (0.165, 0.175, 0.190, 1)),
                notification: adaptive(light: (1, 1, 1, 1), dark: (51.0 / 255.0, 54.0 / 255.0, 59.0 / 255.0, 1)),
                selection: adaptive(light: (0.208, 0.455, 0.941, 1), dark: (0.208, 0.455, 0.941, 1)),
                subtleSelection: adaptive(light: (0.914, 0.922, 0.937, 1), dark: (0.205, 0.218, 0.238, 1)),
                hoverBackground: adaptive(light: (0.949, 0.953, 0.961, 1), dark: (1, 1, 1, 0.055)),
                pressedBackground: adaptive(light: (0.882, 0.890, 0.906, 1), dark: (1, 1, 1, 0.095)),
                activeTabBackground: adaptive(light: (1, 1, 1, 1), dark: (0.110, 0.114, 0.122, 1)),
                tabUnderline: adaptive(light: (0.208, 0.455, 0.941, 1), dark: (0.31, 0.58, 0.98, 1)),
                diffInformationBackground: adaptive(light: (0.910, 0.949, 1, 1), dark: (0.13, 0.20, 0.30, 1)),
                diffInformationText: adaptive(light: (0.141, 0.357, 0.620, 1), dark: (0.50, 0.72, 0.98, 1)),
                divider: adaptive(light: (0.847, 0.855, 0.875, 1), dark: (0.180, 0.188, 0.212, 1)),
                panelBorder: adaptive(light: (0.788, 0.800, 0.824, 1), dark: (0.263, 0.271, 0.290, 1)),
                inputBackground: adaptive(light: (1, 1, 1, 1), dark: (0.065, 0.070, 0.078, 1)),
                inputBorder: adaptive(light: (0.788, 0.800, 0.824, 1), dark: (1, 1, 1, 0.12)),
                inputFocusBorder: adaptive(light: (0.208, 0.455, 0.941, 0.90), dark: (0.31, 0.58, 0.98, 0.85)),
                popupBackground: adaptive(light: (1, 1, 1, 1), dark: (0.157, 0.161, 0.173, 1)),
                popupShadow: adaptive(light: (0, 0, 0, 0.16), dark: (0, 0, 0, 0.55)),
                badgeBackground: adaptive(light: (0.910, 0.918, 0.929, 1), dark: (1, 1, 1, 0.10)),
                primaryText: adaptive(light: (0.122, 0.137, 0.161, 1), dark: (0.875, 0.882, 0.898, 1)),
                secondaryText: adaptive(light: (0.373, 0.396, 0.439, 1), dark: (1, 1, 1, 0.50)),
                tertiaryText: adaptive(light: (0.506, 0.533, 0.580, 1), dark: (1, 1, 1, 0.34)),
                toolWindowText: adaptive(light: (0.255, 0.275, 0.314, 1), dark: (0.875, 0.882, 0.898, 1)),
                toolWindowSelectedText: adaptive(light: (1, 1, 1, 1), dark: (1, 1, 1, 1)),
                accent: adaptive(light: (0.208, 0.455, 0.941, 1), dark: (0.31, 0.58, 0.98, 1)),
                runAction: adaptive(light: (0.180, 0.490, 0.196, 1), dark: (0.349, 0.659, 0.412, 1)),
                success: adaptive(light: (0.105, 0.545, 0.235, 1), dark: (0.28, 0.72, 0.39, 1)),
                warning: adaptive(light: (0.690, 0.410, 0.035, 1), dark: (0.91, 0.63, 0.20, 1)),
                error: adaptive(light: (0.780, 0.175, 0.175, 1), dark: (0.92, 0.33, 0.33, 1)),
                skill: adaptive(light: (0.55, 0.18, 0.64, 1), dark: (0.80, 0.48, 0.77, 1)),
                link: adaptive(light: (0.102, 0.361, 0.722, 1), dark: (0.42, 0.68, 1.00, 1)),
                guide: adaptive(light: (0.902, 0.910, 0.922, 1), dark: (1, 1, 1, 0.085)),
                activeGuide: adaptive(light: (0.682, 0.706, 0.745, 1), dark: (1, 1, 1, 0.24))
            )
        }

        private static func islandsDark() -> Palette {
            let island = RGBA(0x191a1c)
            let frame = RGBA(0x26282c)
            let ink = RGBA(0xdfe1e5)
            let accent = RGBA(0x3574f0)
            return Palette(
                window: frame,
                titlebar: frame,
                toolHeader: island,
                toolHeaderInactive: island,
                sidebar: island,
                editor: island,
                raised: RGBA(0x2b2d30),
                notification: RGBA(0x2b2d30),
                selection: RGBA(0x2e436e),
                subtleSelection: RGBA(0x25324d),
                hoverBackground: RGBA(0xffffff, alpha: 0.06),
                pressedBackground: RGBA(0xffffff, alpha: 0.10),
                activeTabBackground: island,
                tabUnderline: accent,
                diffInformationBackground: RGBA(0x22334d),
                diffInformationText: RGBA(0x6ea8fe),
                divider: RGBA(0x2e3138),
                panelBorder: RGBA(0x393b40),
                inputBackground: RGBA(0x1e1f22),
                inputBorder: RGBA(0x43454a),
                inputFocusBorder: accent,
                popupBackground: RGBA(0x2b2d30),
                popupShadow: RGBA(0x000000, alpha: 0.60),
                badgeBackground: RGBA(0x393b40),
                primaryText: ink,
                secondaryText: RGBA(0x9da0a8),
                tertiaryText: RGBA(0x6f737a),
                toolWindowText: ink,
                toolWindowSelectedText: RGBA(0xffffff),
                accent: accent,
                runAction: RGBA(0x57965c),
                success: RGBA(0x6aab73),
                warning: RGBA(0xf2c55c),
                error: RGBA(0xf75464),
                skill: RGBA(0xc77dbb),
                link: RGBA(0x548af7),
                guide: RGBA(0x2b2d30),
                activeGuide: RGBA(0x4e5157)
            )
        }

        private static func islandsLight() -> Palette {
            let island = RGBA(0xffffff)
            let frame = RGBA(0xebecf0)
            let ink = RGBA(0x080808)
            let accent = RGBA(0x3574f0)
            return Palette(
                window: frame,
                titlebar: frame,
                toolHeader: island,
                toolHeaderInactive: island,
                sidebar: island,
                editor: island,
                raised: RGBA(0xf7f8fa),
                notification: RGBA(0xffffff),
                selection: accent,
                subtleSelection: RGBA(0xd4e2ff),
                hoverBackground: RGBA(0x000000, alpha: 0.05),
                pressedBackground: RGBA(0x000000, alpha: 0.09),
                activeTabBackground: island,
                tabUnderline: accent,
                diffInformationBackground: RGBA(0xe8f1ff),
                diffInformationText: RGBA(0x1c59b5),
                divider: RGBA(0xdfe1e5),
                panelBorder: RGBA(0xd3d5db),
                inputBackground: RGBA(0xffffff),
                inputBorder: RGBA(0xc9ccd6),
                inputFocusBorder: accent,
                popupBackground: RGBA(0xffffff),
                popupShadow: RGBA(0x000000, alpha: 0.16),
                badgeBackground: RGBA(0xebecf0),
                primaryText: ink,
                secondaryText: RGBA(0x6c707e),
                tertiaryText: RGBA(0x8c909e),
                toolWindowText: RGBA(0x27282e),
                toolWindowSelectedText: RGBA(0xffffff),
                accent: accent,
                runAction: RGBA(0x208a3c),
                success: RGBA(0x208a3c),
                warning: RGBA(0xa96500),
                error: RGBA(0xd6333f),
                skill: RGBA(0x871094),
                link: RGBA(0x006dcc),
                guide: RGBA(0xebecf0),
                activeGuide: RGBA(0xb4b8bf)
            )
        }

        private static func darcula() -> Palette {
            let canvas = RGBA(0x2b2b2b)
            let frame = RGBA(0x3c3f41)
            let ink = RGBA(0xbbbbbb)
            let accent = RGBA(0x4a88c7)
            return Palette(
                window: frame,
                titlebar: frame,
                toolHeader: canvas,
                toolHeaderInactive: canvas,
                sidebar: canvas,
                editor: canvas,
                raised: RGBA(0x3c3f41),
                notification: RGBA(0x3c3f41),
                selection: RGBA(0x2f65ca),
                subtleSelection: RGBA(0x214283),
                hoverBackground: RGBA(0xffffff, alpha: 0.06),
                pressedBackground: RGBA(0xffffff, alpha: 0.11),
                activeTabBackground: RGBA(0x4e5254),
                tabUnderline: accent,
                diffInformationBackground: RGBA(0x293b52),
                diffInformationText: RGBA(0x6897bb),
                divider: RGBA(0x323232),
                panelBorder: RGBA(0x515151),
                inputBackground: RGBA(0x45494a),
                inputBorder: RGBA(0x646464),
                inputFocusBorder: accent,
                popupBackground: RGBA(0x3c3f41),
                popupShadow: RGBA(0x000000, alpha: 0.58),
                badgeBackground: RGBA(0x4e5254),
                primaryText: ink,
                secondaryText: RGBA(0x8c8c8c),
                tertiaryText: RGBA(0x6d6d6d),
                toolWindowText: ink,
                toolWindowSelectedText: RGBA(0xffffff),
                accent: accent,
                runAction: RGBA(0x499c54),
                success: RGBA(0x6a8759),
                warning: RGBA(0xbbb529),
                error: RGBA(0xff6b68),
                skill: RGBA(0x9876aa),
                link: RGBA(0x589df6),
                guide: RGBA(0x373737),
                activeGuide: RGBA(0x555555)
            )
        }

        private static func intellijLight() -> Palette {
            let canvas = RGBA(0xffffff)
            let frame = RGBA(0xf2f2f2)
            let ink = RGBA(0x000000)
            let accent = RGBA(0x3574f0)
            return Palette(
                window: frame,
                titlebar: frame,
                toolHeader: canvas,
                toolHeaderInactive: canvas,
                sidebar: canvas,
                editor: canvas,
                raised: RGBA(0xf7f8fa),
                notification: RGBA(0xffffff),
                selection: RGBA(0x2675bf),
                subtleSelection: RGBA(0xd4e2ff),
                hoverBackground: RGBA(0x000000, alpha: 0.05),
                pressedBackground: RGBA(0x000000, alpha: 0.09),
                activeTabBackground: canvas,
                tabUnderline: accent,
                diffInformationBackground: RGBA(0xe6f0ff),
                diffInformationText: RGBA(0x1658b3),
                divider: RGBA(0xd1d1d1),
                panelBorder: RGBA(0xc4c4c4),
                inputBackground: RGBA(0xffffff),
                inputBorder: RGBA(0xc4c4c4),
                inputFocusBorder: accent,
                popupBackground: RGBA(0xffffff),
                popupShadow: RGBA(0x000000, alpha: 0.16),
                badgeBackground: RGBA(0xe6e6e6),
                primaryText: ink,
                secondaryText: RGBA(0x6e6e6e),
                tertiaryText: RGBA(0x8c8c8c),
                toolWindowText: RGBA(0x1f1f1f),
                toolWindowSelectedText: RGBA(0xffffff),
                accent: accent,
                runAction: RGBA(0x2e7d32),
                success: RGBA(0x067d17),
                warning: RGBA(0xa96500),
                error: RGBA(0xc81e1e),
                skill: RGBA(0x660e7a),
                link: RGBA(0x006dcc),
                guide: RGBA(0xe6e6e6),
                activeGuide: RGBA(0xb8b8b8)
            )
        }

        private static func highContrast() -> Palette {
            let black = RGBA(0x000000)
            let white = RGBA(0xffffff)
            let accent = RGBA(0x1aebff)
            return Palette(
                window: black,
                titlebar: black,
                toolHeader: black,
                toolHeaderInactive: black,
                sidebar: black,
                editor: black,
                raised: RGBA(0x141414),
                notification: RGBA(0x141414),
                selection: RGBA(0x1b5e8a),
                subtleSelection: RGBA(0x163d5c),
                hoverBackground: RGBA(0xffffff, alpha: 0.14),
                pressedBackground: RGBA(0xffffff, alpha: 0.22),
                activeTabBackground: RGBA(0x1a1a1a),
                tabUnderline: accent,
                diffInformationBackground: RGBA(0x163d5c),
                diffInformationText: accent,
                divider: RGBA(0x666666),
                panelBorder: RGBA(0x999999),
                inputBackground: black,
                inputBorder: RGBA(0xb3b3b3),
                inputFocusBorder: accent,
                popupBackground: RGBA(0x0d0d0d),
                popupShadow: RGBA(0x000000, alpha: 0.85),
                badgeBackground: RGBA(0x262626),
                primaryText: white,
                secondaryText: RGBA(0xd0d0d0),
                tertiaryText: RGBA(0xa6a6a6),
                toolWindowText: white,
                toolWindowSelectedText: white,
                accent: accent,
                runAction: RGBA(0x54b33e),
                success: RGBA(0x54b33e),
                warning: RGBA(0xffd566),
                error: RGBA(0xff6b6b),
                skill: RGBA(0xff96ff),
                link: accent,
                guide: RGBA(0x4d4d4d),
                activeGuide: RGBA(0x999999)
            )
        }
    }

    static var activeTheme: AppColorTheme { AppThemeRuntime.shared.activeTheme }

    static func resolvedUITheme(isDark: Bool) -> AppColorTheme {
        AppThemeRuntime.shared.resolvedUITheme(isDark: isDark)
    }

    static func usesIslandsChrome(isDark: Bool) -> Bool {
        resolvedUITheme(isDark: isDark).usesIslandsChrome
    }

    enum ResolvedColorToken {
        case window
        case titlebar
        case editor
        case sidebar
        case toolHeader
        case raised
        case selection
        case subtleSelection
        case popupBackground
        case panelBorder
        case primaryText
        case secondaryText
        case tertiaryText
        case accent
        case success
        case warning
        case error
        case skill
        case link
        case guide
        case activeGuide
        case divider
    }

    static func nsColor(
        _ token: ResolvedColorToken,
        theme: AppColorTheme? = nil,
        isDark: Bool
    ) -> NSColor {
        let resolvedTheme = theme ?? AppThemeRuntime.shared.resolvedUITheme(isDark: isDark)
        let palette = Palette.make(theme: resolvedTheme, isDark: isDark)
        return switch token {
        case .window: palette.window.nsColor
        case .titlebar: palette.titlebar.nsColor
        case .editor: palette.editor.nsColor
        case .sidebar: palette.sidebar.nsColor
        case .toolHeader: palette.toolHeader.nsColor
        case .raised: palette.raised.nsColor
        case .selection: palette.selection.nsColor
        case .subtleSelection: palette.subtleSelection.nsColor
        case .popupBackground: palette.popupBackground.nsColor
        case .panelBorder: palette.panelBorder.nsColor
        case .primaryText: palette.primaryText.nsColor
        case .secondaryText: palette.secondaryText.nsColor
        case .tertiaryText: palette.tertiaryText.nsColor
        case .accent: palette.accent.nsColor
        case .success: palette.success.nsColor
        case .warning: palette.warning.nsColor
        case .error: palette.error.nsColor
        case .skill: palette.skill.nsColor
        case .link: palette.link.nsColor
        case .guide: palette.guide.nsColor
        case .activeGuide: palette.activeGuide.nsColor
        case .divider: palette.divider.nsColor
        }
    }

    // MARK: - 背景层次
    static var window: Color { adaptive(\.window) }
    static var titlebar: Color { adaptive(\.titlebar) }
    static var settingsSurface: Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            settingsSurfaceNSColor(for: appearance)
        })
    }
    static func settingsSurfaceNSColor(for appearance: NSAppearance) -> NSColor {
        let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        return Palette.make(theme: resolvedUITheme(isDark: isDark), isDark: isDark).titlebar.nsColor
    }
    static var settingsPrimaryAction: Color { adaptive(\.accent) }
    /// Saturated theme-adaptive selection surface that preserves white foreground contrast.
    static var settingsSelection: Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            let palette = Palette.make(theme: resolvedUITheme(isDark: isDark), isDark: isDark)
            if isDark {
                return palette.accent.mixed(with: RGBA(0x000000), amount: 0.42).nsColor
            }
            return palette.selection.nsColor
        })
    }
    static var settingsControlBackground: Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            let palette = Palette.make(theme: resolvedUITheme(isDark: isDark), isDark: isDark)
            return isDark ? palette.raised.nsColor : palette.inputBackground.nsColor
        })
    }
    static var toolHeader: Color { adaptive(\.toolHeader) }
    /// Git's trees and history form one tool surface, adapting cleanly to the active UI theme.
    static var gitToolBackground: Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            let theme = resolvedUITheme(isDark: isDark)
            let palette = Palette.make(theme: theme, isDark: isDark)
            return theme.usesIslandsChrome ? palette.sidebar.nsColor : palette.raised.nsColor
        })
    }
    static var gitSelection: Color { adaptive(\.subtleSelection) }
    static var toolHeaderInactive: Color { adaptive(\.toolHeaderInactive) }
    static var sidebar: Color { adaptive(\.sidebar) }
    static var editor: Color { adaptive(\.editor) }
    static var raised: Color { adaptive(\.raised) }
    static var notificationBackground: Color { adaptive(\.notification) }
    static var contextMenuBackground: Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            let theme = resolvedUITheme(isDark: isDark)
            if theme == .macidea, isDark {
                return NSColor(srgbRed: 38.0 / 255.0, green: 39.0 / 255.0, blue: 44.0 / 255.0, alpha: 1)
            }
            return Palette.make(theme: theme, isDark: isDark).popupBackground.nsColor
        })
    }

    // MARK: - 选中与悬停
    static var selection: Color { adaptive(\.selection) }
    static var subtleSelection: Color { adaptive(\.subtleSelection) }
    static var hoverBackground: Color { adaptive(\.hoverBackground) }
    static var pressedBackground: Color { adaptive(\.pressedBackground) }

    // MARK: - 标签页
    static var activeTabBackground: Color { adaptive(\.activeTabBackground) }
    static let inactiveTabBackground = Color.clear
    static var tabUnderline: Color { adaptive(\.tabUnderline) }
    static var diffInformationBackground: Color { adaptive(\.diffInformationBackground) }
    static var diffInformationText: Color { adaptive(\.diffInformationText) }

    // MARK: - 分隔与边框
    static var divider: Color { adaptive(\.divider) }
    static var panelBorder: Color { adaptive(\.panelBorder) }

    // MARK: - 输入控件
    static var inputBackground: Color { adaptive(\.inputBackground) }
    static var inputBorder: Color { adaptive(\.inputBorder) }
    static var inputFocusBorder: Color { adaptive(\.inputFocusBorder) }

    // MARK: - 浮层
    static var popupBackground: Color { adaptive(\.popupBackground) }
    static var popupShadow: Color { adaptive(\.popupShadow) }
    static var badgeBackground: Color { adaptive(\.badgeBackground) }

    // MARK: - 文本
    static var primaryText: Color { adaptive(\.primaryText) }
    static var secondaryText: Color { adaptive(\.secondaryText) }
    static var tertiaryText: Color { adaptive(\.tertiaryText) }
    static var toolWindowText: Color { adaptive(\.toolWindowText) }
    static var toolWindowSelectedText: Color { adaptive(\.toolWindowSelectedText) }

    // MARK: - 语义色
    static var accent: Color { adaptive(\.accent) }
    static var runAction: Color { adaptive(\.runAction) }
    static var success: Color { adaptive(\.success) }
    static var warning: Color { adaptive(\.warning) }
    static var error: Color { adaptive(\.error) }
    static var skill: Color { adaptive(\.skill) }
    /// Cmd/Ctrl 悬停时标识符转成的“可点击”色。
    static var link: Color { adaptive(\.link) }
    // 语义化别名，便于 AppKit 装饰代码与设计稿 token 同名。
    static var linkColor: Color { link }

    // MARK: - 编辑器缩进竖线
    static var guide: Color { adaptive(\.guide) }
    static var activeGuide: Color { adaptive(\.activeGuide) }
    static var guideColor: Color { guide }
    static var activeGuideColor: Color { activeGuide }

    private static func adaptive(_ keyPath: KeyPath<Palette, RGBA>) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            let palette = Palette.make(theme: resolvedUITheme(isDark: isDark), isDark: isDark)
            return palette[keyPath: keyPath].nsColor
        })
    }

    static var uiFont: Font { uiFont(size: 14) }
    static var smallFont: Font { uiFont(size: 12) }
    static var codeFont: Font { editorSwiftUIFont(size: 13) }
    static var editorLineHeightMultiple: CGFloat {
        CGFloat(AppThemeRuntime.shared.editorLineHeightMultiple)
    }
    static var editorLigaturesEnabled: Bool {
        AppThemeRuntime.shared.editorFontLigatures
    }
    static var editorLigatureAttribute: Int {
        editorLigaturesEnabled ? 1 : 0
    }
    static let editorBaselineLift: CGFloat = 1.5

    static func editorFont(
        size: CGFloat,
        weight: NSFont.Weight = .regular,
        fontNameOverride: String? = nil
    ) -> NSFont {
        let configuredName = (fontNameOverride ?? AppThemeRuntime.shared.editorFontFamily)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let configuredName, !configuredName.isEmpty {
            if let base = NSFont(name: configuredName, size: size) {
                if weight.rawValue >= NSFont.Weight.semibold.rawValue {
                    let bold = NSFontManager.shared.convert(base, toHaveTrait: .boldFontMask)
                    return bold
                }
                return base
            }
        }
        let postScriptName = weight.rawValue >= NSFont.Weight.semibold.rawValue
            ? "JetBrainsMono-Bold"
            : "JetBrainsMono-Regular"
        return NSFont(name: postScriptName, size: size)
            ?? .monospacedSystemFont(ofSize: size, weight: weight)
    }

    static func editorSwiftUIFont(size: CGFloat, fontNameOverride: String? = nil) -> Font {
        let resolved = editorFont(size: size, weight: .regular, fontNameOverride: fontNameOverride)
        return Font(resolved)
    }

    static var editorParagraphStyle: NSParagraphStyle {
        editorParagraphStyle(lineHeightMultiple: editorLineHeightMultiple)
    }

    static func editorParagraphStyle(lineHeightMultiple: CGFloat) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.lineHeightMultiple = lineHeightMultiple
        return style
    }

    static func uiFont(size: CGFloat) -> Font {
        if activeTheme != .macidea, NSFont(name: "Inter", size: size) != nil {
            return Font.custom("Inter", size: size)
        }
        return Font.system(size: size, weight: .regular)
    }

    /// 统一的尺寸与间距刻度，避免各视图各写一套魔法数字。
    /// 支持 Compact Mode 全局密度切换，保持默认（非紧凑）数值完全不变。
    enum Metrics {
        static var isCompact: Bool { AppThemeRuntime.shared.compactModeEnabled }
        static var rowHeight: CGFloat { isCompact ? 20 : 24 }
        static var treeRowHeight: CGFloat { isCompact ? 22 : 27 }
        // IntelliJ IDEA New UI uses contiguous project-tree rows, 4/12 pt
        // tree insets, and an 8 pt selection arc (4 pt corner radius).
        static let projectTreeRowSpacing: CGFloat = 1
        static var projectTreeContentVerticalInset: CGFloat { isCompact ? 2 : 4 }
        static var projectTreeContentHorizontalInset: CGFloat { isCompact ? 8 : 12 }
        static let projectTreeSelectionCornerRadius: CGFloat = 4
        static var treeIconSize: CGFloat { isCompact ? 14 : 16 }
        static var treeFontSize: CGFloat { isCompact ? 12.5 : 13.5 }
        static var tabHeight: CGFloat { isCompact ? 32 : 40 }
        static var tabFontSize: CGFloat { isCompact ? 12 : 13 }
        static var tabIconSize: CGFloat { isCompact ? 14 : 16 }
        static let tabUnderlineHeight: CGFloat = 3
        static let projectTabFontSize: CGFloat = 12
        static var projectTabHeight: CGFloat { isCompact ? 26 : 30 }
        static let toolbarIconSize: CGFloat = 14
        static var toolbarButtonSize: CGFloat { isCompact ? 24 : 28 }
        static var toolbarHeight: CGFloat { isCompact ? 34 : 40 }
        static var topBarControlHeight: CGFloat { isCompact ? 26 : 32 }
        static var railWidth: CGFloat { isCompact ? 34 : 40 }
        static var railButtonSize: CGFloat { isCompact ? 24 : 30 }
        static var railSpacing: CGFloat { isCompact ? 6 : 10 }
        static var railEdgeInset: CGFloat { isCompact ? 3 : 5 }
        static var islandsPaneInset: CGFloat { isCompact ? 4 : 6 }
        static var toolWindowHeaderHeight: CGFloat { isCompact ? 32 : 40 }
        static var statusBarHeight: CGFloat { isCompact ? 24 : 28 }
        static let cornerRadius: CGFloat = 5
        static let contextMenuCornerRadius: CGFloat = 9
        static let popupCornerRadius: CGFloat = 10
        static let popupRowHeight: CGFloat = 28
        static let popupFontSize: CGFloat = 13
        static let popupDetailFontSize: CGFloat = 11
        static let controlCornerRadius: CGFloat = 6
    }

    /// Commit tool-window values shared by the Changes sidebar and editor.
    enum Commit {
        static var toolbarHeight: CGFloat { Metrics.isCompact ? 31 : 37 }
        static let listMinimumHeight: CGFloat = 120
        static let areaMinimumHeight: CGFloat = 124
        static let panelPadding: CGFloat = 10
        static let toolbarFontSize: CGFloat = 12.5
        static let tabItemHorizontalPadding: CGFloat = 7
        static let tabItemVerticalPadding: CGFloat = 6
        static let metadataFontSize: CGFloat = 12
        static let amendFontSize: CGFloat = 12.5
        static let actionIconSize: CGFloat = 14
        static let messageFontSize: CGFloat = 13
        static let editorHorizontalInset: CGFloat = 8
        static let editorVerticalInset: CGFloat = 7
        static let compactButtonHeight: CGFloat = 24
        static let compactButtonPadding: CGFloat = 7
        static let compactButtonFontSize: CGFloat = 11
    }
}

extension View {
    func macideaIconButton() -> some View {
        self
            .buttonStyle(MacIDEAIconButtonStyle())
            .macideaPointer()
    }

    /// Shows the macOS pointing-hand cursor while an interactive control is
    /// hovered. The push/pop pair is balanced even when a view disappears.
    func macideaPointer() -> some View {
        modifier(MacIDEAPointerModifier())
    }

    /// 给行/单元格加统一的悬停高亮，替代各处手写的 onHover + background。
    func macideaRowHover(
        isActive: Bool = false,
        cornerRadius: CGFloat = MacIDEATheme.Metrics.cornerRadius,
        activeBackground: Color = MacIDEATheme.selection,
        hoverBackground: Color = MacIDEATheme.hoverBackground,
        animation: Animation? = nil
    ) -> some View {
        modifier(
            MacIDEARowHoverModifier(
                isActive: isActive,
                cornerRadius: cornerRadius,
                activeBackground: activeBackground,
                hoverBackground: hoverBackground,
                animation: animation
            )
        )
    }
}

struct MacIDEAIconButtonStyle: ButtonStyle {
    @State private var isHovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: MacIDEATheme.Metrics.toolbarIconSize, weight: .regular))
            .foregroundStyle(MacIDEATheme.toolWindowText)
            .frame(width: MacIDEATheme.Metrics.toolbarButtonSize, height: MacIDEATheme.Metrics.toolbarButtonSize)
            .background(
                RoundedRectangle(cornerRadius: MacIDEATheme.Metrics.cornerRadius)
                    .fill(
                        configuration.isPressed
                            ? MacIDEATheme.pressedBackground
                            : (isHovering ? MacIDEATheme.hoverBackground : .clear)
                    )
            )
            .contentShape(Rectangle())
            .onHover { isHovering = $0 }
    }
}

/// Keeps file-tree rows visually stable while they are being activated.
struct MacIDEATreeRowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
    }
}

private struct MacIDEARowHoverModifier: ViewModifier {
    let isActive: Bool
    let cornerRadius: CGFloat
    let activeBackground: Color
    let hoverBackground: Color
    let animation: Animation?
    @State private var isHovering = false

    func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: cornerRadius)
                    .fill(isActive ? activeBackground : (isHovering ? hoverBackground : .clear))
            )
            .contentShape(Rectangle())
            .onHover { isHovering = $0 }
            .animation(animation, value: isHovering)
    }
}

// MARK: - 按钮样式

struct MacIDEAPrimaryButtonStyle: ButtonStyle {
    var backgroundColor = MacIDEATheme.accent
    var restingOpacity = 0.92
    var horizontalPadding: CGFloat = 18
    var height: CGFloat = 30
    var fontSize: CGFloat = 13
    @State private var isHovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: fontSize, weight: .medium))
            .foregroundStyle(.white)
            .padding(.horizontal, horizontalPadding)
            .frame(height: height)
            .background(
                RoundedRectangle(cornerRadius: MacIDEATheme.Metrics.controlCornerRadius)
                    .fill(backgroundColor.opacity(configuration.isPressed ? 0.78 : (isHovering ? 1 : restingOpacity)))
            )
            .contentShape(Rectangle())
            .onHover { isHovering = $0 }
            .macideaPointer()
    }
}

struct MacIDEASecondaryButtonStyle: ButtonStyle {
    var horizontalPadding: CGFloat = 18
    var height: CGFloat = 30
    var fontSize: CGFloat = 13
    @State private var isHovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: fontSize, weight: .medium))
            .foregroundStyle(MacIDEATheme.primaryText)
            .padding(.horizontal, horizontalPadding)
            .frame(height: height)
            .background(
                RoundedRectangle(cornerRadius: MacIDEATheme.Metrics.controlCornerRadius)
                    .fill(configuration.isPressed ? MacIDEATheme.subtleSelection : (isHovering ? MacIDEATheme.raised : MacIDEATheme.raised.opacity(0.72)))
            )
            .overlay {
                RoundedRectangle(cornerRadius: MacIDEATheme.Metrics.controlCornerRadius)
                    .stroke(MacIDEATheme.panelBorder, lineWidth: 1)
            }
            .contentShape(Rectangle())
            .onHover { isHovering = $0 }
            .macideaPointer()
    }
}

private struct MacIDEAPointerModifier: ViewModifier {
    @Environment(\.isEnabled) private var isEnabled
    @State private var cursor = MacIDEAPointerCursor()

    func body(content: Content) -> some View {
        content
            .onHover { isInside in
                cursor.isHovered = isInside
                cursor.update(isPointing: isInside && isEnabled)
            }
            .onChange(of: isEnabled) { _ in
                cursor.update(isPointing: cursor.isHovered && isEnabled)
            }
            .onDisappear {
                cursor.isHovered = false
                cursor.update(isPointing: false)
            }
    }
}

/// Hover tracking lives in a reference box rather than `@State` because nothing
/// in the view body depends on it. Storing it as view state would invalidate
/// every hovered control, which is costly when the pointer sweeps across many
/// rows during a scroll.
private final class MacIDEAPointerCursor {
    var isHovered = false
    private var isPointing = false

    /// The push/pop pair is balanced even when a view disappears.
    @MainActor
    func update(isPointing newValue: Bool) {
        guard newValue != isPointing else { return }
        isPointing = newValue
        if newValue {
            NSCursor.pointingHand.push()
        } else {
            NSCursor.pop()
        }
    }
}

// MARK: - 输入框样式

/// 统一的搜索/文本输入外观：暗底 + 1pt 边框，聚焦时边框转 accent。
struct MacIDEASearchFieldStyle: ViewModifier {
    var isFocused: Bool
    var height: CGFloat = 28

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 8)
            .frame(height: height)
            .background(
                RoundedRectangle(cornerRadius: MacIDEATheme.Metrics.controlCornerRadius)
                    .fill(MacIDEATheme.inputBackground)
            )
            .overlay {
                RoundedRectangle(cornerRadius: MacIDEATheme.Metrics.controlCornerRadius)
                    .stroke(isFocused ? MacIDEATheme.inputFocusBorder : MacIDEATheme.inputBorder, lineWidth: 1)
            }
    }
}

extension View {
    func macideaSearchField(isFocused: Bool = false, height: CGFloat = 28) -> some View {
        modifier(MacIDEASearchFieldStyle(isFocused: isFocused, height: height))
    }

    /// Paints rounded control chrome without clipping AppKit-backed content.
    ///
    /// SwiftUI represents controls such as `TextEditor`, `TextField`, and the
    /// macOS checkbox with native AppKit views. Applying a mask or clip to one
    /// of their ancestors can replace those views with the yellow unavailable
    /// placeholder. Keep rounding in the background and border layers instead.
    func macideaRoundedControlBackground(
        _ color: Color,
        cornerRadius: CGFloat = MacIDEATheme.Metrics.controlCornerRadius
    ) -> some View {
        background {
            RoundedRectangle(cornerRadius: cornerRadius)
                .fill(color)
        }
    }

    func macideaContextMenuSurface(
        cornerRadius: CGFloat = MacIDEATheme.Metrics.contextMenuCornerRadius
    ) -> some View {
        self
            .macideaRoundedControlBackground(
                MacIDEATheme.contextMenuBackground,
                cornerRadius: cornerRadius
            )
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius)
                    .stroke(MacIDEATheme.panelBorder, lineWidth: 1)
            }
    }

    /// 浮层统一外观：圆角、背景、1pt 边框和投影。
    func macideaPopupChrome(cornerRadius: CGFloat = MacIDEATheme.Metrics.popupCornerRadius) -> some View {
        self
            .macideaRoundedControlBackground(
                MacIDEATheme.popupBackground,
                cornerRadius: cornerRadius
            )
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius)
                    .stroke(MacIDEATheme.panelBorder, lineWidth: 1)
            }
            .shadow(color: MacIDEATheme.popupShadow, radius: 30, y: 14)
    }
}
