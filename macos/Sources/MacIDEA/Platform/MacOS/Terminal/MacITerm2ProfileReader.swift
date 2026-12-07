import AppKit
import Foundation
import MacIDEATerminalModule

/// Snapshot of the user's default iTerm2 profile parsed dynamically from
/// `~/Library/Preferences/com.googlecode.iterm2.plist`.
/// Never embeds machine-specific paths or hardcoded personal colors.
struct ITerm2ProfileSnapshot: Equatable, Sendable {
    let profileName: String
    let fontPostScriptName: String?
    let fontSize: Double?
    let usesSeparateLightAndDarkColors: Bool
    let lightPalette: ANSIColorPalette
    let darkPalette: ANSIColorPalette
    let useBrightBold: Bool
    let drawPowerlineGlyphs: Bool
    let optionKeySendsMeta: Bool
    let cursorShape: TerminalDisplayConfiguration.CursorShape?
    let cursorBlink: Bool?
    let scrollbackLines: Int?
    let termType: String?

    func palette(isDark: Bool) -> ANSIColorPalette {
        isDark ? darkPalette : lightPalette
    }
}

/// Reads the user's local iTerm2 default profile when installed, returning `nil`
/// gracefully when iTerm2 is absent or its plist cannot be parsed.
final class MacITerm2ProfileReader: @unchecked Sendable {
    static let shared = MacITerm2ProfileReader()

    private let plistURLProvider: @Sendable () -> URL
    private let lock = NSLock()
    private var cachedModificationDate: Date?
    private var cachedSnapshot: ITerm2ProfileSnapshot?

    init(plistURLProvider: @escaping @Sendable () -> URL = {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Preferences/com.googlecode.iterm2.plist")
    }) {
        self.plistURLProvider = plistURLProvider
    }

    func loadDefaultProfile(forceRefresh: Bool = false) -> ITerm2ProfileSnapshot? {
        let url = plistURLProvider()
        guard FileManager.default.fileExists(atPath: url.path) else {
            lock.withLock {
                cachedModificationDate = nil
                cachedSnapshot = nil
            }
            return nil
        }

        let modDate = (try? FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate]) as? Date
        if !forceRefresh {
            let cached: ITerm2ProfileSnapshot? = lock.withLock {
                guard let modDate, modDate == cachedModificationDate else { return nil }
                return cachedSnapshot
            }
            if let cached { return cached }
        }

        guard let data = try? Data(contentsOf: url),
              let parsed = Self.parse(plistData: data) else {
            return nil
        }
        lock.withLock {
            cachedModificationDate = modDate
            cachedSnapshot = parsed
        }
        return parsed
    }

    static func parse(plistData: Data) -> ITerm2ProfileSnapshot? {
        guard let root = try? PropertyListSerialization.propertyList(
            from: plistData,
            options: [],
            format: nil
        ) as? [String: Any],
              let bookmarks = root["New Bookmarks"] as? [[String: Any]],
              !bookmarks.isEmpty else {
            return nil
        }

        let defaultGUID = root["Default Bookmark Guid"] as? String
        let bookmark = bookmarks.first(where: { ($0["Guid"] as? String) == defaultGUID }) ?? bookmarks[0]

        let profileName = (bookmark["Name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedName = (profileName?.isEmpty == false ? profileName! : "Default")
        let (fontName, fontSize) = parseFontSpec(bookmark["Normal Font"] as? String)
        let separateMode = (bookmark["Use Separate Colors for Light and Dark Mode"] as? Bool) ?? false

        let darkPalette = extractPalette(
            from: bookmark,
            suffix: separateMode ? " (Dark)" : "",
            fallback: EditorColorSchemeRegistry.islandsDark.ansi
        )
        let lightPalette = extractPalette(
            from: bookmark,
            suffix: separateMode ? " (Light)" : "",
            fallback: separateMode ? EditorColorSchemeRegistry.islandsLight.ansi : darkPalette
        )

        let useBrightBold = (bookmark["Use Bright Bold"] as? Bool) ?? true
        let drawPowerlineGlyphs = (bookmark["Draw Powerline Glyphs"] as? Bool) ?? true
        let optionLeft = (bookmark["Option Key Sends"] as? Int) ?? 0
        let optionRight = (bookmark["Right Option Key Sends"] as? Int) ?? 0
        // In iTerm2: 0 = Normal, 1 = Meta, 2 = Esc+
        let optionKeySendsMeta = (optionLeft == 1 || optionLeft == 2 || optionRight == 1 || optionRight == 2)

        let cursorShape: TerminalDisplayConfiguration.CursorShape?
        switch bookmark["Cursor Type"] as? Int {
        case 0: cursorShape = .underline
        case 1: cursorShape = .bar
        case 2: cursorShape = .block
        default: cursorShape = nil
        }
        let cursorBlink = bookmark["Blinking Cursor"] as? Bool
        let scrollbackLines: Int?
        if let unlimited = bookmark["Unlimited Scrollback"] as? Bool, unlimited {
            scrollbackLines = TerminalDisplayConfiguration.scrollbackRange.upperBound
        } else if let lines = bookmark["Scrollback Lines"] as? Int {
            scrollbackLines = min(
                max(lines, TerminalDisplayConfiguration.scrollbackRange.lowerBound),
                TerminalDisplayConfiguration.scrollbackRange.upperBound
            )
        } else {
            scrollbackLines = nil
        }
        let termType = (bookmark["Terminal Type"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)

        return ITerm2ProfileSnapshot(
            profileName: resolvedName,
            fontPostScriptName: fontName,
            fontSize: fontSize,
            usesSeparateLightAndDarkColors: separateMode,
            lightPalette: lightPalette,
            darkPalette: darkPalette,
            useBrightBold: useBrightBold,
            drawPowerlineGlyphs: drawPowerlineGlyphs,
            optionKeySendsMeta: optionKeySendsMeta,
            cursorShape: cursorShape,
            cursorBlink: cursorBlink,
            scrollbackLines: scrollbackLines,
            termType: termType?.isEmpty == false ? termType : nil
        )
    }

    static func parseFontSpec(_ raw: String?) -> (name: String?, size: Double?) {
        guard let raw else { return (nil, nil) }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return (nil, nil) }
        guard let lastSpace = trimmed.lastIndex(of: " ") else {
            return (trimmed, nil)
        }
        let candidateSize = String(trimmed[trimmed.index(after: lastSpace)...])
        if let parsedSize = Double(candidateSize),
           parsedSize.isFinite,
           TerminalDisplayConfiguration.fontSizeRange.contains(parsedSize) {
            let name = String(trimmed[..<lastSpace]).trimmingCharacters(in: .whitespaces)
            return (name.isEmpty ? nil : name, parsedSize)
        }
        return (trimmed, nil)
    }

    private static func extractPalette(
        from bookmark: [String: Any],
        suffix: String,
        fallback: ANSIColorPalette
    ) -> ANSIColorPalette {
        func colorHex(_ baseKey: String, defaultHex: String) -> String {
            if !suffix.isEmpty,
               let dict = bookmark[baseKey + suffix] as? [String: Any],
               let hex = parseColorDict(dict) {
                return hex
            }
            if let dict = bookmark[baseKey] as? [String: Any],
               let hex = parseColorDict(dict) {
                return hex
            }
            return defaultHex
        }

        let fg = colorHex("Foreground Color", defaultHex: fallback.foreground)
        let bg = colorHex("Background Color", defaultHex: fallback.background)
        let cursor = colorHex("Cursor Color", defaultHex: fallback.cursor)
        let selBg = colorHex("Selection Color", defaultHex: fallback.selectionBackground)
        let selFg = colorHex("Selected Text Color", defaultHex: fallback.selectionForeground)

        var ansiColors: [String] = []
        ansiColors.reserveCapacity(16)
        for index in 0..<16 {
            let fallbackHex = fallback.colorHex(ansiIndex: index)
            ansiColors.append(colorHex("Ansi \(index) Color", defaultHex: fallbackHex))
        }

        return ANSIColorPalette(
            foreground: fg,
            background: bg,
            cursor: cursor,
            selectionBackground: selBg,
            selectionForeground: selFg,
            colors: ansiColors
        )
    }

    private static func parseColorDict(_ dict: [String: Any]) -> String? {
        guard let red = numberValue(dict["Red Component"]),
              let green = numberValue(dict["Green Component"]),
              let blue = numberValue(dict["Blue Component"]) else {
            return nil
        }
        let colorSpace = (dict["Color Space"] as? String)?.lowercased() ?? "srgb"
        let nsColor: NSColor
        if colorSpace.contains("p3") {
            nsColor = NSColor(
                displayP3Red: CGFloat(red),
                green: CGFloat(green),
                blue: CGFloat(blue),
                alpha: 1
            )
        } else {
            nsColor = NSColor(
                srgbRed: CGFloat(red),
                green: CGFloat(green),
                blue: CGFloat(blue),
                alpha: 1
            )
        }
        return EditorColorHex.hexString(from: nsColor)
    }

    private static func numberValue(_ raw: Any?) -> Double? {
        if let value = raw as? Double, value.isFinite { return min(max(value, 0), 1) }
        if let value = raw as? NSNumber {
            let d = value.doubleValue
            return d.isFinite ? min(max(d, 0), 1) : nil
        }
        return nil
    }
}
