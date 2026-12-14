import Foundation
import MacIDEACoreContracts

/// A reader belongs to one synchronous scan. Neither mutable TextKit storage nor
/// its UTF-16 scratch space crosses executors.
final class SyntaxUTF16Reader {
    let raw: NSString
    private var pageStart = -1
    private var units = [UInt16](repeating: 0, count: SparseSyntaxIndex.stride)

    private(set) var cancelled = false

    init(_ raw: NSString) { self.raw = raw }

    func character(at index: Int) -> UInt16 {
        let start = index - index % SparseSyntaxIndex.stride
        if start != pageStart {
            cancelled = Task.isCancelled
            raw.getCharacters(&units, range: NSRange(location: start, length: min(units.count, raw.length - start)))
            pageStart = start
        }
        return units[index - start]
    }
    func recordPageStates(in range: NSRange, after minimum: Int, state: UInt32, record: ((Int, UInt32) -> Void)?) {
        guard let record else { return }
        let step = SparseSyntaxIndex.stride
        var boundary = ((max(range.location, minimum) + step - 1) / step) * step
        while boundary < NSMaxRange(range) {
            record(boundary, state)
            boundary += step
        }
    }

    /// NSString.lineRange(for:) can walk backwards to the opening delimiter of
    /// a giant line. A checkpoint already supplies the start, so walk forward.
    func endOfLine(from start: Int) throws -> Int {
        var offset = start
        let limit = raw.length
        while offset < limit {
            let unit = character(at: offset)
            if cancelled { throw CancellationError() }
            offset += 1
            if unit == 13 {
                if offset < raw.length, character(at: offset) == 10 { offset += 1 }
                break
            }
            if unit == 10 || unit == 0x85 || unit == 0x2028 || unit == 0x2029 { break }
        }
        return offset
    }
}

enum SparseSyntaxRules: Sendable {
    case generic(GenericSyntaxHighlightingAdapter.Rules)
    case yaml

    init?(fileName: String?, fileExtension: String) {
        switch SyntaxHighlightingRegistry.bundled.adapter(fileName: fileName, fileExtension: fileExtension) {
        case .yaml: self = .yaml
        case .generic:
            let registry = LanguageSyntaxProfileRegistry.shared
            let profile = registry.profile(forFileName: fileName, fileExtension: fileExtension)
            // Plain text inherits the generic fallback. Preserve explicit
            // file-name (CMakeLists.txt) or plugin-supplied language matches.
            if fileExtension.lowercased() == "txt", profile.languageID == "generic" { return nil }
            self = .generic(.init(profile: profile, enrichment: registry.enrichment(for: profile.languageID)))
        default: return nil
        }
    }

    func scan(
        _ line: NSRange,
        in reader: SyntaxUTF16Reader,
        state: inout UInt32,
        continuing: Bool = false,
        resume: ((Int, UInt32) -> Void)? = nil,
        emit: ((SyntaxHighlightingColorRole, NSRange) -> Void)?
    ) {
        switch self {
        case .generic(let rules):
            var lexicalState = GenericSyntaxHighlightingAdapter.LexerState(packed: state)
            GenericSyntaxHighlightingAdapter.scanLine(
                in: reader, lineRange: line, rules: rules, continuing: continuing, resume: resume, emit: emit, state: &lexicalState
            )
            state = lexicalState.packed
        case .yaml:
            var indentation = state == 0 ? nil : Int(state - 1)
            YAMLSyntaxHighlightingAdapter.scanLine(in: reader, lineRange: line, blockScalarIndent: &indentation, continuing: continuing, resume: resume, emit: emit)
            state = indentation.map { UInt32($0 + 1) } ?? 0
        }
    }
}

/// Checkpoints address UTF-16 offsets independently of newline density. A line
/// which crosses a page can contain a single arbitrarily long lexeme (or a YAML
/// key whose classification depends on its final colon). Store its token runs
/// once so painting never needs to rescan that line or guess from truncated text.
struct SparseSyntaxIndex: Sendable {
    static let stride = 4_096
    static let firstFrameLimit = 64 * 1_024 / MemoryLayout<UInt16>.stride

    struct Checkpoint: Sendable {
        let lineStart: Int32
        let lineEnd: Int32
        let entryState: UInt32
        let exitState: UInt32
    }

    /// Dense pages switch to one role byte per UTF-16 unit, bounding memory
    /// even for alternating one-character tokens on a multi-megabyte line.
    private struct PaintPage: Sendable {
        struct Span: Sendable {
            let start: UInt16
            let end: UInt16
            let role: SyntaxHighlightingColorRole
        }
        private static let roles = SyntaxHighlightingColorRole.allCases
        private static let codes = Dictionary(uniqueKeysWithValues: roles.enumerated().map { ($0.element, UInt8($0.offset + 1)) })
        private var spans: [Span] = []
        private var bytes: [UInt8]?

        mutating func append(_ role: SyntaxHighlightingColorRole, from start: Int, to end: Int) {
            if bytes == nil && (spans.count + 1) * MemoryLayout<Span>.stride <= SparseSyntaxIndex.stride {
                spans.append(.init(start: UInt16(start), end: UInt16(end), role: role))
                return
            }
            if bytes == nil {
                bytes = [UInt8](repeating: 0, count: SparseSyntaxIndex.stride)
                for span in spans {
                    let code = Self.codes[span.role]!
                    for index in Int(span.start)..<Int(span.end) { bytes![index] = code }
                }
                spans.removeAll()
            }
            let code = Self.codes[role]!
            for index in start..<end { bytes![index] = code }
        }

        mutating func clear(from start: Int) {
            if bytes != nil {
                for index in start..<SparseSyntaxIndex.stride { bytes![index] = 0 }
            } else {
                spans.removeAll { Int($0.start) >= start }
                if let last = spans.last, Int(last.end) > start {
                    spans[spans.count - 1] = .init(start: last.start, end: UInt16(start), role: last.role)
                }
            }
        }

        func paint(from start: Int, to end: Int, base: Int, emit: (SyntaxHighlightingColorRole, NSRange) -> Void) {
            if let bytes {
                var offset = start
                while offset < end {
                    let code = bytes[offset]
                    var next = offset + 1
                    while next < end, bytes[next] == code { next += 1 }
                    if code != 0 { emit(Self.roles[Int(code) - 1], NSRange(location: base + offset, length: next - offset)) }
                    offset = next
                }
            } else {
                for span in spans where Int(span.end) > start && Int(span.start) < end {
                    let lower = max(start, Int(span.start))
                    emit(span.role, NSRange(location: base + lower, length: min(end, Int(span.end)) - lower))
                }
            }
        }
    }

    private final class PaintBuilder {
        var pages: [Int: PaintPage]
        init(_ pages: [Int: PaintPage]) { self.pages = pages }

        func append(_ role: SyntaxHighlightingColorRole, _ range: NSRange) {
            var cursor = range.location
            let end = NSMaxRange(range)
            while cursor < end {
                let index = cursor / SparseSyntaxIndex.stride
                let base = index * SparseSyntaxIndex.stride
                let next = min(end, base + SparseSyntaxIndex.stride)
                pages[index, default: PaintPage()].append(role, from: cursor - base, to: next - base)
                cursor = next
            }
        }
    }

    private(set) var checkpoints: [Checkpoint] = []
    private var crossingLineColors: [Int: PaintPage] = [:]
    private(set) var resumeOffset = 0
    private var resumeState: UInt32 = 0
    private var continuedLineStart: Int?
    // For a crossing line retain its initial state even when every interior
    // checkpoint carries a more precise in-token continuation.
    private var lineEntryStates: [Int: UInt32] = [:]
    private static let continuesToken: UInt32 = 1 << 31

    mutating func invalidate(from editLocation: Int) {
        guard !checkpoints.isEmpty else { return }
        let beforeEdit = max(0, editLocation - 1)
        let page = min(beforeEdit / Self.stride, checkpoints.count - 1)
        let checkpoint = checkpoints[page]
        continuedLineStart = nil
        if beforeEdit >= checkpoint.lineEnd {
            resumeOffset = Int(checkpoint.lineEnd)
            resumeState = checkpoint.exitState
        } else if checkpoint.entryState & Self.continuesToken != 0 {
            resumeOffset = page * Self.stride
            resumeState = checkpoint.entryState & ~Self.continuesToken
            continuedLineStart = Int(checkpoint.lineStart)
        } else {
            resumeOffset = Int(checkpoint.lineStart)
            resumeState = checkpoint.entryState
        }
        let keep = (resumeOffset + Self.stride - 1) / Self.stride
        // Lexical checkpoints strictly before the edit are still valid. A
        // suffix-dependent color on a crossing line may need reconstruction.
        let retained = min(checkpoints.count, (editLocation + Self.stride - 1) / Self.stride)
        checkpoints.removeSubrange(retained..<checkpoints.count)
        crossingLineColors = crossingLineColors.filter { $0.key < keep }
        if resumeOffset % Self.stride > 0 {
            crossingLineColors[resumeOffset / Self.stride]?.clear(from: resumeOffset % Self.stride)
        }
        lineEntryStates = lineEntryStates.filter { $0.key <= (continuedLineStart ?? resumeOffset) }
    }

    mutating func build(source: NSString, rules: SparseSyntaxRules) throws {
        let reader = SyntaxUTF16Reader(source)
        let colors = PaintBuilder(crossingLineColors)
        crossingLineColors.removeAll()
        var cursor = resumeOffset
        var state = resumeState
        while cursor < source.length {
            try Task.checkCancellation()
            let physicalStart = continuedLineStart ?? cursor
            let end = try reader.endOfLine(from: cursor)
            let line = NSRange(location: cursor, length: end - cursor)
            let physical = NSRange(location: physicalStart, length: end - physicalStart)
            let entry = lineEntryStates[physicalStart] ?? state
            let firstPage = (physicalStart + Self.stride - 1) / Self.stride
            let pageEnd = (end + Self.stride - 1) / Self.stride
            var resumptions: [Int: UInt32] = [:]
            if Self.crossesPage(physical) {
                lineEntryStates[physicalStart] = entry
                rules.scan(line, in: reader, state: &state, continuing: continuedLineStart != nil,
                           resume: { offset, value in resumptions[offset / Self.stride] = value },
                           emit: colors.append)
            } else {
                rules.scan(line, in: reader, state: &state, emit: nil)
            }
            try Task.checkCancellation()
            for page in firstPage..<pageEnd {
                let continuation: UInt32
                if let value = resumptions[page], page * Self.stride > physicalStart {
                    continuation = Self.continuesToken | value
                } else if page < checkpoints.count, page * Self.stride < cursor {
                    continuation = checkpoints[page].entryState
                } else {
                    continuation = entry
                }
                let checkpoint = Checkpoint(lineStart: Int32(physicalStart), lineEnd: Int32(end), entryState: continuation, exitState: state)
                if page < checkpoints.count { checkpoints[page] = checkpoint }
                else { checkpoints.append(checkpoint) }
            }
            continuedLineStart = nil
            cursor = end
        }
        crossingLineColors = colors.pages
        resumeOffset = cursor
        resumeState = state
    }

    /// Returns the physical prefix traversed before the target for timing probes.
    @discardableResult
    func tokens(
        in target: NSRange,
        source: NSString,
        rules: SparseSyntaxRules,
        emit: @escaping (SyntaxHighlightingColorRole, NSRange) -> Void
    ) -> Int {
        guard target.length > 0, target.location / Self.stride < checkpoints.count else { return 0 }
        let checkpoint = checkpoints[target.location / Self.stride]
        let reader = SyntaxUTF16Reader(source)
        var cursor = Int(checkpoint.lineStart)
        var state = checkpoint.entryState
        if cursor < target.location - target.location % Self.stride {
            cursor = Int(checkpoint.lineEnd)
            state = checkpoint.exitState
        }
        let prefix = max(0, target.location - cursor)
        let end = NSMaxRange(target)
        let paint: (SyntaxHighlightingColorRole, NSRange) -> Void = { role, range in
            let clipped = NSIntersectionRange(range, target)
            if clipped.length > 0 { emit(role, clipped) }
        }
        for page in target.location / Self.stride...(end - 1) / Self.stride {
            let base = page * Self.stride
            crossingLineColors[page]?.paint(from: max(0, target.location - base), to: min(Self.stride, end - base),
                                            base: base, emit: emit)
        }
        while cursor < end {
            let nextPage = cursor / Self.stride + 1
            if nextPage < checkpoints.count, checkpoints[nextPage].lineStart == cursor {
                let crossing = checkpoints[nextPage]
                cursor = Int(crossing.lineEnd)
                state = crossing.exitState
            } else {
                let line = source.lineRange(for: NSRange(location: cursor, length: 0))
                rules.scan(line, in: reader, state: &state, emit: paint)
                cursor = NSMaxRange(line)
            }
        }
        return prefix
    }

    private static func crossesPage(_ line: NSRange) -> Bool {
        line.location / stride != (NSMaxRange(line) - 1) / stride
    }

}

struct EditorSyntaxSnapshotID: Equatable, Sendable {
    let documentID: UUID
    let bufferRevision: UInt64
    let textLength: Int
}
