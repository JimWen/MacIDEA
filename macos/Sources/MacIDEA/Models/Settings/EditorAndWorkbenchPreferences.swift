import Foundation

/// Controls when whitespace markers (space dots and tab arrows) are rendered in the code editor.
enum EditorWhitespaceVisibility: String, Codable, CaseIterable, Identifiable, Sendable {
    case none
    case selection
    case all

    var id: String { rawValue }

    var title: String {
        switch self {
        case .none: "None"
        case .selection: "Selection"
        case .all: "All"
        }
    }
}

/// Controls case matching rules when filtering code completion suggestions (aligned with GoLand Match Case).
enum EditorCompletionCaseSensitivity: String, Codable, CaseIterable, Identifiable, Sendable {
    case none
    case firstLetter
    case all

    var id: String { rawValue }

    var title: String {
        switch self {
        case .none: "None"
        case .firstLetter: "First letter only"
        case .all: "All letters"
        }
    }
}

/// Controls trailing whitespace stripping on document save.
enum EditorStripTrailingSpacesMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case none
    case allLines

    var id: String { rawValue }

    var title: String {
        switch self {
        case .none: "None"
        case .allLines: "All lines"
        }
    }
}

/// Default line separator for new files and status bar inspection.
enum EditorLineSeparator: String, Codable, CaseIterable, Identifiable, Sendable {
    case system
    case lf
    case crlf

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: "System-Dependent (LF)"
        case .lf: "Unix and macOS (\\n)"
        case .crlf: "Windows (\\r\\n)"
        }
    }

    var shortLabel: String {
        switch self {
        case .system, .lf: "LF"
        case .crlf: "CRLF"
        }
    }

    var lineEndingString: String {
        switch self {
        case .system, .lf: "\n"
        case .crlf: "\r\n"
        }
    }

    /// Detects the dominant line separator in `text`, falling back to `fallback` for single-line files.
    static func detect(in text: String, fallback: EditorLineSeparator = .lf) -> EditorLineSeparator {
        var lfCount = 0
        var crlfCount = 0
        let bytes = Array(text.utf8)
        var index = 0
        while index < bytes.count {
            if bytes[index] == 0x0D, index + 1 < bytes.count, bytes[index + 1] == 0x0A {
                crlfCount += 1
                index += 2
                continue
            }
            if bytes[index] == 0x0A {
                lfCount += 1
            }
            index += 1
        }
        if crlfCount == 0 && lfCount == 0 {
            return fallback == .crlf ? .crlf : .lf
        }
        return crlfCount > lfCount ? .crlf : .lf
    }
}

/// Controls whether newly created UTF-8 files include a Byte Order Mark (BOM).
enum EditorUTF8BOMPolicy: String, Codable, CaseIterable, Identifiable, Sendable {
    case noBOM
    case withBOM

    var id: String { rawValue }

    var title: String {
        switch self {
        case .noBOM: "with NO BOM"
        case .withBOM: "with BOM"
        }
    }
}

/// Text encodings supported for reading and saving editor documents.
enum EditorFileEncoding: String, Codable, CaseIterable, Identifiable, Sendable {
    case utf8
    case utf8BOM
    case utf16
    case isoLatin1
    case gb18030

    var id: String { rawValue }

    var title: String {
        switch self {
        case .utf8: "UTF-8"
        case .utf8BOM: "UTF-8 with BOM"
        case .utf16: "UTF-16"
        case .isoLatin1: "ISO-8859-1"
        case .gb18030: "GB18030"
        }
    }

    var shortLabel: String {
        switch self {
        case .utf8: "UTF-8"
        case .utf8BOM: "UTF-8 BOM"
        case .utf16: "UTF-16"
        case .isoLatin1: "ISO-8859-1"
        case .gb18030: "GB18030"
        }
    }

    var stringEncoding: String.Encoding {
        switch self {
        case .utf8, .utf8BOM:
            return .utf8
        case .utf16:
            return .utf16
        case .isoLatin1:
            return .isoLatin1
        case .gb18030:
            let cfEncoding = CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
            return String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cfEncoding))
        }
    }

    static let utf8BOMBytes: [UInt8] = [0xEF, 0xBB, 0xBF]
    static let utf16LEBOMBytes: [UInt8] = [0xFF, 0xFE]

    /// Decodes raw file bytes with BOM awareness and configured fallback encoding.
    /// - Empty buffers inherit `fallback` so newly created files preserve the selected encoding.
    /// - Explicit UTF-8 / UTF-16 BOMs always take precedence.
    /// - When `fallback == .utf16`, BOM-less even-length buffers containing NUL bytes (e.g.
    ///   UTF-16LE/BE ASCII `A\0B\0`) are decoded as UTF-16 BEFORE UTF-8 so UTF-8 never mis-decodes
    ///   them as NUL-laden text.
    static func decode(_ data: Data, fallback: EditorFileEncoding) -> (text: String, encoding: EditorFileEncoding)? {
        if data.isEmpty {
            return ("", fallback)
        }
        if data.count >= 3,
           data[data.startIndex] == 0xEF,
           data[data.startIndex + 1] == 0xBB,
           data[data.startIndex + 2] == 0xBF {
            let body = data.dropFirst(3)
            if let text = String(data: body, encoding: .utf8) {
                return (text, .utf8BOM)
            }
        }
        if data.count >= 2,
           ((data[data.startIndex] == 0xFE && data[data.startIndex + 1] == 0xFF)
            || (data[data.startIndex] == 0xFF && data[data.startIndex + 1] == 0xFE)),
           let text = String(data: data, encoding: .utf16) {
            return (text, .utf16)
        }
        if fallback == .utf16, data.count >= 2, data.count.isMultiple(of: 2) {
            var evenNuls = 0
            var oddNuls = 0
            var idx = data.startIndex
            var offset = 0
            while idx < data.endIndex {
                if data[idx] == 0x00 {
                    if offset.isMultiple(of: 2) { evenNuls += 1 } else { oddNuls += 1 }
                }
                idx = data.index(after: idx)
                offset += 1
            }
            if evenNuls > 0 || oddNuls > 0 {
                let primary: String.Encoding = evenNuls > oddNuls ? .utf16BigEndian : .utf16LittleEndian
                let secondary: String.Encoding = evenNuls > oddNuls ? .utf16LittleEndian : .utf16BigEndian
                if let text = String(data: data, encoding: primary) ?? String(data: data, encoding: secondary) {
                    return (text, .utf16)
                }
            }
        }
        if let utf8Text = String(data: data, encoding: .utf8) {
            // If user explicitly configured a non-UTF-8 ASCII-compatible encoding (GB18030 / ISO-8859-1)
            // and the bytes are pure ASCII, preserve the configured encoding on save if BOM-less.
            if (fallback == .gb18030 || fallback == .isoLatin1),
               data.allSatisfy({ $0 < 0x80 }) {
                return (utf8Text, fallback)
            }
            return (utf8Text, .utf8)
        }
        if fallback == .utf16 {
            if let text = String(data: data, encoding: .utf16LittleEndian)
                ?? String(data: data, encoding: .utf16BigEndian) {
                return (text, .utf16)
            }
            return nil
        }
        if fallback != .utf8, fallback != .utf8BOM,
           let fallbackText = String(data: data, encoding: fallback.stringEncoding) {
            return (fallbackText, fallback)
        }
        return nil
    }

    /// Encodes `text` using the requested encoding, emitting a UTF-8 BOM only when `.utf8BOM`.
    static func encode(_ text: String, encoding: EditorFileEncoding) -> Data? {
        switch encoding {
        case .utf8:
            return Data(text.utf8)
        case .utf8BOM:
            var output = Data(utf8BOMBytes)
            output.append(Data(text.utf8))
            return output
        case .utf16, .isoLatin1, .gb18030:
            return text.data(using: encoding.stringEncoding)
        }
    }
}

/// Thread-safe runtime mirror of encoding defaults so file operations can honor
/// configured Global Encoding and UTF-8 BOM policies without coupling to `@MainActor` settings.
final class EditorEncodingRuntime: @unchecked Sendable {
    static let shared = EditorEncodingRuntime()

    private let lock = NSLock()
    private var defaultEncodingValue: EditorFileEncoding = .utf8
    private var utf8BOMPolicyValue: EditorUTF8BOMPolicy = .noBOM
    private var defaultLineSeparatorValue: EditorLineSeparator = .lf

    init(
        defaultEncoding: EditorFileEncoding = .utf8,
        utf8BOMPolicy: EditorUTF8BOMPolicy = .noBOM,
        defaultLineSeparator: EditorLineSeparator = .lf
    ) {
        self.defaultEncodingValue = defaultEncoding
        self.utf8BOMPolicyValue = utf8BOMPolicy
        self.defaultLineSeparatorValue = defaultLineSeparator
    }

    func update(
        defaultEncoding: EditorFileEncoding,
        utf8BOMPolicy: EditorUTF8BOMPolicy,
        defaultLineSeparator: EditorLineSeparator
    ) {
        lock.lock()
        defaultEncodingValue = defaultEncoding
        utf8BOMPolicyValue = utf8BOMPolicy
        defaultLineSeparatorValue = defaultLineSeparator
        lock.unlock()
    }

    var defaultEncoding: EditorFileEncoding {
        lock.lock()
        defer { lock.unlock() }
        return defaultEncodingValue
    }

    var utf8BOMPolicy: EditorUTF8BOMPolicy {
        lock.lock()
        defer { lock.unlock() }
        return utf8BOMPolicyValue
    }

    var defaultLineSeparator: EditorLineSeparator {
        lock.lock()
        defer { lock.unlock() }
        return defaultLineSeparatorValue
    }

    /// Effective encoding for newly created files combining `defaultEncoding` and `utf8BOMPolicy`.
    var effectiveNewFileEncoding: EditorFileEncoding {
        lock.lock()
        defer { lock.unlock() }
        if defaultEncodingValue == .utf8 && utf8BOMPolicyValue == .withBOM {
            return .utf8BOM
        }
        return defaultEncodingValue
    }
}

/// Minimum severity required for floating notification balloons (notifications below this
/// threshold are still logged to the Notifications tool window).
enum NotificationPopupSeverity: String, Codable, CaseIterable, Identifiable, Sendable {
    case all
    case warningAndError
    case errorOnly

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: "All notifications"
        case .warningAndError: "Warnings and errors"
        case .errorOnly: "Errors only"
        }
    }

    func allowsPopup(for severity: WorkbenchNotificationSeverity) -> Bool {
        switch self {
        case .all:
            return true
        case .warningAndError:
            return severity == .warning || severity == .error
        case .errorOnly:
            return severity == .error
        }
    }
}

/// Scales floating notification popup display durations.
enum NotificationDurationScale: String, Codable, CaseIterable, Identifiable, Sendable {
    case compact
    case standard
    case extended

    var id: String { rawValue }

    var title: String {
        switch self {
        case .compact: "Compact (0.75×)"
        case .standard: "Standard (1.0×)"
        case .extended: "Extended (1.5×)"
        }
    }

    var multiplier: Double {
        switch self {
        case .compact: 0.75
        case .standard: 1.0
        case .extended: 1.5
        }
    }
}

/// Controls visibility of Main Toolbar widgets, Tool Window Bars, Breadcrumbs, and Status Bar items
/// (backed by Settings → Appearance & Behavior → Menus and Toolbars).
struct WorkbenchChromeVisibility: Codable, Equatable, Hashable, Sendable {
    var showMainToolbar: Bool = true
    var showToolbarBranchWidget: Bool = true
    var showToolbarRunControls: Bool = true
    var showToolbarUpdateControl: Bool = true
    var showToolbarBackgroundPicker: Bool = true
    var showToolbarSearchEverywhere: Bool = true

    var showToolWindowBars: Bool = true
    var showStatusBar: Bool = true
    var showEditorBreadcrumbs: Bool = true
    var showStatusBarCaretPosition: Bool = true
    var showStatusBarEncodingAndLineSeparator: Bool = true
    var showStatusBarIndentation: Bool = true
    var showStatusBarMemoryIndicator: Bool = true
    var showStatusBarFPSIndicator: Bool = true
    var showStatusBarGitStatus: Bool = true

    static let defaults = WorkbenchChromeVisibility()

    init() {}

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        showMainToolbar = try container.decodeIfPresent(Bool.self, forKey: .showMainToolbar) ?? true
        showToolbarBranchWidget = try container.decodeIfPresent(Bool.self, forKey: .showToolbarBranchWidget) ?? true
        showToolbarRunControls = try container.decodeIfPresent(Bool.self, forKey: .showToolbarRunControls) ?? true
        showToolbarUpdateControl = try container.decodeIfPresent(Bool.self, forKey: .showToolbarUpdateControl) ?? true
        showToolbarBackgroundPicker = try container.decodeIfPresent(Bool.self, forKey: .showToolbarBackgroundPicker) ?? true
        showToolbarSearchEverywhere = try container.decodeIfPresent(Bool.self, forKey: .showToolbarSearchEverywhere) ?? true
        showToolWindowBars = try container.decodeIfPresent(Bool.self, forKey: .showToolWindowBars) ?? true
        showStatusBar = try container.decodeIfPresent(Bool.self, forKey: .showStatusBar) ?? true
        showEditorBreadcrumbs = try container.decodeIfPresent(Bool.self, forKey: .showEditorBreadcrumbs) ?? true
        showStatusBarCaretPosition = try container.decodeIfPresent(Bool.self, forKey: .showStatusBarCaretPosition) ?? true
        showStatusBarEncodingAndLineSeparator = try container.decodeIfPresent(Bool.self, forKey: .showStatusBarEncodingAndLineSeparator) ?? true
        showStatusBarIndentation = try container.decodeIfPresent(Bool.self, forKey: .showStatusBarIndentation) ?? true
        showStatusBarMemoryIndicator = try container.decodeIfPresent(Bool.self, forKey: .showStatusBarMemoryIndicator) ?? true
        showStatusBarFPSIndicator = try container.decodeIfPresent(Bool.self, forKey: .showStatusBarFPSIndicator) ?? true
        showStatusBarGitStatus = try container.decodeIfPresent(Bool.self, forKey: .showStatusBarGitStatus) ?? true
    }
}

/// Deterministic save-time text normalization for trailing spaces and final newline enforcement.
enum EditorSaveNormalizer {
    static func normalize(
        _ text: String,
        stripTrailingSpaces: EditorStripTrailingSpacesMode,
        ensureFinalNewline: Bool,
        defaultLineSeparator: EditorLineSeparator
    ) -> String {
        guard !text.isEmpty else { return text }
        guard stripTrailingSpaces != .none || ensureFinalNewline else { return text }

        var result = text
        if stripTrailingSpaces == .allLines {
            // Operate directly on UTF-8 code units so CRLF (`\r\n`) is never treated as a
            // single Swift `Character` grapheme cluster, and ASCII bytes (space/tab/CR/LF)
            // are guaranteed never to collide with multi-byte UTF-8 continuations.
            let utf8 = result.utf8
            var rebuiltBytes: [UInt8] = []
            rebuiltBytes.reserveCapacity(utf8.count)
            var lineStart = utf8.startIndex
            let end = utf8.endIndex
            while lineStart < end {
                var cursor = lineStart
                while cursor < end {
                    let byte = utf8[cursor]
                    if byte == 0x0A || byte == 0x0D {
                        break
                    }
                    cursor = utf8.index(after: cursor)
                }
                var trimmedEnd = cursor
                while trimmedEnd > lineStart {
                    let prev = utf8.index(before: trimmedEnd)
                    let byte = utf8[prev]
                    if byte == 0x20 || byte == 0x09 {
                        trimmedEnd = prev
                    } else {
                        break
                    }
                }
                rebuiltBytes.append(contentsOf: utf8[lineStart..<trimmedEnd])
                if cursor < end {
                    if utf8[cursor] == 0x0D {
                        let next = utf8.index(after: cursor)
                        if next < end && utf8[next] == 0x0A {
                            rebuiltBytes.append(0x0D)
                            rebuiltBytes.append(0x0A)
                            lineStart = utf8.index(after: next)
                        } else {
                            rebuiltBytes.append(0x0D)
                            lineStart = next
                        }
                    } else {
                        rebuiltBytes.append(0x0A)
                        lineStart = utf8.index(after: cursor)
                    }
                } else {
                    lineStart = end
                }
            }
            result = String(decoding: rebuiltBytes, as: UTF8.self)
        }

        if ensureFinalNewline, let lastByte = result.utf8.last, lastByte != 0x0A && lastByte != 0x0D {
            let detected = EditorLineSeparator.detect(in: result, fallback: defaultLineSeparator)
            result.append(detected.lineEndingString)
        }
        return result
    }
}
