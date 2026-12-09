import CryptoKit
import Darwin
import Foundation
import Security

// MARK: - Statistics & JSON helpers

struct MetricSummary: Codable {
    let n: Int
    let p50_ms: Double
    let p95_ms: Double
    let p99_ms: Double
    let max_ms: Double
    let min_ms: Double
    let samples_ms: [Double]
}

func round4(_ value: Double) -> Double {
    (value * 10_000.0).rounded() / 10_000.0
}

func percentileNearestRank(_ sorted: [Double], _ p: Double) -> Double {
    let n = sorted.count
    precondition(n > 0)
    if p == 0.5 {
        let mid = n / 2
        return n % 2 == 1 ? sorted[mid] : (sorted[mid - 1] + sorted[mid]) / 2.0
    }
    let idx = min(n - 1, max(0, Int(ceil(Double(n) * p)) - 1))
    return sorted[idx]
}

func summarize(_ samples: [Double]) -> MetricSummary {
    precondition(samples.count >= 100, "Microbenchmark requires N >= 100, got \(samples.count)")
    let sorted = samples.sorted()
    return MetricSummary(
        n: samples.count,
        p50_ms: round4(percentileNearestRank(sorted, 0.50)),
        p95_ms: round4(percentileNearestRank(sorted, 0.95)),
        p99_ms: round4(percentileNearestRank(sorted, 0.99)),
        max_ms: round4(sorted.last ?? 0),
        min_ms: round4(sorted.first ?? 0),
        samples_ms: samples.map(round4)
    )
}

func durationMs(_ d: Duration) -> Double {
    let comps = d.components
    return Double(comps.seconds) * 1000.0 + Double(comps.attoseconds) / 1e15
}

func sha256Hex(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

// MARK: - Deterministic 2.653 MiB / 126,002-line Go fixture

func makeGoFixture() -> (oldText: String, newText: String, bytes: Int, lines: Int, sha256: String) {
    var oldParts: [String] = []
    oldParts.reserveCapacity(21_001)
    oldParts.append("package bench\n\n")
    for i in 0..<21_000 {
        oldParts.append(
            "func ComputeMetric_\(i)(input int, scale float64) float64 {\n"
            + "\tif input <= 0 {\n"
            + "\t\treturn 0.0\n"
            + "\t}\n"
            + "\treturn float64(input) * scale + 1.0\n"
            + "}\n"
        )
    }
    let oldText = oldParts.joined()
    var newParts = oldParts
    newParts[10_000] = newParts[10_000].replacingOccurrences(of: "+ 1.0", with: "+ 2.5")
    newParts[10_001] = newParts[10_001].replacingOccurrences(of: "return 0.0", with: "return -1.0")
    let newText = newParts.joined()
    let data = Data(oldText.utf8)
    let lineCount = data.reduce(0) { $0 + ($1 == 0x0A ? 1 : 0) }
    return (oldText, newText, data.count, lineCount, sha256Hex(data))
}

// MARK: - Layer A: Static-linked Swift <-> Rust Core C-ABI

struct FFICaseResult: Codable {
    let req_bytes: Int?
    let resp_bytes: Int
    let encode_ms: MetricSummary?
    let ffi_ms: MetricSummary
    let decode_ms: MetricSummary?
    let total_swift_ms: MetricSummary
}

struct FFISuiteResult: Codable {
    let fixture_bytes: Int
    let fixture_mib: Double
    let fixture_lines: Int
    let fixture_sha256: String
    let cases: [String: FFICaseResult]
}

func callCoreJSON(_ payloadData: Data) -> (ffiMs: Double, respData: Data) {
    let clock = ContinuousClock()
    var reqBytes = [CChar](repeating: 0, count: payloadData.count + 1)
    payloadData.withUnsafeBytes { raw in
        _ = memcpy(&reqBytes, raw.baseAddress, payloadData.count)
    }
    let t0 = clock.now
    guard let ptr = macidea_core_execute_json(&reqBytes) else {
        fatalError("macidea_core_execute_json returned nil")
    }
    let respLen = strlen(ptr)
    let respData = Data(bytes: ptr, count: respLen)
    macidea_core_free_string(ptr)
    let elapsed = durationMs(clock.now - t0)
    return (elapsed, respData)
}

func runCoreJSONCase(
    samples n: Int,
    warmup: Int,
    requestObject: [String: Any]
) -> FFICaseResult {
    let clock = ContinuousClock()
    func once() -> (Double, Double, Double, Int, Int) {
        let t0 = clock.now
        let reqData = try! JSONSerialization.data(withJSONObject: requestObject, options: [])
        let t1 = clock.now
        let (ffiMs, respData) = callCoreJSON(reqData)
        let t2 = clock.now
        let parsed = try! JSONSerialization.jsonObject(with: respData, options: []) as! [String: Any]
        guard (parsed["ok"] as? Bool) == true else {
            fatalError("Rust core call failed: \(String(decoding: respData, as: UTF8.self).prefix(300))")
        }
        let t3 = clock.now
        return (durationMs(t1 - t0), ffiMs, durationMs(t3 - t2), reqData.count, respData.count)
    }
    for _ in 0..<warmup { _ = once() }
    var encS: [Double] = [], ffiS: [Double] = [], decS: [Double] = [], totS: [Double] = []
    encS.reserveCapacity(n); ffiS.reserveCapacity(n); decS.reserveCapacity(n); totS.reserveCapacity(n)
    var lastReq = 0, lastResp = 0
    for _ in 0..<n {
        let (e, f, d, rb, rpb) = once()
        encS.append(e); ffiS.append(f); decS.append(d); totS.append(e + f + d)
        lastReq = rb; lastResp = rpb
    }
    return FFICaseResult(
        req_bytes: lastReq,
        resp_bytes: lastResp,
        encode_ms: summarize(encS),
        ffi_ms: summarize(ffiS),
        decode_ms: summarize(decS),
        total_swift_ms: summarize(totS)
    )
}

func runFFIBench() -> FFISuiteResult {
    let fixture = makeGoFixture()
    var cases: [String: FFICaseResult] = [:]

    cases["core.ping"] = runCoreJSONCase(
        samples: 200, warmup: 10,
        requestObject: ["id": "ping", "command": "core.ping", "payload": [:]]
    )
    cases["editor.lineEdit"] = runCoreJSONCase(
        samples: 100, warmup: 5,
        requestObject: [
            "id": "le", "command": "editor.lineEdit",
            "payload": [
                "operation": "toggleLineComment",
                "source": fixture.oldText,
                "selectionStart": 500,
                "selectionLength": 0,
                "commentToken": "//",
            ],
        ]
    )
    cases["editor.foldRegions"] = runCoreJSONCase(
        samples: 100, warmup: 3,
        requestObject: [
            "id": "fr", "command": "editor.foldRegions",
            "payload": ["path": "bench.go", "source": fixture.oldText],
        ]
    )
    cases["editor.compute_diff"] = runCoreJSONCase(
        samples: 100, warmup: 3,
        requestObject: [
            "id": "cd", "command": "editor.compute_diff",
            "payload": [
                "oldText": fixture.oldText,
                "newText": fixture.newText,
                "includeIntraline": true,
            ],
        ]
    )

    // Stateful handle vdoc_read_lines(60 lines) on the exact same 2.653 MiB fixture
    let tmpURL = FileManager.default.temporaryDirectory
        .appendingPathComponent("macidea-ffi-bench-\(UUID().uuidString).go")
    try! fixture.oldText.write(to: tmpURL, atomically: true, encoding: .utf8)
    defer { try? FileManager.default.removeItem(at: tmpURL) }

    let openPtr = tmpURL.path.withCString { macidea_vdoc_open($0) }!
    let openData = Data(bytes: openPtr, count: strlen(openPtr))
    macidea_core_free_string(openPtr)
    let openJSON = try! JSONSerialization.jsonObject(with: openData) as! [String: Any]
    guard (openJSON["ok"] as? Bool) == true,
          let dataObj = openJSON["data"] as? [String: Any],
          let handleNum = dataObj["handle"] as? NSNumber else {
        fatalError("macidea_vdoc_open failed")
    }
    let handle = handleNum.uint64Value
    defer { _ = macidea_vdoc_close(handle) }

    for _ in 0..<10 {
        let p = macidea_vdoc_read_lines(handle, 60_000, 60, 512)!
        macidea_core_free_string(p)
    }
    let clock = ContinuousClock()
    var vFfi: [Double] = [], vDec: [Double] = [], vTot: [Double] = []
    var lastRespLen = 0
    for _ in 0..<100 {
        let t0 = clock.now
        let p = macidea_vdoc_read_lines(handle, 60_000, 60, 512)!
        let len = strlen(p)
        let bytes = Data(bytes: p, count: len)
        macidea_core_free_string(p)
        let t1 = clock.now
        let obj = try! JSONSerialization.jsonObject(with: bytes) as! [String: Any]
        guard (obj["ok"] as? Bool) == true else { fatalError("vdoc_read_lines failed") }
        let t2 = clock.now
        lastRespLen = len
        let f = durationMs(t1 - t0)
        let d = durationMs(t2 - t1)
        vFfi.append(f); vDec.append(d); vTot.append(f + d)
    }
    cases["macidea_vdoc_read_lines_60lines"] = FFICaseResult(
        req_bytes: nil,
        resp_bytes: lastRespLen,
        encode_ms: nil,
        ffi_ms: summarize(vFfi),
        decode_ms: summarize(vDec),
        total_swift_ms: summarize(vTot)
    )

    // ABI v2 binary stateless + stateful document handle benchmarks (ADR-10)
    let abiInfo = macidea_core_v2_abi_info()
    if abiInfo.abi_major == MACIDEA_CORE_V2_ABI_MAJOR {
        let caps = abiInfo.capability_flags
        let hasStateless = (caps & UInt64(MACIDEA_V2_CAP_STATELESS_BIN)) == UInt64(MACIDEA_V2_CAP_STATELESS_BIN)
        let hasDocHandle = (caps & UInt64(MACIDEA_V2_CAP_DOC_HANDLE)) == UInt64(MACIDEA_V2_CAP_DOC_HANDLE)
        let hasIncrementalDiff = (caps & UInt64(MACIDEA_V2_CAP_INCREMENTAL_DIFF)) == UInt64(MACIDEA_V2_CAP_INCREMENTAL_DIFF)
        let oldBytes = Array(fixture.oldText.utf8)
        let newBytes = Array(fixture.newText.utf8)
        let pathBytes = Array("bench.go".utf8)
        let tokBytes = Array("//".utf8)

        // 1. v2 stateless_line_edit (zero JSON)
        if hasStateless {
            var ffiS: [Double] = [], totS: [Double] = []
            var respLen = 0
            oldBytes.withUnsafeBufferPointer { srcBuf in
                tokBytes.withUnsafeBufferPointer { tokBuf in
                    let srcSlice = MacIdeaV2ByteSlice(ptr: srcBuf.baseAddress, len: srcBuf.count)
                    let tokSlice = MacIdeaV2ByteSlice(ptr: tokBuf.baseAddress, len: tokBuf.count)
                    for i in 0..<105 {
                        var res = MacIdeaV2LineEditResult()
                        var err = MacIdeaV2Error()
                        let t0 = clock.now
                        let rc = macidea_core_v2_stateless_line_edit(srcSlice, 0, 500, 0, tokSlice, &res, &err)
                        precondition(rc == Int32(MACIDEA_V2_OK.rawValue))
                        let t1 = clock.now
                        let str = res.replacement_utf8.ptr.map {
                            String(decoding: UnsafeBufferPointer(start: $0, count: res.replacement_utf8.len), as: UTF8.self)
                        } ?? ""
                        precondition(!str.isEmpty)
                        respLen = res.replacement_utf8.len
                        macidea_core_v2_free_bytes(res.replacement_utf8)
                        macidea_core_v2_free_error(&err)
                        let t2 = clock.now
                        if i >= 5 {
                            ffiS.append(durationMs(t1 - t0))
                            totS.append(durationMs(t2 - t0))
                        }
                    }
                }
            }
            cases["v2.stateless_line_edit"] = FFICaseResult(
                req_bytes: oldBytes.count,
                resp_bytes: respLen,
                encode_ms: nil,
                ffi_ms: summarize(ffiS),
                decode_ms: nil,
                total_swift_ms: summarize(totS)
            )
        }

        // Open warm base + edited document handles when CAP_DOC_HANDLE is advertised
        if hasDocHandle {
            var baseHandle: UInt64 = 0, baseRev: UInt64 = 0
            var liveHandle: UInt64 = 0, liveRev: UInt64 = 0
            var openErr = MacIdeaV2Error()
            oldBytes.withUnsafeBufferPointer { b1 in
                pathBytes.withUnsafeBufferPointer { pb in
                    let rc = macidea_core_v2_doc_open(
                        MacIdeaV2ByteSlice(ptr: b1.baseAddress, len: b1.count),
                        MacIdeaV2ByteSlice(ptr: pb.baseAddress, len: pb.count),
                        &baseHandle, &baseRev, &openErr
                    )
                    precondition(rc == Int32(MACIDEA_V2_OK.rawValue))
                }
            }
            newBytes.withUnsafeBufferPointer { b2 in
                pathBytes.withUnsafeBufferPointer { pb in
                    let rc = macidea_core_v2_doc_open(
                        MacIdeaV2ByteSlice(ptr: b2.baseAddress, len: b2.count),
                        MacIdeaV2ByteSlice(ptr: pb.baseAddress, len: pb.count),
                        &liveHandle, &liveRev, &openErr
                    )
                    precondition(rc == Int32(MACIDEA_V2_OK.rawValue))
                }
            }
            macidea_core_v2_free_error(&openErr)
            defer {
                _ = macidea_core_v2_doc_close(baseHandle)
                _ = macidea_core_v2_doc_close(liveHandle)
            }

            // 2. v2 doc_line_edit (O(log N + local window) on warm 2.65 MiB handle)
            do {
                var ffiS: [Double] = [], totS: [Double] = []
                var respLen = 0
                tokBytes.withUnsafeBufferPointer { tokBuf in
                    let tokSlice = MacIdeaV2ByteSlice(ptr: tokBuf.baseAddress, len: tokBuf.count)
                    for i in 0..<110 {
                        var res = MacIdeaV2LineEditResult()
                        var err = MacIdeaV2Error()
                        let t0 = clock.now
                        let rc = macidea_core_v2_doc_line_edit(baseHandle, baseRev, 0, 500, 0, tokSlice, &res, &err)
                        precondition(rc == Int32(MACIDEA_V2_OK.rawValue))
                        let t1 = clock.now
                        respLen = res.replacement_utf8.len
                        _ = res.replacement_utf8.ptr.map {
                            String(decoding: UnsafeBufferPointer(start: $0, count: res.replacement_utf8.len), as: UTF8.self)
                        }
                        macidea_core_v2_free_bytes(res.replacement_utf8)
                        macidea_core_v2_free_error(&err)
                        let t2 = clock.now
                        if i >= 10 {
                            ffiS.append(durationMs(t1 - t0))
                            totS.append(durationMs(t2 - t0))
                        }
                    }
                }
                cases["v2.doc_line_edit"] = FFICaseResult(
                    req_bytes: 0,
                    resp_bytes: respLen,
                    encode_ms: nil,
                    ffi_ms: summarize(ffiS),
                    decode_ms: nil,
                    total_swift_ms: summarize(totS)
                )
            }

            // 3. v2 doc_fold_regions (warm revision-cached binary packed structs)
            do {
                var ffiS: [Double] = [], totS: [Double] = []
                var respLen = 0
                for i in 0..<105 {
                    var packed = MacIdeaV2OwnedBytes()
                    var flags: UInt32 = 0
                    var err = MacIdeaV2Error()
                    let t0 = clock.now
                    let rc = macidea_core_v2_doc_fold_regions(baseHandle, baseRev, 0, &packed, &flags, &err)
                    precondition(rc == Int32(MACIDEA_V2_OK.rawValue))
                    let t1 = clock.now
                    respLen = packed.len
                    macidea_core_v2_free_bytes(packed)
                    macidea_core_v2_free_error(&err)
                    let t2 = clock.now
                    if i >= 5 {
                        ffiS.append(durationMs(t1 - t0))
                        totS.append(durationMs(t2 - t0))
                    }
                }
                cases["v2.doc_fold_regions_warm"] = FFICaseResult(
                    req_bytes: 0,
                    resp_bytes: respLen,
                    encode_ms: nil,
                    ffi_ms: summarize(ffiS),
                    decode_ms: nil,
                    total_swift_ms: summarize(totS)
                )
            }

            // 4. v2 doc_diff_against_base (warm handles, chunk-level Rope trim + packed hunks)
            if hasIncrementalDiff {
                var ffiS: [Double] = [], totS: [Double] = []
                var respLen = 0
                for i in 0..<105 {
                    var packed = MacIdeaV2OwnedBytes()
                    var blob = MacIdeaV2OwnedBytes()
                    var flags: UInt32 = 0
                    var err = MacIdeaV2Error()
                    let t0 = clock.now
                    let rc = macidea_core_v2_doc_diff_against_base(liveHandle, baseHandle, 0, &packed, &blob, &flags, &err)
                    precondition(rc == Int32(MACIDEA_V2_OK.rawValue))
                    let t1 = clock.now
                    respLen = packed.len + blob.len
                    macidea_core_v2_free_bytes(packed)
                    macidea_core_v2_free_bytes(blob)
                    macidea_core_v2_free_error(&err)
                    let t2 = clock.now
                    if i >= 5 {
                        ffiS.append(durationMs(t1 - t0))
                        totS.append(durationMs(t2 - t0))
                    }
                }
                cases["v2.doc_diff_against_base"] = FFICaseResult(
                    req_bytes: 0,
                    resp_bytes: respLen,
                    encode_ms: nil,
                    ffi_ms: summarize(ffiS),
                    decode_ms: nil,
                    total_swift_ms: summarize(totS)
                )
            }
        }
    }

    return FFISuiteResult(
        fixture_bytes: fixture.bytes,
        fixture_mib: (Double(fixture.bytes) / (1024.0 * 1024.0) * 1000.0).rounded() / 1000.0,
        fixture_lines: fixture.lines,
        fixture_sha256: fixture.sha256,
        cases: cases
    )
}

// MARK: - Layer B: Swift In-Process Security.framework SecStaticCodeCheckValidity

struct SecurityBenchResult: Codable {
    let app_path: String
    let targets: [String]
    let seq_6targets_with_host_reopen_ms: MetricSummary
    let par_6targets_cached_host_ms: MetricSummary
    let par_5bundles_cached_host_lazy_sidecar_ms: MetricSummary
    let http_sidecar_with_host_reopen_ms: MetricSummary?
    let http_sidecar_cached_host_ms: MetricSummary?
}

func verifyCodeObject(target: URL, hostApp: URL, reopenHost: Bool) {
    let flags = SecCSFlags(rawValue: UInt32(kSecCSCheckAllArchitectures | kSecCSStrictValidate))
    var code: SecStaticCode?
    precondition(SecStaticCodeCreateWithPath(target as CFURL, [], &code) == errSecSuccess)
    precondition(SecStaticCodeCheckValidity(code!, flags, nil) == errSecSuccess)
    var info: CFDictionary?
    precondition(SecCodeCopySigningInformation(code!, [], &info) == errSecSuccess)
    if reopenHost {
        var hostCode: SecStaticCode?
        precondition(SecStaticCodeCreateWithPath(hostApp as CFURL, [], &hostCode) == errSecSuccess)
        var hostInfo: CFDictionary?
        precondition(SecCodeCopySigningInformation(hostCode!, [], &hostInfo) == errSecSuccess)
    }
}

func runSecurityBench(appPath: String) -> SecurityBenchResult? {
    let appURL = URL(fileURLWithPath: appPath)
    let pluginsDir = appURL.appendingPathComponent("Contents/Resources/OfficialPlugins")
    guard FileManager.default.fileExists(atPath: pluginsDir.path) else { return nil }

    let enumerator = FileManager.default.enumerator(at: pluginsDir, includingPropertiesForKeys: nil)!
    var bundles: [URL] = []
    var sidecars: [URL] = []
    for case let item as URL in enumerator {
        if item.pathExtension == "bundle" {
            bundles.append(item)
            enumerator.skipDescendants()
        } else if item.lastPathComponent == "macidea-http-sidecar" {
            sidecars.append(item)
        }
    }
    bundles.sort { $0.path < $1.path }
    sidecars.sort { $0.path < $1.path }
    let allTargets = bundles + sidecars
    guard !allTargets.isEmpty else { return nil }

    for t in allTargets { verifyCodeObject(target: t, hostApp: appURL, reopenHost: true) }

    let clock = ContinuousClock()
    var seq6: [Double] = [], par6: [Double] = [], par5: [Double] = []
    let queue = DispatchQueue(label: "bench.sec", attributes: .concurrent)

    for _ in 0..<100 {
        let t0 = clock.now
        for t in allTargets { verifyCodeObject(target: t, hostApp: appURL, reopenHost: true) }
        seq6.append(durationMs(clock.now - t0))
    }
    for _ in 0..<100 {
        let t0 = clock.now
        let group = DispatchGroup()
        for t in allTargets {
            group.enter()
            queue.async { verifyCodeObject(target: t, hostApp: appURL, reopenHost: false); group.leave() }
        }
        guard group.wait(timeout: .now() + .seconds(30)) == .success else {
            fputs("Security par6 verification timed out\n", stderr); exit(1)
        }
        par6.append(durationMs(clock.now - t0))
    }
    for _ in 0..<100 {
        let t0 = clock.now
        let group = DispatchGroup()
        for t in bundles {
            group.enter()
            queue.async { verifyCodeObject(target: t, hostApp: appURL, reopenHost: false); group.leave() }
        }
        guard group.wait(timeout: .now() + .seconds(30)) == .success else {
            fputs("Security par5 verification timed out\n", stderr); exit(1)
        }
        par5.append(durationMs(clock.now - t0))
    }

    var sidecarWith: MetricSummary? = nil
    var sidecarCached: MetricSummary? = nil
    if let sc = sidecars.first {
        var s1: [Double] = [], s2: [Double] = []
        for _ in 0..<100 {
            let t0 = clock.now; verifyCodeObject(target: sc, hostApp: appURL, reopenHost: true); s1.append(durationMs(clock.now - t0))
        }
        for _ in 0..<100 {
            let t0 = clock.now; verifyCodeObject(target: sc, hostApp: appURL, reopenHost: false); s2.append(durationMs(clock.now - t0))
        }
        sidecarWith = summarize(s1)
        sidecarCached = summarize(s2)
    }

    return SecurityBenchResult(
        app_path: appPath,
        targets: allTargets.map { $0.path.replacingOccurrences(of: appURL.path + "/", with: "") },
        seq_6targets_with_host_reopen_ms: summarize(seq6),
        par_6targets_cached_host_ms: summarize(par6),
        par_5bundles_cached_host_lazy_sidecar_ms: summarize(par5),
        http_sidecar_with_host_reopen_ms: sidecarWith,
        http_sidecar_cached_host_ms: sidecarCached
    )
}

// MARK: - Layer B: Swift Process E2E -> macidea-db-sidecar (One-Shot vs --serve)

struct SidecarE2EResult: Codable {
    let executable: String
    let executable_sha256: String
    let oneshot_ms: MetricSummary
    let serve_ms: MetricSummary?
    let serve_supported: Bool
}

func waitBounded(_ proc: Process, timeoutSeconds: Double = 5.0) {
    let deadline = ContinuousClock.now + .milliseconds(Int(timeoutSeconds * 1000))
    while proc.isRunning && ContinuousClock.now < deadline {
        Thread.sleep(forTimeInterval: 0.005)
    }
    if proc.isRunning {
        proc.terminate()
        let killDeadline = ContinuousClock.now + .seconds(1)
        while proc.isRunning && ContinuousClock.now < killDeadline {
            Thread.sleep(forTimeInterval: 0.005)
        }
        if proc.isRunning {
            Darwin.kill(proc.processIdentifier, SIGKILL)
        }
    }
    proc.waitUntilExit()
}

func runOneShotProcess(executable: URL, args: [String] = [], stdinData: Data, timeoutMs: Int32 = 15_000) -> (exitCode: Int32, stdout: Data) {
    let proc = Process()
    proc.executableURL = executable
    proc.arguments = args
    let inPipe = Pipe()
    let outPipe = Pipe()
    proc.standardInput = inPipe
    proc.standardOutput = outPipe
    proc.standardError = FileHandle.nullDevice
    try! proc.run()
    defer {
        if proc.isRunning {
            waitBounded(proc, timeoutSeconds: 1.0)
        }
    }
    inPipe.fileHandleForWriting.write(stdinData)
    try? inPipe.fileHandleForWriting.close()

    var output = Data()
    let fd = outPipe.fileHandleForReading.fileDescriptor
    let deadline = ContinuousClock.now + .milliseconds(Int(timeoutMs))
    var chunk = [UInt8](repeating: 0, count: 8192)
    while true {
        let remainingMs = max(1, Int32(durationMs(deadline - ContinuousClock.now)))
        if ContinuousClock.now >= deadline {
            waitBounded(proc, timeoutSeconds: 0.5)
            return (-1, output)
        }
        var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        let rc = Darwin.poll(&pfd, 1, min(remainingMs, 250))
        if rc > 0 {
            let n = Darwin.read(fd, &chunk, chunk.count)
            if n <= 0 { break }
            output.append(contentsOf: chunk[..<n])
        } else if rc == 0 && !proc.isRunning {
            let n = Darwin.read(fd, &chunk, chunk.count)
            if n > 0 { output.append(contentsOf: chunk[..<n]) }
            break
        }
    }
    waitBounded(proc, timeoutSeconds: 2.0)
    return (proc.terminationStatus, output)
}

func readLine(from handle: FileHandle, buffer: inout Data, timeoutMs: Int32 = 10_000) -> Data? {
    let fd = handle.fileDescriptor
    while true {
        if let nl = buffer.firstIndex(of: 0x0A) {
            let line = buffer[..<nl]
            buffer.removeSubrange(...nl)
            return Data(line)
        }
        var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        let rc = Darwin.poll(&pfd, 1, timeoutMs)
        if rc <= 0 { return nil }
        var chunk = [UInt8](repeating: 0, count: 8192)
        let n = Darwin.read(fd, &chunk, chunk.count)
        if n <= 0 { return nil }
        buffer.append(contentsOf: chunk[..<n])
    }
}

func runDBSidecarBench(executablePath: String) -> SidecarE2EResult? {
    let execURL = URL(fileURLWithPath: executablePath)
    guard FileManager.default.isExecutableFile(atPath: execURL.path) else { return nil }

    // Create deterministic 1,000-row SQLite DB via sqlite3
    let dbURL = FileManager.default.temporaryDirectory.appendingPathComponent("macidea-db-bench-\(UUID().uuidString).sqlite")
    defer { try? FileManager.default.removeItem(at: dbURL) }
    var sql = "CREATE TABLE items (id INTEGER PRIMARY KEY, grp INTEGER, val TEXT); BEGIN;"
    for i in 1...1000 {
        sql += "INSERT INTO items VALUES (\(i), \(i % 10), 'row-\(i)');"
    }
    sql += "COMMIT;"
    let initRes = runOneShotProcess(executable: URL(fileURLWithPath: "/usr/bin/sqlite3"), args: [dbURL.path], stdinData: Data(sql.utf8))
    precondition(initRes.exitCode == 0, "sqlite3 fixture setup failed")

    func makeReq(id: String) -> Data {
        let obj: [String: Any] = [
            "id": id,
            "method": "query",
            "params": [
                "connection": [
                    "kind": "sqlite",
                    "path": dbURL.path,
                    "readOnly": true,
                ],
                "sql": "SELECT grp, COUNT(*) AS cnt FROM items GROUP BY grp ORDER BY grp",
                "limit": 100,
            ],
        ]
        return try! JSONSerialization.data(withJSONObject: obj)
    }

    let clock = ContinuousClock()
    // Warmup + One-shot (N = 100)
    for w in 0..<3 {
        let r = runOneShotProcess(executable: execURL, stdinData: makeReq(id: "w-\(w)"))
        if r.exitCode != 0 {
            fputs("DB one-shot warmup failed (\(r.exitCode)): \(String(decoding: r.stdout, as: UTF8.self))\n", stderr)
            exit(1)
        }
    }
    var oneShot: [Double] = []
    for i in 0..<100 {
        let req = makeReq(id: "os-\(i)")
        let t0 = clock.now
        let r = runOneShotProcess(executable: execURL, stdinData: req)
        let obj = try! JSONSerialization.jsonObject(with: r.stdout) as! [String: Any]
        precondition(r.exitCode == 0 && (obj["ok"] as? Bool) == true)
        oneShot.append(durationMs(clock.now - t0))
    }

    // Persistent --serve NDJSON (N = 100) with guaranteed defer cleanup
    let proc = Process()
    proc.executableURL = execURL
    proc.arguments = ["--serve"]
    let inPipe = Pipe()
    let outPipe = Pipe()
    proc.standardInput = inPipe
    proc.standardOutput = outPipe
    proc.standardError = FileHandle.nullDevice
    try! proc.run()
    defer {
        try? inPipe.fileHandleForWriting.close()
        waitBounded(proc, timeoutSeconds: 2.0)
    }
    var readBuf = Data()
    for w in 0..<5 {
        var line = makeReq(id: "sw-\(w)")
        line.append(0x0A)
        inPipe.fileHandleForWriting.write(line)
        guard let resp = readLine(from: outPipe.fileHandleForReading, buffer: &readBuf, timeoutMs: 10_000),
              let obj = try? JSONSerialization.jsonObject(with: resp) as? [String: Any],
              (obj["ok"] as? Bool) == true else {
            fputs("DB --serve warmup \(w) failed\n", stderr); return nil
        }
    }
    var serveSamples: [Double] = []
    for i in 0..<100 {
        var line = makeReq(id: "sv-\(i)")
        line.append(0x0A)
        let t0 = clock.now
        inPipe.fileHandleForWriting.write(line)
        guard let resp = readLine(from: outPipe.fileHandleForReading, buffer: &readBuf, timeoutMs: 10_000),
              let obj = try? JSONSerialization.jsonObject(with: resp) as? [String: Any],
              (obj["ok"] as? Bool) == true else {
            fputs("DB --serve sample \(i) failed\n", stderr); return nil
        }
        serveSamples.append(durationMs(clock.now - t0))
    }
    let shutdown = Data("{\"id\":\"bye\",\"method\":\"shutdown\",\"params\":{}}\n".utf8)
    inPipe.fileHandleForWriting.write(shutdown)
    _ = readLine(from: outPipe.fileHandleForReading, buffer: &readBuf, timeoutMs: 2_000)

    let binData = try! Data(contentsOf: execURL)
    return SidecarE2EResult(
        executable: execURL.path,
        executable_sha256: sha256Hex(binData),
        oneshot_ms: summarize(oneShot),
        serve_ms: summarize(serveSamples),
        serve_supported: true
    )
}

// MARK: - Layer B: Swift Process E2E -> macidea-http-sidecar (Loopback Server)

final class LoopbackHTTPServer: @unchecked Sendable {
    private let listenFD: Int32
    let port: UInt16
    private var running = true
    private let thread: Thread

    init() {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        precondition(fd >= 0)
        var reuse: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        let bindRC = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        precondition(bindRC == 0)
        precondition(Darwin.listen(fd, 128) == 0)
        var boundAddr = sockaddr_in()
        var addrLen = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &boundAddr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.getsockname(fd, $0, &addrLen)
            }
        }
        self.listenFD = fd
        self.port = UInt16(bigEndian: boundAddr.sin_port)
        let body = "{\"ok\":true,\"payload\":\"bench-http-loopback\"}"
        let responseBytes = Array(("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: \(body.utf8.count)\r\nConnection: keep-alive\r\n\r\n" + body).utf8)

        let boxFD = fd
        self.thread = Thread {
            var buf = [UInt8](repeating: 0, count: 4096)
            while true {
                var clientAddr = sockaddr_in()
                var clientLen = socklen_t(MemoryLayout<sockaddr_in>.size)
                let cfd = withUnsafeMutablePointer(to: &clientAddr) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        Darwin.accept(boxFD, $0, &clientLen)
                    }
                }
                if cfd < 0 { break }
                // Handle HTTP/1.1 keep-alive requests on this connection
                while true {
                    let n = Darwin.read(cfd, &buf, buf.count)
                    if n <= 0 { break }
                    _ = responseBytes.withUnsafeBytes { ptr in
                        Darwin.write(cfd, ptr.baseAddress, responseBytes.count)
                    }
                }
                Darwin.close(cfd)
            }
        }
        self.thread.start()
    }

    func stop() {
        running = false
        Darwin.shutdown(listenFD, SHUT_RDWR)
        Darwin.close(listenFD)
    }
}

func runHTTPSidecarBench(executablePath: String, hostAppPath: String?) -> SidecarE2EResult? {
    let execURL = URL(fileURLWithPath: executablePath)
    guard FileManager.default.isExecutableFile(atPath: execURL.path) else { return nil }
    let hostURL = hostAppPath.map { URL(fileURLWithPath: $0) }
    let server = LoopbackHTTPServer()
    defer { server.stop() }

    let urlString = "http://127.0.0.1:\(server.port)/ping"
    let oneShotPayload: [String: Any] = [
        "command": "execute",
        "request": [
            "request": [
                "method": "GET",
                "url": urlString,
                "headers": [] as [[String: Any]],
                "timeoutMs": 5000,
            ],
        ],
    ]
    let oneShotData = try! JSONSerialization.data(withJSONObject: oneShotPayload)

    let clock = ContinuousClock()
    for _ in 0..<3 {
        let r = runOneShotProcess(executable: execURL, stdinData: oneShotData)
        if r.exitCode != 0 {
            fputs("http-sidecar one-shot failed (\(r.exitCode)): \(String(decoding: r.stdout, as: UTF8.self))\n", stderr)
            exit(1)
        }
    }
    var oneShot: [Double] = []
    for _ in 0..<100 {
        let t0 = clock.now
        if let hostURL {
            verifyCodeObject(target: execURL, hostApp: hostURL, reopenHost: true)
        }
        let r = runOneShotProcess(executable: execURL, stdinData: oneShotData)
        let obj = try! JSONSerialization.jsonObject(with: r.stdout) as! [String: Any]
        precondition(r.exitCode == 0 && (obj["ok"] as? Bool) == true)
        oneShot.append(durationMs(clock.now - t0))
    }

    // Probe persistent --serve mode (enabled in Track 2 / ADR-9)
    var serveSamples: [Double]? = nil
    var serveSupported = false
    let probe = Process()
    probe.executableURL = execURL
    probe.arguments = ["--serve"]
    let inPipe = Pipe()
    let outPipe = Pipe()
    probe.standardInput = inPipe
    probe.standardOutput = outPipe
    probe.standardError = FileHandle.nullDevice
    if (try? probe.run()) != nil {
        defer {
            try? inPipe.fileHandleForWriting.close()
            waitBounded(probe, timeoutSeconds: 2.0)
        }
        var readBuf = Data()
        let reqEnvelope: [String: Any] = [
            "protocolVersion": 2,
            "requestId": "probe-1",
            "kind": "request",
            "command": oneShotPayload,
        ]
        var probeLine = try! JSONSerialization.data(withJSONObject: reqEnvelope)
        probeLine.append(0x0A)
        inPipe.fileHandleForWriting.write(probeLine)
        if let firstLine = readLine(from: outPipe.fileHandleForReading, buffer: &readBuf, timeoutMs: 500),
           let firstObj = try? JSONSerialization.jsonObject(with: firstLine) as? [String: Any],
           (firstObj["ok"] as? Bool) == true,
           (firstObj["requestId"] as? String) == "probe-1" {
            serveSupported = true
            var samples: [Double] = []
            for i in 0..<100 {
                let env: [String: Any] = [
                    "protocolVersion": 2,
                    "requestId": "req-\(i)",
                    "kind": "request",
                    "command": oneShotPayload,
                ]
                var line = try! JSONSerialization.data(withJSONObject: env)
                line.append(0x0A)
                let t0 = clock.now
                inPipe.fileHandleForWriting.write(line)
                guard let resp = readLine(from: outPipe.fileHandleForReading, buffer: &readBuf, timeoutMs: 10_000),
                      let obj = try? JSONSerialization.jsonObject(with: resp) as? [String: Any],
                      (obj["ok"] as? Bool) == true,
                      (obj["requestId"] as? String) == "req-\(i)" else {
                    fputs("HTTP --serve sample \(i) failed\n", stderr); return nil
                }
                samples.append(durationMs(clock.now - t0))
            }
            serveSamples = samples
            let bye = Data("{\"protocolVersion\":2,\"requestId\":\"bye\",\"kind\":\"shutdown\"}\n".utf8)
            inPipe.fileHandleForWriting.write(bye)
            _ = readLine(from: outPipe.fileHandleForReading, buffer: &readBuf, timeoutMs: 2_000)
        }
    }

    let binData = try! Data(contentsOf: execURL)
    return SidecarE2EResult(
        executable: execURL.path,
        executable_sha256: sha256Hex(binData),
        oneshot_ms: summarize(oneShot),
        serve_ms: serveSamples.map(summarize),
        serve_supported: serveSupported
    )
}

// MARK: - Main Entry Point

struct FullBenchReport: Codable {
    let schema_version: String
    let generated_at_utc: String
    let repo_head_sha: String
    let repo_worktree_dirty: Bool
    let rust_archive_sha256: String
    let percentile_formula: String
    let ffi_swift_static: FFISuiteResult
    let security_framework_swift: SecurityBenchResult?
    let db_sidecar_swift_e2e: SidecarE2EResult?
    let http_sidecar_swift_e2e: SidecarE2EResult?
}

func argValue(_ flag: String) -> String? {
    let args = CommandLine.arguments
    guard let idx = args.firstIndex(of: flag), idx + 1 < args.count else { return nil }
    return args[idx + 1]
}

let outputPath = argValue("--output")
let appPath = argValue("--app")
let dbSidecarPath = argValue("--db-sidecar")
let httpSidecarPath = argValue("--http-sidecar")
let headSha = argValue("--head-sha") ?? "unknown"
let dirtyFlag = (argValue("--dirty") ?? "false") == "true"
let rustArchiveSha = argValue("--rust-sha256") ?? "unknown"

let ffiRes = runFFIBench()
let secRes = appPath.flatMap { runSecurityBench(appPath: $0) }
let dbRes = dbSidecarPath.flatMap { runDBSidecarBench(executablePath: $0) }
let httpRes = httpSidecarPath.flatMap { runHTTPSidecarBench(executablePath: $0, hostAppPath: appPath) }

let iso = ISO8601DateFormatter()
let report = FullBenchReport(
    schema_version: "1.0.0",
    generated_at_utc: iso.string(from: Date()),
    repo_head_sha: headSha,
    repo_worktree_dirty: dirtyFlag,
    rust_archive_sha256: rustArchiveSha,
    percentile_formula: "p50=median; p95/p99=nearest-rank sorted[ceil(N*p)-1]; all microbench N>=100",
    ffi_swift_static: ffiRes,
    security_framework_swift: secRes,
    db_sidecar_swift_e2e: dbRes,
    http_sidecar_swift_e2e: httpRes
)

let encoder = JSONEncoder()
encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
let encoded = try! encoder.encode(report)
if let outputPath {
    let url = URL(fileURLWithPath: outputPath)
    try! FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try! encoded.write(to: url)
}

// Print compact summary (without raw sample arrays) to stdout
func fmt(_ m: MetricSummary) -> String {
    "n=\(m.n) p50=\(m.p50_ms)ms p95=\(m.p95_ms)ms p99=\(m.p99_ms)ms max=\(m.max_ms)ms"
}
print("Swift-O <-> Rust Static FFI Benchmark (\(headSha.prefix(8)), dirty=\(dirtyFlag)):")
for k in ffiRes.cases.keys.sorted() {
    let c = ffiRes.cases[k]!
    print("  FFI \(k): ffi[\(fmt(c.ffi_ms))] total[\(fmt(c.total_swift_ms))]")
}
if let s = secRes {
    print("  Security seq6: \(fmt(s.seq_6targets_with_host_reopen_ms))")
    print("  Security par6: \(fmt(s.par_6targets_cached_host_ms))")
    print("  Security par5(lazy-sidecar): \(fmt(s.par_5bundles_cached_host_lazy_sidecar_ms))")
}
if let d = dbRes {
    print("  DB Swift E2E one-shot: \(fmt(d.oneshot_ms))")
    if let sv = d.serve_ms { print("  DB Swift E2E --serve:  \(fmt(sv))") }
}
if let h = httpRes {
    print("  HTTP Swift E2E one-shot: \(fmt(h.oneshot_ms))")
    if let sv = h.serve_ms { print("  HTTP Swift E2E --serve:  \(fmt(sv))") }
    else { print("  HTTP Swift E2E --serve:  not yet supported") }
}
