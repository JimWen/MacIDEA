import Foundation
import MacIDEARustCore
import Testing
@testable import MacIDEA

@Suite("ADR-10 additive Rust Core FFI ABI v2")
struct RustCoreFFIV2Tests {
    @Test
    func swiftStructLayoutsMatchSharedFixtureBitForBit() throws {
        let repoRoot = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
        let fixtureURL = repoRoot.appendingPathComponent("shared/fixtures/ffi/abi-v2-layout.json")
        let data = try Data(contentsOf: fixtureURL)
        let root = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let structs = try #require(root["structs"] as? [String: [String: Any]])

        func verify<T>(
            _ name: String,
            type: T.Type,
            offsets: [(String, Int?)]
        ) throws {
            let entry = try #require(structs[name], "Missing fixture entry for \(name)")
            #expect(MemoryLayout<T>.size == (entry["size"] as? Int))
            #expect(MemoryLayout<T>.alignment == (entry["align"] as? Int))
            let expectedOffsets = try #require(entry["offsets"] as? [String: Int])
            #expect(expectedOffsets.count == offsets.count)
            for (field, actual) in offsets {
                #expect(actual == expectedOffsets[field], "\(name).\(field) offset mismatch")
            }
        }

        try verify("MacIdeaV2AbiInfo", type: MacIdeaV2AbiInfo.self, offsets: [
            ("abi_major", MemoryLayout<MacIdeaV2AbiInfo>.offset(of: \.abi_major)),
            ("abi_minor", MemoryLayout<MacIdeaV2AbiInfo>.offset(of: \.abi_minor)),
            ("capability_flags", MemoryLayout<MacIdeaV2AbiInfo>.offset(of: \.capability_flags)),
            ("max_open_handles", MemoryLayout<MacIdeaV2AbiInfo>.offset(of: \.max_open_handles)),
            ("reserved", MemoryLayout<MacIdeaV2AbiInfo>.offset(of: \.reserved)),
        ])
        try verify("MacIdeaV2ByteSlice", type: MacIdeaV2ByteSlice.self, offsets: [
            ("ptr", MemoryLayout<MacIdeaV2ByteSlice>.offset(of: \.ptr)),
            ("len", MemoryLayout<MacIdeaV2ByteSlice>.offset(of: \.len)),
        ])
        try verify("MacIdeaV2OwnedBytes", type: MacIdeaV2OwnedBytes.self, offsets: [
            ("ptr", MemoryLayout<MacIdeaV2OwnedBytes>.offset(of: \.ptr)),
            ("len", MemoryLayout<MacIdeaV2OwnedBytes>.offset(of: \.len)),
            ("cap", MemoryLayout<MacIdeaV2OwnedBytes>.offset(of: \.cap)),
        ])
        try verify("MacIdeaV2Error", type: MacIdeaV2Error.self, offsets: [
            ("status", MemoryLayout<MacIdeaV2Error>.offset(of: \.status)),
            ("reserved", MemoryLayout<MacIdeaV2Error>.offset(of: \.reserved)),
            ("message", MemoryLayout<MacIdeaV2Error>.offset(of: \.message)),
        ])
        try verify("MacIdeaV2TextEdit", type: MacIdeaV2TextEdit.self, offsets: [
            ("start_utf16", MemoryLayout<MacIdeaV2TextEdit>.offset(of: \.start_utf16)),
            ("end_utf16", MemoryLayout<MacIdeaV2TextEdit>.offset(of: \.end_utf16)),
            ("utf8_text", MemoryLayout<MacIdeaV2TextEdit>.offset(of: \.utf8_text)),
        ])
        try verify("MacIdeaV2LineEditResult", type: MacIdeaV2LineEditResult.self, offsets: [
            ("flags", MemoryLayout<MacIdeaV2LineEditResult>.offset(of: \.flags)),
            ("reserved", MemoryLayout<MacIdeaV2LineEditResult>.offset(of: \.reserved)),
            ("replaced_start_utf16", MemoryLayout<MacIdeaV2LineEditResult>.offset(of: \.replaced_start_utf16)),
            ("replaced_len_utf16", MemoryLayout<MacIdeaV2LineEditResult>.offset(of: \.replaced_len_utf16)),
            ("selection_start_utf16", MemoryLayout<MacIdeaV2LineEditResult>.offset(of: \.selection_start_utf16)),
            ("selection_len_utf16", MemoryLayout<MacIdeaV2LineEditResult>.offset(of: \.selection_len_utf16)),
            ("replacement_utf8", MemoryLayout<MacIdeaV2LineEditResult>.offset(of: \.replacement_utf8)),
        ])
        try verify("MacIdeaV2FoldRegion", type: MacIdeaV2FoldRegion.self, offsets: [
            ("start_line", MemoryLayout<MacIdeaV2FoldRegion>.offset(of: \.start_line)),
            ("end_line", MemoryLayout<MacIdeaV2FoldRegion>.offset(of: \.end_line)),
            ("kind", MemoryLayout<MacIdeaV2FoldRegion>.offset(of: \.kind)),
            ("flags", MemoryLayout<MacIdeaV2FoldRegion>.offset(of: \.flags)),
            ("reserved", MemoryLayout<MacIdeaV2FoldRegion>.offset(of: \.reserved)),
        ])
        try verify("MacIdeaV2DiffHunk", type: MacIdeaV2DiffHunk.self, offsets: [
            ("old_start_line", MemoryLayout<MacIdeaV2DiffHunk>.offset(of: \.old_start_line)),
            ("old_line_count", MemoryLayout<MacIdeaV2DiffHunk>.offset(of: \.old_line_count)),
            ("new_start_line", MemoryLayout<MacIdeaV2DiffHunk>.offset(of: \.new_start_line)),
            ("new_line_count", MemoryLayout<MacIdeaV2DiffHunk>.offset(of: \.new_line_count)),
            ("text_byte_offset", MemoryLayout<MacIdeaV2DiffHunk>.offset(of: \.text_byte_offset)),
            ("text_byte_len", MemoryLayout<MacIdeaV2DiffHunk>.offset(of: \.text_byte_len)),
        ])
    }

    @Test
    func statefulDocumentHandleSupportsEditsCASLineEditFoldsDiffAndRAII() throws {
        try #require(RustCoreV2Bridge.isAvailable, "Rust Core ABI v2 must be linked for FFI v2 tests")
        let info = RustCoreV2Bridge.abiInfo()
        #expect(info.abi_major == 2)
        #expect(info.abi_minor == 0)
        #expect(info.max_open_handles == 1024)

        let baseText = """
        package main

        func alpha() {
            println("a")
        }

        func beta() {
            println("b")
        }
        """ + "\n"

        let baseDoc = try RustCoreV2Bridge.openDocument(initialText: baseText, path: "main.go")
        let liveDoc = try RustCoreV2Bridge.openDocument(initialText: baseText, path: "main.go")
        defer {
            baseDoc.close()
            liveDoc.close()
        }

        // Line edit via warm handle matches stateless binary result identically.
        let docEdit = try #require(try liveDoc.lineEdit(.toggleLineComment(token: "//"), selection: NSRange(location: 30, length: 0)))
        let statelessEdit = try #require(try RustCoreV2Bridge.statelessLineEdit(.toggleLineComment(token: "//"), source: baseText, selection: NSRange(location: 30, length: 0)))
        #expect(docEdit == statelessEdit)

        // Fold regions return packed binary structs and honor maxRegions truncation flag.
        let allFolds = try liveDoc.foldRegions()
        #expect(allFolds.regions.count >= 2)
        #expect(!allFolds.truncated)
        let cappedFolds = try liveDoc.foldRegions(maxRegions: 1)
        #expect(cappedFolds.regions.count == 1)
        #expect(cappedFolds.truncated)

        // Stale revision rejected with .staleRevision.
        do {
            _ = try liveDoc.applyEdits(
                [RustCoreV2TextEdit(startUTF16: 0, endUTF16: 0, text: "// header\n")],
                expectedRevision: 999
            )
            Issue.record("Expected staleRevision error")
        } catch let error as RustCoreV2Error {
            if case .staleRevision = error {
                // expected
            } else {
                Issue.record("Unexpected error: \(error)")
            }
        }

        // Incremental edit advances revision and rejects UTF-16 surrogate pair splitting.
        let rev2 = try liveDoc.applyEdits([
            RustCoreV2TextEdit(startUTF16: 0, endUTF16: 0, text: "😀"),
        ])
        #expect(rev2 == 2)
        do {
            _ = try liveDoc.applyEdits([
                RustCoreV2TextEdit(startUTF16: 1, endUTF16: 1, text: "x"),
            ])
            Issue.record("Expected outOfRange error on surrogate pair split")
        } catch let error as RustCoreV2Error {
            if case .outOfRange = error {
                // expected
            } else {
                Issue.record("Unexpected error: \(error)")
            }
        }

        // Incremental diff against base handle returns exact 1 hunk matching stateless diff.
        let docDiff = try liveDoc.diffAgainstBase(baseDoc)
        #expect(docDiff.hunks.count == 1)
        #expect(!docDiff.truncated)
        let diffText = String(decoding: docDiff.textBlob, as: UTF8.self)
        #expect(diffText.contains("-package main\n"))
        #expect(diffText.contains("+😀package main\n"))

        let statelessDiff = try RustCoreV2Bridge.statelessDiff(
            oldText: baseText,
            newText: "😀" + baseText
        )
        #expect(statelessDiff == docDiff)

        // Bridge `editorLineEdit` routes seamlessly through v2 binary.
        let bridge = RustCoreBridge()
        let viaBridge = try #require(bridge.editorLineEdit(.toggleLineComment(token: "//"), source: baseText, selection: NSRange(location: 30, length: 0)))
        #expect(viaBridge == statelessEdit)
    }

    @Test
    func capabilityNegotiationAndMultiEditFlatBufferAndSizeBudget() throws {
        // Capability negotiation requires exact ABI major 2 and every requested capability bit.
        let fullCaps = UInt64(MACIDEA_V2_CAP_STATELESS_BIN)
            | UInt64(MACIDEA_V2_CAP_DOC_HANDLE)
            | UInt64(MACIDEA_V2_CAP_INCREMENTAL_DIFF)
        let validInfo = MacIdeaV2AbiInfo(
            abi_major: 2,
            abi_minor: 0,
            capability_flags: fullCaps,
            max_open_handles: 1024,
            reserved: 0
        )
        #expect(RustCoreV2Bridge.isCompatible(abiInfo: validInfo, requiredCapabilities: UInt64(MACIDEA_V2_CAP_STATELESS_BIN)))
        #expect(RustCoreV2Bridge.isCompatible(abiInfo: validInfo, requiredCapabilities: fullCaps))

        // Higher or lower ABI majors must be rejected to prevent breaking-ABI calls.
        let futureMajor = MacIdeaV2AbiInfo(
            abi_major: 3,
            abi_minor: 0,
            capability_flags: fullCaps,
            max_open_handles: 1024,
            reserved: 0
        )
        let unlinkedMajor = MacIdeaV2AbiInfo(
            abi_major: 0,
            abi_minor: 0,
            capability_flags: fullCaps,
            max_open_handles: 0,
            reserved: 0
        )
        #expect(!RustCoreV2Bridge.isCompatible(abiInfo: futureMajor, requiredCapabilities: 0))
        #expect(!RustCoreV2Bridge.isCompatible(abiInfo: unlinkedMajor, requiredCapabilities: 0))

        // Missing a capability bit rejects callers needing that capability.
        let noStateless = MacIdeaV2AbiInfo(
            abi_major: 2,
            abi_minor: 0,
            capability_flags: UInt64(MACIDEA_V2_CAP_DOC_HANDLE),
            max_open_handles: 1024,
            reserved: 0
        )
        #expect(!RustCoreV2Bridge.isCompatible(abiInfo: noStateless, requiredCapabilities: UInt64(MACIDEA_V2_CAP_STATELESS_BIN)))
        #expect(RustCoreV2Bridge.isCompatible(abiInfo: noStateless, requiredCapabilities: UInt64(MACIDEA_V2_CAP_DOC_HANDLE)))

        try #require(RustCoreV2Bridge.supportsDocHandle, "Rust Core ABI v2 must be linked")
        #expect(RustCoreV2Bridge.supportsStatelessBinary)
        #expect(RustCoreV2Bridge.supportsIncrementalDiff)

        // Multi-edit batch with empty, ASCII, and multi-byte UTF-8 payloads through flat buffer.
        let baseDoc = try RustCoreV2Bridge.openDocument(initialText: "alpha\nbeta\ngamma\n", path: "multi.txt")
        let editDoc = try RustCoreV2Bridge.openDocument(initialText: "alpha\nbeta\ngamma\n", path: "multi.txt")
        defer {
            baseDoc.close()
            editDoc.close()
        }
        let rev2 = try editDoc.applyEdits([
            RustCoreV2TextEdit(startUTF16: 0, endUTF16: 5, text: "🚀alpha"),
            RustCoreV2TextEdit(startUTF16: 8, endUTF16: 12, text: ""),
            RustCoreV2TextEdit(startUTF16: 8, endUTF16: 8, text: "中文beta"),
        ])
        #expect(rev2 == 2)
        let diff = try editDoc.diffAgainstBase(baseDoc)
        let diffStr = String(decoding: diff.textBlob, as: UTF8.self)
        #expect(diffStr.contains("+🚀alpha\n"))
        #expect(diffStr.contains("+中文beta\n"))

        // Opening a 20 MiB document is rejected cleanly with .limitExceeded.
        let oversized = String(repeating: "a", count: 20 * 1024 * 1024)
        do {
            let unexpected = try RustCoreV2Bridge.openDocument(initialText: oversized, path: "huge.txt")
            unexpected.close()
            Issue.record("Expected limitExceeded for 20 MiB document handle")
        } catch let error as RustCoreV2Error {
            if case .limitExceeded = error {
                // expected
            } else {
                Issue.record("Unexpected error: \(error)")
            }
        }
    }
}
