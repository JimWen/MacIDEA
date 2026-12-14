import Foundation
import MacIDEACoreContracts
import Testing
@testable import MacIDEA

@Suite("Sparse viewport syntax checkpoints")
struct SparseSyntaxIndexTests {
    @Test
    func megabyteSingleLineAndNestedCommentResumeWithinOnePage() throws {
        let rules = SparseSyntaxRules.generic(.init(profile: LanguageSyntaxProfile(
            languageID: "test", displayName: "Test", supportsNestedBlockComments: true, keywords: ["return"]
        ), enrichment: .init()))
        let source = ("/*outer /*inner" + String(repeating: "x", count: 1_048_576) + "*/ tail */ return") as NSString
        let target = source.range(of: "tail */ return")
        var index = SparseSyntaxIndex()
        try index.build(source: source, rules: rules)
        var seen: [SyntaxHighlightingColorRole: NSRange] = [:]
        let recovery = index.tokens(in: target, source: source, rules: rules) { seen[$0] = $1 }

        #expect(MemoryLayout<SparseSyntaxIndex.Checkpoint>.stride <= 16)
        #expect(index.checkpoints.count == (source.length + 4_095) / 4_096)
        #expect(recovery <= 4_096)
        #expect(seen[.comment] == source.range(of: "tail */"))
        #expect(seen[.keyword] == source.range(of: "return"))
    }

    @Test
    func editInsideMegabyteCommentRebuildsFromNearbyUTF16Offset() throws {
        let rules = SparseSyntaxRules.generic(.init(profile: LanguageSyntaxProfile(
            languageID: "test", displayName: "Test", keywords: ["return"]
        ), enrichment: .init()))
        let source = NSMutableString(string: "/*" + String(repeating: "x", count: 1_048_576))
        var index = SparseSyntaxIndex()
        try index.build(source: source, rules: rules)
        let edit = source.length - 67
        source.replaceCharacters(in: NSRange(location: edit, length: 0), with: "*/ return ")
        index.invalidate(from: edit)
        #expect(index.resumeOffset > 0)
        #expect(edit - index.resumeOffset <= 4_096)
        try index.build(source: source, rules: rules)
        let target = NSRange(location: edit + 3, length: 6)
        var colors: [SyntaxHighlightingColorRole] = []
        index.tokens(in: target, source: source, rules: rules) { role, _ in colors.append(role) }
        #expect(colors == [.keyword])
        var before: [SyntaxHighlightingColorRole] = []
        index.tokens(in: NSRange(location: edit - 8_192, length: 4), source: source, rules: rules) { role, _ in before.append(role) }
        #expect(before == [.comment])
    }

    @Test
    func yamlEditChangesScalarStateAcrossOffsetsWithoutNewlines() throws {
        let source = NSMutableString(string: String(repeating: "x: true\n", count: 800))
        let header = source.length
        source.append("body: |\n  ")
        source.append(String(repeating: "x", count: 1_048_576))
        source.append(" false\nactive: true\n")
        var index = SparseSyntaxIndex()
        try index.build(source: source, rules: .yaml)
        let target = source.range(of: "false")
        var roles: [SyntaxHighlightingColorRole] = []
        let before = index.tokens(in: target, source: source, rules: .yaml) { role, _ in roles.append(role) }
        #expect(before <= 4_096)
        #expect(roles == [.string])

        source.replaceCharacters(in: NSRange(location: header + 6, length: 1), with: "x")
        index.invalidate(from: header + 6)
        #expect(!index.checkpoints.isEmpty)
        try index.build(source: source, rules: .yaml)
        roles.removeAll()
        let after = index.tokens(in: target, source: source, rules: .yaml) { role, _ in roles.append(role) }
        #expect(after <= 4_096)
        #expect(roles == [.keyword])
    }

    @Test
    func editCompletingCustomCloserAcrossPageBoundaryEndsTheComment() throws {
        let rules = SparseSyntaxRules.generic(.init(profile: LanguageSyntaxProfile(
            languageID: "markup", displayName: "Markup", blockCommentStart: "<!--", blockCommentEnd: "-->",
            keywords: ["NOTE"]
        ), enrichment: .init()))
        let source = NSMutableString(string: "<!--" + String(repeating: "x", count: 4_091) + "--x NOTE")
        var index = SparseSyntaxIndex()
        try index.build(source: source, rules: rules)
        source.replaceCharacters(in: NSRange(location: 4_097, length: 1), with: ">")
        index.invalidate(from: 4_097)
        try index.build(source: source, rules: rules)
        var colors: [SyntaxHighlightingColorRole] = []
        index.tokens(in: source.range(of: "NOTE"), source: source, rules: rules) { role, _ in colors.append(role) }
        #expect(colors == [.keyword])
    }

    @Test
    func markdownInlineTicksEndAtParagraphAndFenceKeepsItsLength() throws {
        let rules = SparseSyntaxRules.generic(.init(profile: LanguageSyntaxProfile(
            languageID: "markdown", displayName: "Markdown", supportsBacktickMultilineStrings: true,
            blockCommentStart: "<!--", blockCommentEnd: "-->", keywords: ["NOTE"]
        ), enrichment: .init()))
        let source = ("dangling `tick\n\nNOTE\n````go\n```\n"
            + String(repeating: "x\n", count: 8_192) + "still fenced\n````\n`ok` NOTE") as NSString
        var index = SparseSyntaxIndex()
        try index.build(source: source, rules: rules)
        for (needle, expected) in [("NOTE", SyntaxHighlightingColorRole.keyword), ("still fenced", .string), ("`ok`", .string)] {
            let range = source.range(of: needle)
            var seen: [SyntaxHighlightingColorRole] = []
            let recovery = index.tokens(in: range, source: source, rules: rules) { role, _ in seen.append(role) }
            #expect(recovery <= 4_096)
            #expect(seen == [expected])
        }
    }
}
