import Foundation

/// All paths come from the harness. Only active benchmark launches read its manifest.
struct PerfBenchConfiguration {
    let scenario: String
    let outputURL, handoffDirectory: URL
    let projects: [URL]
    let tabs: [[URL]]
    let warmGo, warmMarkdown, richMarkdown, fastNative, virtualized, burstDirectory: URL
    let regular, previews: [URL]
    let warmup, iterations: Int

    let measurePrecisionIdle: Bool

    struct Invalid: LocalizedError {
        var reason: String
        var errorDescription: String? { reason }
        init(_ reason: String) { self.reason = reason }
    }

    private struct Manifest: Decodable {
        let measurePrecisionIdle: Bool?
        let projects, regular, previews: [String]
        let tabs: [[String]]
        let warmGo, warmMarkdown, richMarkdown, fastNative, virtualized, burstDirectory, handoffDirectory: String
        let warmup, iterations: Int
    }

    static func load(
        environment: [String: String],
        read: (URL) throws -> Data = { try Data(contentsOf: $0) }
    ) throws -> Self? {
        guard let scenario = environment["MACIDEA_PERF_BENCH_SCENARIO"] else { return nil }
        guard ["latency", "memory_5repos"].contains(scenario) else {
            throw Invalid("Unknown performance benchmark scenario: \(scenario)")
        }
        func path(_ string: String?) throws -> URL {
            guard let string, string.hasPrefix("/"), !string.contains("\0") else {
                throw Invalid("Expected an absolute benchmark file path")
            }
            return URL(fileURLWithPath: string).standardizedFileURL
        }
        let output = try path(environment["MACIDEA_PERF_BENCH_OUTPUT"])
        let config = try path(environment["MACIDEA_PERF_BENCH_CONFIG"])
        let data = try JSONDecoder().decode(Manifest.self, from: read(config))
        guard data.projects.count == 5, Set(data.projects).count == 5,
              data.tabs.count == 5, data.tabs.allSatisfy({ $0.count == 8 && Set($0).count == 8 }),
              data.previews.count == 3, data.regular.count == 3,
              (0...10_000).contains(data.warmup), (1...10_000).contains(data.iterations) else {
            throw Invalid("Expected five projects, eight tabs each, three previews, three regular files and bounded iteration counts")
        }
        let projects = try data.projects.map(path)
        let burst = try path(data.burstDirectory).resolvingSymlinksInPath()
        guard projects.contains(where: { burst.path.hasPrefix($0.resolvingSymlinksInPath().path + "/") }) else {
            throw Invalid("Event burst directory must be inside a benchmark workspace")
        }
        return try Self(scenario: scenario, outputURL: output, handoffDirectory: path(data.handoffDirectory),
                        projects: projects, tabs: data.tabs.map { try $0.map(path) },
                        warmGo: path(data.warmGo), warmMarkdown: path(data.warmMarkdown),
                        richMarkdown: path(data.richMarkdown), fastNative: path(data.fastNative),
                        virtualized: path(data.virtualized), burstDirectory: burst,
                        regular: data.regular.map(path), previews: data.previews.map(path),
                        warmup: data.warmup, iterations: data.iterations, measurePrecisionIdle: data.measurePrecisionIdle ?? false)
    }
}
