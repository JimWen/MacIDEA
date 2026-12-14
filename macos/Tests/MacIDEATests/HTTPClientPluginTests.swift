import Darwin
import Foundation
@testable import MacIDEA
import MacIDEACoreContracts
import MacIDEAHTTPSupportModule
import MacIDEAModuleAPI
import Testing

@MainActor
struct HTTPClientPluginTests {
    @Test
    func phase3ScopedHTTPModuleDrainsWorkersOnSleepAndShutdown() async throws {
        let storage = MacFileStorage()
        let processes = ManagedProcessRegistry()
        let sidecar = MacPluginSidecarService(processRunner: MacProcessRunner(),
            resources: MacPluginPackageResourceService(fileStorage: storage),
            processRegistry: processes, persistentServeEnabled: true)
        defer { sidecar.shutdown() }
        let registry = MacPluginHostServiceRegistry()
        registry.register(sidecar, for: .sidecarV1)
        let id = OfficialPluginCatalog.httpClientPluginID
        let context = PluginHostContext(resolver: ScopedPluginHostServiceResolver(
            pluginID: id, base: PluginHostContext(resolver: registry)))
        let scoped = try #require(context.service(.sidecarV1) as? any PluginSidecarExecuting)
        let module = HTTPClientToolModule(sidecar: scoped, storage: nil, secrets: nil)
        for sleep in [true, false] {
            let response = try await scoped.execute(PluginSidecarRequest(
                pluginID: id, executableName: "macidea-http-sidecar",
                standardInput: Data(#"{"command":"version"}"#.utf8), timeoutSeconds: 1))
            #expect(response.succeeded)
            #expect(processes.processIDs(for: module.manifest.id).count == 1)
            if sleep { await module.sleep() } else { await module.shutdown() }
            #expect(sidecar.activeWorkerCount() == 0)
            #expect(processes.processIDs(for: module.manifest.id).isEmpty)
        }
    }

    @Test
    func pluginStorageAndResourceServicesRejectTraversalAndScopeData() throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("macidea-http-plugin-host-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let packageRoot = tempRoot.appendingPathComponent("pkg", isDirectory: true)
        let workspaceRoot = tempRoot.appendingPathComponent("workspace", isDirectory: true)
        try FileManager.default.createDirectory(at: packageRoot.appendingPathComponent("Resources"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: workspaceRoot, withIntermediateDirectories: true)
        let resourceFile = packageRoot.appendingPathComponent("Resources/sample.json")
        try Data("{}".utf8).write(to: resourceFile)

        let fileStorage = MacFileStorage()
        let resources = MacPluginPackageResourceService(fileStorage: fileStorage)
        let pluginID = OfficialPluginCatalog.httpClientPluginID
        resources.register(packageURL: packageRoot, for: pluginID)

        #expect(resources.resourceURL(relativePath: "Resources/sample.json", for: pluginID) == resourceFile.standardizedFileURL)
        #expect(resources.resourceURL(relativePath: "../escape.json", for: pluginID) == nil)
        #expect(resources.resourceURL(relativePath: "/etc/hosts", for: pluginID) == nil)
        #expect(resources.sidecarExecutableURL(named: "../macidea-http-sidecar", for: pluginID) == nil)
        #expect(resources.sidecarExecutableURL(named: "bin/macidea-http-sidecar", for: pluginID) == nil)

        let storage = MacPluginStorageService(fileStorage: fileStorage)
        #expect(throws: Error.self) {
            _ = try storage.readData(pluginID: pluginID, key: "../escape.json", scope: .workspace(workspaceRoot))
        }
        #expect(throws: Error.self) {
            try storage.writeData(Data("x".utf8), pluginID: pluginID, key: "/abs.json", scope: .workspace(workspaceRoot))
        }
        #expect(throws: Error.self) {
            try storage.writeData(Data("x".utf8), pluginID: pluginID, key: "sub\\bad.json", scope: .workspace(workspaceRoot))
        }

        let payload = Data("{\"ok\":true}".utf8)
        try storage.writeData(payload, pluginID: pluginID, key: "workspace.json", scope: .workspace(workspaceRoot))
        let readBack = try storage.readData(pluginID: pluginID, key: "workspace.json", scope: .workspace(workspaceRoot))
        #expect(readBack == payload)
    }

    @Test
    func httpClientRuntimeStripsSecretsAndHydratesFromSecureStore() throws {
        let tempWorkspace = FileManager.default.temporaryDirectory
            .appendingPathComponent("macidea-http-secrets-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempWorkspace, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempWorkspace) }

        let fileStorage = MacFileStorage()
        let storage = MacPluginStorageService(fileStorage: fileStorage)
        let backingSecrets = InMemoryHTTPPluginSecretStore()
        let secrets = MacPluginSecretsService(secureStore: backingSecrets)
        let runtime = HTTPClientRuntime(
            pluginID: OfficialPluginCatalog.httpClientPluginID,
            sidecar: nil,
            storage: storage,
            secrets: secrets
        )

        let secretToken = "top-secret-bearer-token-9981"
        let env = HTTPEnvironmentItem(
            name: "Staging",
            variables: [
                HTTPEnvironmentVariable(key: "baseUrl", value: "https://staging.example.com", isSecret: false, enabled: true),
                HTTPEnvironmentVariable(key: "apiToken", value: secretToken, isSecret: true, enabled: true)
            ]
        )
        let state = HTTPClientWorkspaceState(
            collections: [HTTPCollectionItem(name: "Core", requests: [HTTPRequestItem(name: "Status", url: "{{baseUrl}}/status")])],
            environments: [env],
            activeEnvironmentID: env.id
        )
        runtime.saveWorkspaceState(state, workspaceURL: tempWorkspace)

        let persistedFile = tempWorkspace
            .appendingPathComponent(".macidea/plugins/\(OfficialPluginCatalog.httpClientPluginID.rawValue)/workspace.json")
        let rawText = try String(contentsOf: persistedFile, encoding: .utf8)
        #expect(rawText.contains("https://staging.example.com"))
        #expect(!rawText.contains(secretToken))

        let reloaded = runtime.loadWorkspaceState(workspaceURL: tempWorkspace)
        let reloadedSecret = reloaded.environments.first?.variables.first { $0.key == "apiToken" }
        #expect(reloadedSecret?.isSecret == true)
        #expect(reloadedSecret?.value == secretToken)
    }

    @Test
    func httpClientRuntimeIntegratesWithRealRustSidecarFormatsAndLoopbackExecution() async throws {
        let fileStorage = MacFileStorage()
        let resources = MacPluginPackageResourceService(fileStorage: fileStorage)
        let sidecarURL = resources.sidecarExecutableURL(
            named: HTTPClientRuntime.sidecarExecutableName,
            for: OfficialPluginCatalog.httpClientPluginID
        )
        try #require(sidecarURL != nil, "macidea-http-sidecar binary must be built for integration test")

        let sidecar = MacPluginSidecarService(
            processRunner: MacProcessRunner(),
            resources: resources
        )
        let runtime = HTTPClientRuntime(
            pluginID: OfficialPluginCatalog.httpClientPluginID,
            sidecar: sidecar,
            storage: nil,
            secrets: nil
        )

        // 1. Parse .http file
        let httpDoc = try await runtime.parseHTTPFile(content: """
        @host = http://127.0.0.1:9000

        ### List Items
        GET {{host}}/items
        Accept: application/json
        """)
        #expect(httpDoc.variables["host"] == "http://127.0.0.1:9000")
        #expect(httpDoc.requests.count == 1)
        #expect(httpDoc.requests[0].name == "List Items")

        // 2. Postman v2.1 round-trip
        let exportedPostman = try await runtime.exportPostmanCollection(
            name: "MacIDEA API",
            requests: [HTTPRequestItem(name: "Ping", method: "POST", url: "https://api.example.com/ping", body: .json(text: "{\"ok\":true}"))]
        )
        let importedPostman = try await runtime.importPostmanCollection(json: exportedPostman)
        #expect(importedPostman.name == "MacIDEA API")
        #expect(importedPostman.requests.count == 1)
        #expect(importedPostman.requests[0].method == "POST")

        // 3. cURL import & export round-trip
        let importedCURL = try await runtime.importCURL(
            command: "curl -X PUT -H 'X-Test: yes' --data-raw '{\"v\":1}' 'https://api.example.com/v1'"
        )
        #expect(importedCURL.method == "PUT")
        #expect(importedCURL.url == "https://api.example.com/v1")
        let exportedCURL = try await runtime.exportCURL(request: importedCURL, environment: nil)
        #expect(exportedCURL.contains("-X PUT"))
        #expect(exportedCURL.contains("https://api.example.com/v1"))

        // 4. Loopback real HTTP request via Rust reqwest sidecar
        let server = try LoopbackHTTPTestServer(
            responseBody: #"{"ok":true,"session":{"token":"chained-777"}}"#
        )
        defer { server.stop() }
        server.start()

        let env = HTTPEnvironmentItem(
            name: "Loopback",
            variables: [
                HTTPEnvironmentVariable(key: "baseUrl", value: "http://127.0.0.1:\(server.port)"),
                HTTPEnvironmentVariable(key: "authTok", value: "bearer-xyz", isSecret: true)
            ]
        )
        let request = HTTPRequestItem(
            name: "Loopback Check",
            method: "POST",
            url: "{{baseUrl}}/check",
            queryParams: [HTTPKeyValueItem(key: "mode", value: "fast")],
            auth: .bearer(token: "{{authTok}}"),
            body: .json(text: #"{"hello":"world"}"#),
            assertions: [
                HTTPAssertionRule(id: "a1", kind: .statusEquals, target: "", expected: "200"),
                HTTPAssertionRule(id: "a2", kind: .jsonPathEquals, target: "$.ok", expected: "true")
            ],
            extractions: [
                HTTPExtractionRule(id: "e1", variableName: "nextToken", source: .jsonPath, path: "$.session.token")
            ],
            timeoutMs: 5_000
        )

        let response = try await runtime.execute(
            request: request,
            environment: env,
            extraVariables: [:],
            proxyURL: nil,
            operationID: "swift-test-loopback"
        )
        #expect(response.status == 200)
        #expect(response.assertionResults.count == 2)
        let allAssertionsPassed = response.assertionResults.allSatisfy(\.passed)
        #expect(allAssertionsPassed)
        #expect(response.extractedVariables["nextToken"] == "chained-777")
        #expect(response.prettyBody?.contains("chained-777") == true)
    }

    @Test
    func httpClientWorkbenchRegistrationAndDockingSupportAllZones() {
        let contribution = OfficialPluginCatalog.httpClientContributions.first
        #expect(contribution?.id == "tool.http-client.workbench")
        #expect(WorkbenchModuleUIComposition.builtIn.commandID(for: contribution!) == "toggle-http-client")

        let dock = WorkbenchDockFeatureModel()
        #expect(dock.zone(for: .httpClient, defaultZone: .rightTop) == .rightTop)
        dock.moveTool(.httpClient, to: .bottomRight, defaultZone: .rightTop, activateInTarget: true)
        #expect(dock.zone(for: .httpClient, defaultZone: .rightTop) == .bottomRight)
        #expect(dock.activeCustomTool(in: .bottomRight) == .httpClient)
    }

    @Test
    func scopedPluginHostServicesIsolateCrossPluginAccessAndExportCurlProtectsSecrets() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("macidea-plugin-isolation-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let fileStorage = MacFileStorage()
        let storage = MacPluginStorageService(fileStorage: fileStorage)
        let backingSecrets = InMemoryHTTPPluginSecretStore()
        let secrets = MacPluginSecretsService(secureStore: backingSecrets)
        let registry = MacPluginHostServiceRegistry()
        registry.register(storage, for: .storageV1)
        registry.register(secrets, for: .secretsV1)

        let pluginA = PluginID("dev.macidea.plugin.alpha")
        let pluginB = PluginID("dev.macidea.plugin.beta")
        try secrets.writeSecret("beta-secret", pluginID: pluginB, key: "token")

        let contextA = PluginHostContext(
            resolver: ScopedPluginHostServiceResolver(pluginID: pluginA, base: PluginHostContext(resolver: registry))
        )
        let scopedSecretsA = try #require(contextA.service(.secretsV1) as? any PluginSecretsProviding)
        let scopedStorageA = try #require(contextA.service(.storageV1) as? any PluginStorageProviding)

        #expect(throws: Error.self) {
            _ = try scopedSecretsA.readSecret(pluginID: pluginB, key: "token")
        }
        #expect(throws: Error.self) {
            try scopedStorageA.writeData(Data("x".utf8), pluginID: pluginB, key: "pwn.json", scope: .workspace(tempRoot))
        }

        // Verify exportCURL never expands isSecret == true variables into clipboard cURL.
        let resources = MacPluginPackageResourceService(fileStorage: fileStorage)
        if resources.sidecarExecutableURL(
            named: HTTPClientRuntime.sidecarExecutableName,
            for: OfficialPluginCatalog.httpClientPluginID
        ) != nil {
            let sidecar = MacPluginSidecarService(processRunner: MacProcessRunner(), resources: resources)
            let runtime = HTTPClientRuntime(sidecar: sidecar, storage: storage, secrets: secrets)
            let env = HTTPEnvironmentItem(name: "Prod", variables: [
                HTTPEnvironmentVariable(key: "host", value: "https://api.example.com", isSecret: false),
                HTTPEnvironmentVariable(key: "apiKey", value: "SUPER_SECRET_KEY_123", isSecret: true)
            ])
            let req = HTTPRequestItem(
                name: "Auth Check",
                method: "GET",
                url: "{{host}}/me",
                auth: .bearer(token: "{{apiKey}}")
            )
            let curl = try await runtime.exportCURL(request: req, environment: env)
            #expect(curl.contains("https://api.example.com/me"))
            #expect(curl.contains("{{apiKey}}"))
            #expect(!curl.contains("SUPER_SECRET_KEY_123"))

            // Verify exportCURL redacts literal hydrated auth and sensitive header credentials.
            let literalReq = HTTPRequestItem(
                name: "Literal Secret",
                method: "GET",
                url: "https://api.example.com/private",
                headers: [HTTPKeyValueItem(key: "X-API-Key", value: "LITERAL_HEADER_SECRET_99")],
                auth: .bearer(token: "LITERAL_BEARER_SECRET_88")
            )
            let literalCurl = try await runtime.exportCURL(request: literalReq, environment: env)
            #expect(!literalCurl.contains("LITERAL_BEARER_SECRET_88"))
            #expect(!literalCurl.contains("LITERAL_HEADER_SECRET_99"))
            #expect(literalCurl.contains("<REDACTED>"))
        }

        // Verify disabling a declarative language pack suppresses all owned extensions (including .jsonc).
        let syntaxRegistry = LanguageSyntaxProfileRegistry.shared
        syntaxRegistry.setPluginDisabled(true, forLanguageID: "json")
        defer { syntaxRegistry.setPluginDisabled(false, forLanguageID: "json") }
        #expect(syntaxRegistry.isFileDisabled(fileName: "tsconfig.jsonc", fileExtension: "jsonc"))
    }
}

private final class InMemoryHTTPPluginSecretStore: SecureStore, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: String] = [:]

    func read(key: String) -> String? {
        lock.withLock { values[key] }
    }

    func write(_ value: String, key: String) throws {
        lock.withLock { values[key] = value }
    }

    func delete(key: String) throws {
        lock.withLock { _ = values.removeValue(forKey: key) }
    }
}

/// Minimal bounded POSIX loopback HTTP/1.1 single-response test server.
private final class LoopbackHTTPTestServer: @unchecked Sendable {
    let port: UInt16
    private let listenFD: Int32
    private let responseBody: String
    private let queue = DispatchQueue(label: "macidea.test.loopback-http")
    private var stopped = false

    init(responseBody: String) throws {
        self.responseBody = responseBody
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw POSIXError(.EIO) }
        var reuse: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))

        let bindResult = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindResult == 0, Darwin.listen(fd, 4) == 0 else {
            Darwin.close(fd)
            throw POSIXError(.EADDRINUSE)
        }

        var boundAddr = sockaddr_in()
        var boundLen = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &boundAddr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.getsockname(fd, $0, &boundLen)
            }
        }
        self.listenFD = fd
        self.port = UInt16(bigEndian: boundAddr.sin_port)
    }

    func start() {
        let fd = listenFD
        let body = responseBody
        queue.async {
            var tv = timeval(tv_sec: 4, tv_usec: 0)
            setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
            let clientFD = Darwin.accept(fd, nil, nil)
            guard clientFD >= 0 else { return }
            defer { Darwin.close(clientFD) }
            setsockopt(clientFD, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
            var buffer = [UInt8](repeating: 0, count: 4096)
            _ = Darwin.read(clientFD, &buffer, buffer.count)
            let response = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
            response.withCString { ptr in
                _ = Darwin.write(clientFD, ptr, strlen(ptr))
            }
        }
    }

    func stop() {
        guard !stopped else { return }
        stopped = true
        Darwin.close(listenFD)
    }
}
