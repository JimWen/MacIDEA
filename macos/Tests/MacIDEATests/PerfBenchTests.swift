import Foundation
import Testing
@testable import MacIDEA

@Suite("Environment-gated performance driver")
struct PerfBenchTests {
    private let environment = [
        "MACIDEA_PERF_BENCH_SCENARIO": "latency",
        "MACIDEA_PERF_BENCH_CONFIG": "/fixture/config.json",
        "MACIDEA_PERF_BENCH_OUTPUT": "/fixture/result.json"
    ]

    @Test func inactiveLaunchIgnoresAllOtherSettings() throws {
        let result = try PerfBenchConfiguration.load(environment: ["MACIDEA_PERF_BENCH_CONFIG": "invalid"]) { _ in
            Issue.record("An ordinary launch attempted benchmark I/O")
            return Data()
        }
        #expect(result == nil)
    }

    @Test func malformedAndUnknownConfigurationsFailBeforeStartingScenarios() throws {
        #expect(throws: (any Error).self) {
            try PerfBenchConfiguration.load(environment: environment) { _ in Data("{}".utf8) }
        }
        var unknown = environment
        unknown["MACIDEA_PERF_BENCH_SCENARIO"] = "typo"
        #expect(throws: PerfBenchConfiguration.Invalid.self) {
            try PerfBenchConfiguration.load(environment: unknown) { _ in
                Issue.record("Unknown scenario attempted benchmark I/O")
                return Data()
            }
        }
    }

    @Test func manifestDecodesFileSystemPathsAndWorkloadCounts() throws {
        let projects = (0..<5).map { "/fixture/project \($0)" }
        let manifest: [String: Any] = [
            "projects": projects, "tabs": projects.map { root in (0..<8).map { "\(root)/\($0).txt" } },
            "warmGo": "/fixture/a.go", "warmMarkdown": "/fixture/a.md", "richMarkdown": "/fixture/b.md",
            "fastNative": "/fixture/12.txt", "virtualized": "/fixture/25.txt",
            "regular": ["/fixture/c.go", "/fixture/c.md", "/fixture/c.yaml"],
            "previews": Array(projects.prefix(3)).map { $0 + "/preview.md" },
            "burstDirectory": projects[0] + "/burst", "handoffDirectory": "/fixture/signals",
            "iterations": 50, "warmup": 5
        ]
        let input = try JSONSerialization.data(withJSONObject: manifest)
        for scenario in ["latency", "memory_5repos"] {
            var env = environment
            env["MACIDEA_PERF_BENCH_SCENARIO"] = scenario
            let parsed = try #require(try PerfBenchConfiguration.load(environment: env) { _ in input })
            #expect(parsed.scenario == scenario)
            #expect(parsed.projects.map(\.path) == projects)
            #expect(parsed.outputURL.path == "/fixture/result.json")
            #expect(parsed.iterations == 50 && parsed.warmup == 5)
        }
    }

    @Test func heartbeatCoalescesProbesAndPreservesWorstDispatchDelay() {
        var heartbeat = MainThreadHeartbeat.Measurement()
        let firstProbe = heartbeat.send(at: 0)
        let overlappingProbe = heartbeat.send(at: 4_000_000)
        let stillPending = heartbeat.send(at: 8_000_000)
        #expect(firstProbe)
        #expect(!overlappingProbe)
        #expect(!stillPending)
        heartbeat.acknowledge(at: 17_500_000)
        #expect(heartbeat.maximumMilliseconds == 17.5)
        let nextProbe = heartbeat.send(at: 20_000_000)
        #expect(nextProbe)
        heartbeat.acknowledge(at: 21_000_000)
        #expect(heartbeat.maximumMilliseconds == 17.5)
    }
}
