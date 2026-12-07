import Foundation
import MacIDEAApplicationKernel
import MacIDEACoreContracts
import MacIDEAExecutionModule
import MacIDEALanguageIntelligenceModule
import MacIDEAModuleAPI
import MacIDEAWebSupportModule
import Testing
@testable import MacIDEA

@Suite("Web Support official plugin")
@MainActor
struct WebSupportPluginTests {
    // MARK: - Lockfile & Package Manager Selection

    @Test
    func lockfileDetectionSelectsExpectedPackageManagerWithDeterministicPriority() throws {
        let cases: [(files: [String], expected: WebPackageManager)] = [
            (["package.json", "pnpm-lock.yaml"], .pnpm),
            (["package.json", "yarn.lock"], .yarn),
            (["package.json", "bun.lockb"], .bun),
            (["package.json", "bun.lock"], .bun),
            (["package.json", "package-lock.json"], .npm),
            (["package.json"], .npm),
            // Root lockfile overrides nested package lockfile
            (["package.json", "yarn.lock", "packages/web/pnpm-lock.yaml"], .yarn),
            // pnpm-workspace.yaml fallback when no lockfile exists yet
            (["package.json", "pnpm-workspace.yaml"], .pnpm)
        ]

        for entry in cases {
            let detected = WebProjectDetector.detectPackageManager(
                relativeProjectFilePaths: entry.files
            )
            #expect(detected == entry.expected)
        }

        // Corepack `packageManager` field fallback when lockfile is absent
        let manifestData = Data(#"{"name":"app","packageManager":"pnpm@9.12.0"}"#.utf8)
        let snapshot = WebProjectDetector.detect(
            relativeProjectFilePaths: ["package.json", "vite.config.ts", "index.html"],
            packageJSONData: manifestData
        )
        #expect(snapshot.packageManager == .pnpm)
        #expect(snapshot.hasViteConfig)
        #expect(snapshot.hasIndexHTML)
        #expect(!snapshot.isMonorepo)

        let workspaceManifestData = Data(#"{"name":"mono","workspaces":["packages/*"]}"#.utf8)
        let monoSnapshot = WebProjectDetector.detect(
            relativeProjectFilePaths: ["package.json", "next.config.mjs"],
            packageJSONData: workspaceManifestData
        )
        #expect(monoSnapshot.isMonorepo)
        #expect(monoSnapshot.hasNextConfig)

        // Explicit root `packageManager` field overrides lockfiles (matching Rust `detectors/npm.rs`)
        let rootYarnFieldData = Data(#"{"name":"mono","packageManager":"yarn@4.5.0"}"#.utf8)
        let rootFieldOverridesNested = WebProjectDetector.detect(
            relativeProjectFilePaths: ["package.json", "packages/sub/pnpm-lock.yaml"],
            packageJSONData: rootYarnFieldData
        )
        #expect(rootFieldOverridesNested.packageManager == .yarn)

        let fieldOverridesLocalLock = WebProjectDetector.detect(
            relativeProjectFilePaths: ["package.json", "pnpm-lock.yaml"],
            packageJSONData: rootYarnFieldData
        )
        #expect(fieldOverridesLocalLock.packageManager == .yarn)

        // Lockfile precedence matches Rust `detectors/npm.rs` (`bun` before `pnpm`)
        let bunBeforePnpm = WebProjectDetector.detectPackageManager(
            relativeProjectFilePaths: ["package.json", "bun.lockb", "pnpm-lock.yaml"]
        )
        #expect(bunBeforePnpm == .bun)
    }

    // MARK: - package.json Scripts & Execution Commands

    @Test
    func packageJSONScriptsProjectIntoPackageManagerExecutionCommands() throws {
        let packageJSON = Data(#"""
        {
          "name": "web-app",
          "version": "1.0.0",
          "type": "module",
          "scripts": {
            "dev": "vite --port 5173",
            "build": "tsc && vite build",
            "test": "vitest run",
            "lint": "biome check ."
          },
          "devDependencies": {
            "typescript": "^5.6.0",
            "vitest": "^2.1.0",
            "@biomejs/biome": "^1.9.0"
          }
        }
        """#.utf8)

        let pnpmSnapshot = WebProjectDetector.detect(
            relativeProjectFilePaths: ["package.json", "pnpm-lock.yaml", "tsconfig.json"],
            packageJSONData: packageJSON
        )
        #expect(pnpmSnapshot.packageManager == .pnpm)
        #expect(pnpmSnapshot.testFramework == .vitest)
        #expect(pnpmSnapshot.detectedFormatters == [.biome])
        #expect(pnpmSnapshot.packageManifest?.scripts.map(\.name) == ["build", "dev", "lint", "test"])

        let pnpmPlans = Dictionary(uniqueKeysWithValues: pnpmSnapshot.scriptExecutionPlans().map { ($0.scriptName, $0) })
        #expect(pnpmPlans["dev"]?.launchPlan.executable == .command("pnpm"))
        #expect(pnpmPlans["dev"]?.launchPlan.arguments == ["run", "dev"])

        let capability = WebExecutionCapability(executionSession: StubWebExecutionSession())
        let npmBuild = try capability.scriptLaunchPlan(
            scriptName: "build",
            packageManager: .npm,
            arguments: ["--sourcemap"]
        )
        #expect(npmBuild.executable == .command("npm"))
        #expect(npmBuild.arguments == ["run", "build", "--", "--sourcemap"])

        let yarnDev = try capability.scriptLaunchPlan(
            scriptName: "dev",
            packageManager: .yarn,
            arguments: ["--host"]
        )
        #expect(yarnDev.executable == .command("yarn"))
        #expect(yarnDev.arguments == ["dev", "--host"])

        let bunTest = try capability.scriptLaunchPlan(
            scriptName: "test",
            packageManager: .bun
        )
        #expect(bunTest.executable == .command("bun"))
        #expect(bunTest.arguments == ["run", "test"])

        #expect(throws: LanguageTestExtensionError.invalidTestIdentifier) {
            _ = try capability.scriptLaunchPlan(scriptName: "bad\nscript", packageManager: .npm)
        }
    }

    // MARK: - Runnable Files, package.json Markers & Test Discovery

    @Test
    func runnableCapabilityDiscoversPackageScriptsTestCasesAndEntryPoints() async throws {
        let capability = WebRunnableCapability()

        // 1. package.json scripts with exact line numbers
        let packageText = """
        {
          "name": "demo",
          "scripts": {
            "dev": "vite",
            "test": "vitest run",
            "build": "vite build"
          }
        }
        """
        let packageRunnables = capability.discoverRunnables(
            documentURL: URL(fileURLWithPath: "/fixture/web/package.json"),
            text: packageText
        )
        let byName = Dictionary(uniqueKeysWithValues: packageRunnables.map { ($0.displayName, $0) })
        #expect(byName["dev"]?.line == 4)
        #expect(byName["dev"]?.kind == .application)
        #expect(byName["test"]?.line == 5)
        #expect(byName["test"]?.kind == .test)
        #expect(byName["build"]?.line == 6)
        #expect(byName["build"]?.kind == .application)

        // 1b. Inline single-line `"scripts"` object on line 3 discovers all entries with exact line 3
        let inlinePackageText = """
        {
          "name": "inline-demo",
          "scripts": { "dev": "vite", "test": "vitest run" }
        }
        """
        let inlineRunnables = capability.discoverRunnables(
            documentURL: URL(fileURLWithPath: "/fixture/web/package.json"),
            text: inlinePackageText
        )
        let inlineByName = Dictionary(uniqueKeysWithValues: inlineRunnables.map { ($0.displayName, $0) })
        #expect(inlineByName["dev"]?.line == 3)
        #expect(inlineByName["dev"]?.kind == .application)
        #expect(inlineByName["test"]?.line == 3)
        #expect(inlineByName["test"]?.kind == .test)

        // 2. TypeScript / JavaScript test & benchmark markers
        let testSource = """
        import { describe, it, test, bench } from "vitest";

        describe("Calculator", () => {
          it("adds positive integers", () => {});
          test.only('handles zero', () => {});
          bench(`fast multiply`, () => {});
          // test("commented out", () => {});
        });
        """
        let testRunnables = capability.discoverRunnables(
            documentURL: URL(fileURLWithPath: "/fixture/web/src/calc.test.ts"),
            text: testSource
        )
        #expect(testRunnables.map(\.displayName) == [
            "Calculator",
            "adds positive integers",
            "handles zero",
            "fast multiply"
        ])
        #expect(testRunnables.map(\.line) == [3, 4, 5, 6])
        #expect(testRunnables.map(\.kind) == [.test, .test, .test, .benchmark])

        // 3. Executable TS/JS entry files (shebang & main)
        let shebangRunnables = capability.discoverRunnables(
            documentURL: URL(fileURLWithPath: "/fixture/web/bin/tool.mts"),
            text: "#!/usr/bin/env tsx\nconsole.log('hi');\n"
        )
        #expect(shebangRunnables.count == 1)
        #expect(shebangRunnables.first?.kind == .application)
        #expect(shebangRunnables.first?.line == 1)

        let mainRunnables = capability.discoverRunnables(
            documentURL: URL(fileURLWithPath: "/fixture/web/src/worker.ts"),
            text: "export async function main() {\n  console.log('ready');\n}\n"
        )
        #expect(mainRunnables.count == 1)
        #expect(mainRunnables.first?.displayName == "main")
        #expect(mainRunnables.first?.line == 1)
    }

    @Test
    func testDiscoveryAndPlansCoverVitestJestBunAndNodeTestRunner() throws {
        let capability = WebExecutionCapability(executionSession: StubWebExecutionSession())
        let projectFiles = [
            "package.json",
            "src/app.ts",
            "src/math.test.ts",
            "src/router.spec.js",
            "src/__tests__/util.ts"
        ]

        let discovered = try capability.discoverTests(
            for: LanguageTestExtensionDiscoveryRequest(relativeProjectFilePaths: projectFiles)
        )
        #expect(discovered.first?.kind == .workspace)
        #expect(discovered.dropFirst().compactMap(\.relativeFilePath) == [
            "src/__tests__/util.ts",
            "src/math.test.ts",
            "src/router.spec.js"
        ])

        // Vitest + pnpm (regular test case)
        let vitestPlan = try capability.testPlan(for: LanguageTestExtensionRequest(
            scope: .testCase(identifier: "sums values", relativeFilePath: "src/math.test.ts"),
            relativeProjectFilePaths: projectFiles + ["pnpm-lock.yaml", "vitest.config.ts"]
        ))
        #expect(vitestPlan.frameworkID == "vitest")
        #expect(vitestPlan.launchPlan.executable == .command("pnpm"))
        #expect(vitestPlan.launchPlan.arguments == ["exec", "vitest", "run", "src/math.test.ts", "-t", "sums values"])

        // Vitest benchmark (`bench:` prefix or `*.bench.ts`) uses `vitest bench --run`
        let vitestBenchPlan = try capability.testPlan(for: LanguageTestExtensionRequest(
            scope: .testCase(identifier: "bench:fast multiply", relativeFilePath: "src/calc.bench.ts"),
            relativeProjectFilePaths: projectFiles + ["pnpm-lock.yaml", "vitest.config.ts", "src/calc.bench.ts"]
        ))
        #expect(vitestBenchPlan.frameworkID == "vitest")
        #expect(vitestBenchPlan.label == "fast multiply")
        #expect(vitestBenchPlan.launchPlan.executable == .command("pnpm"))
        #expect(vitestBenchPlan.launchPlan.arguments == ["exec", "vitest", "bench", "--run", "src/calc.bench.ts", "-t", "fast multiply"])

        // Jest + npm uses local binary directly (NEVER `npx`, which can fetch unpinned registry code)
        let jestPlan = try capability.testPlan(for: LanguageTestExtensionRequest(
            scope: .file(relativePath: "src/router.spec.js"),
            relativeProjectFilePaths: projectFiles + ["package-lock.json", "jest.config.js"]
        ))
        #expect(jestPlan.frameworkID == "jest")
        #expect(jestPlan.launchPlan.executable == .command("jest"))
        #expect(jestPlan.launchPlan.arguments == ["src/router.spec.js"])

        // Vitest + bun also uses local binary directly (NEVER `bunx`)
        let bunVitestPlan = try capability.testPlan(for: LanguageTestExtensionRequest(
            scope: .file(relativePath: "src/math.test.ts"),
            relativeProjectFilePaths: projectFiles + ["bun.lockb", "vitest.config.ts"]
        ))
        #expect(bunVitestPlan.frameworkID == "vitest")
        #expect(bunVitestPlan.launchPlan.executable == .command("vitest"))
        #expect(bunVitestPlan.launchPlan.arguments == ["run", "src/math.test.ts"])

        // Bun test (default when no explicit `scripts.test` is declared)
        let bunPlan = try capability.testPlan(for: LanguageTestExtensionRequest(
            scope: .workspace,
            relativeProjectFilePaths: projectFiles + ["bun.lockb"]
        ))
        #expect(bunPlan.frameworkID == "bun")
        #expect(bunPlan.launchPlan.executable == .command("bun"))
        #expect(bunPlan.launchPlan.arguments == ["test"])

        // Bun project with an explicit `scripts.test` (e.g. `mocha`) runs `bun run test`, NOT `bun test`
        let bunMochaManifest = Data(#"{"name":"bun-mocha","scripts":{"test":"mocha"}}"#.utf8)
        let bunMochaPlan = try capability.testPlan(
            for: LanguageTestExtensionRequest(
                scope: .file(relativePath: "src/math.test.ts"),
                relativeProjectFilePaths: projectFiles + ["bun.lockb"]
            ),
            packageJSONData: bunMochaManifest
        )
        #expect(bunMochaPlan.frameworkID == "bun")
        #expect(bunMochaPlan.launchPlan.executable == .command("bun"))
        #expect(bunMochaPlan.launchPlan.arguments == ["run", "test", "src/math.test.ts"])

        // Standalone TS test file without verified Node >= 22.6 routes safely to `tsx --test`
        let defaultTSTestPlan = try capability.testPlan(for: LanguageTestExtensionRequest(
            scope: .file(relativePath: "tests/sample.test.ts"),
            relativeProjectFilePaths: ["tests/sample.test.ts"]
        ))
        #expect(defaultTSTestPlan.frameworkID == "node-test")
        #expect(defaultTSTestPlan.launchPlan.executable == .toolchain("project-tsx"))
        #expect(defaultTSTestPlan.launchPlan.arguments == ["--test", "tests/sample.test.ts"])

        // Older Node (< 22.6) must NOT pass `--experimental-strip-types`
        let node20Plan = try capability.testPlan(
            for: LanguageTestExtensionRequest(
                scope: .file(relativePath: "tests/sample.test.ts"),
                relativeProjectFilePaths: ["tests/sample.test.ts"]
            ),
            packageJSONData: nil,
            nodeVersion: WebNodeVersion.parse("v20.18.0")
        )
        #expect(node20Plan.launchPlan.executable == .toolchain("project-tsx"))
        #expect(node20Plan.launchPlan.arguments == ["--test", "tests/sample.test.ts"])

        // Verified Node >= 22.6 uses `--experimental-strip-types` for `.ts`, NEVER for `.tsx`
        let node22TSPlan = try capability.testPlan(
            for: LanguageTestExtensionRequest(
                scope: .file(relativePath: "tests/sample.test.ts"),
                relativeProjectFilePaths: ["tests/sample.test.ts"]
            ),
            packageJSONData: nil,
            nodeVersion: WebNodeVersion.parse("v22.17.1")
        )
        #expect(node22TSPlan.launchPlan.executable == .toolchain("project-node"))
        #expect(node22TSPlan.launchPlan.arguments == ["--experimental-strip-types", "--test", "tests/sample.test.ts"])

        let node22TSXPlan = try capability.testPlan(
            for: LanguageTestExtensionRequest(
                scope: .file(relativePath: "tests/Button.test.tsx"),
                relativeProjectFilePaths: ["tests/Button.test.tsx"]
            ),
            packageJSONData: nil,
            nodeVersion: WebNodeVersion.parse("v22.17.1")
        )
        #expect(node22TSXPlan.launchPlan.executable == .toolchain("project-tsx"))
        #expect(node22TSXPlan.launchPlan.arguments == ["--test", "tests/Button.test.tsx"])

        let node22JSXPlan = try capability.testPlan(
            for: LanguageTestExtensionRequest(
                scope: .file(relativePath: "tests/Button.test.jsx"),
                relativeProjectFilePaths: ["tests/Button.test.jsx"]
            ),
            packageJSONData: nil,
            nodeVersion: WebNodeVersion.parse("v22.17.1")
        )
        #expect(node22JSXPlan.launchPlan.executable == .toolchain("project-tsx"))
        #expect(node22JSXPlan.launchPlan.arguments == ["--test", "tests/Button.test.jsx"])

        // `.automatic` and `.nodeStripTypes` runtimes route `.jsx`/`.tsx` safely to `project-tsx`
        let jsxAutoRunPlan = try capability.launchPlan(
            for: LanguageRunExtensionRequest(relativeFilePath: "src/Widget.jsx")
        )
        #expect(jsxAutoRunPlan.executable == .toolchain("project-tsx"))
        #expect(jsxAutoRunPlan.arguments == ["src/Widget.jsx"])

        let jsxStripRunPlan = try capability.launchPlan(
            for: LanguageRunExtensionRequest(relativeFilePath: "src/Widget.jsx"),
            runtime: .nodeStripTypes
        )
        #expect(jsxStripRunPlan.executable == .toolchain("project-tsx"))
        #expect(jsxStripRunPlan.arguments == ["src/Widget.jsx"])

        let tsxRunPlan = try capability.launchPlan(
            for: LanguageRunExtensionRequest(relativeFilePath: "src/App.tsx"),
            runtime: .nodeStripTypes,
            nodeVersion: WebNodeVersion.parse("v22.17.1")
        )
        #expect(tsxRunPlan.executable == .toolchain("project-tsx"))
        #expect(tsxRunPlan.arguments == ["src/App.tsx"])

        // `.nodeStripTypes` requires verified Node >= 22.6 for `.ts` files; nil or older Node falls back to `project-tsx`
        let tsStripUnverifiedPlan = try capability.launchPlan(
            for: LanguageRunExtensionRequest(relativeFilePath: "src/index.ts"),
            runtime: .nodeStripTypes
        )
        #expect(tsStripUnverifiedPlan.executable == .toolchain("project-tsx"))
        #expect(tsStripUnverifiedPlan.arguments == ["src/index.ts"])

        let tsStripNode20Plan = try capability.launchPlan(
            for: LanguageRunExtensionRequest(relativeFilePath: "src/index.ts"),
            runtime: .nodeStripTypes,
            nodeVersion: WebNodeVersion.parse("v20.18.0")
        )
        #expect(tsStripNode20Plan.executable == .toolchain("project-tsx"))
        #expect(tsStripNode20Plan.arguments == ["src/index.ts"])

        let tsStripNode22Plan = try capability.launchPlan(
            for: LanguageRunExtensionRequest(relativeFilePath: "src/index.ts"),
            runtime: .nodeStripTypes,
            nodeVersion: WebNodeVersion.parse("v22.17.1")
        )
        #expect(tsStripNode22Plan.executable == .toolchain("project-node"))
        #expect(tsStripNode22Plan.arguments == ["--experimental-strip-types", "src/index.ts"])

        // Project with package.json but no confirmed `scripts.test` falls back to node-test (never nonexistent `npm test`)
        let unconfirmedPkgJSPlan = try capability.testPlan(for: LanguageTestExtensionRequest(
            scope: .file(relativePath: "tests/math.test.js"),
            relativeProjectFilePaths: ["package.json", "tests/math.test.js"]
        ))
        #expect(unconfirmedPkgJSPlan.frameworkID == "node-test")
        #expect(unconfirmedPkgJSPlan.launchPlan.executable == .toolchain("project-node"))
        #expect(unconfirmedPkgJSPlan.launchPlan.arguments == ["--test", "tests/math.test.js"])

        let pkgWithoutTestScript = Data(#"{"name":"app","scripts":{"dev":"vite"}}"#.utf8)
        let noTestScriptPlan = try capability.testPlan(
            for: LanguageTestExtensionRequest(
                scope: .file(relativePath: "tests/math.test.js"),
                relativeProjectFilePaths: ["package.json", "tests/math.test.js"]
            ),
            packageJSONData: pkgWithoutTestScript
        )
        #expect(noTestScriptPlan.frameworkID == "node-test")
        #expect(noTestScriptPlan.launchPlan.executable == .toolchain("project-node"))

        // Confirmed `scripts.test` in parsed package.json uses package manager script runner
        let pkgWithCustomTestScript = Data(#"{"name":"app","scripts":{"test":"ava"}}"#.utf8)
        let customScriptPlan = try capability.testPlan(
            for: LanguageTestExtensionRequest(
                scope: .file(relativePath: "tests/math.test.js"),
                relativeProjectFilePaths: ["package.json", "pnpm-lock.yaml", "tests/math.test.js"]
            ),
            packageJSONData: pkgWithCustomTestScript
        )
        #expect(customScriptPlan.frameworkID == "pnpm")
        #expect(customScriptPlan.launchPlan.executable == .command("pnpm"))
        #expect(customScriptPlan.launchPlan.arguments == ["test", "tests/math.test.js"])

        // Reject path traversal
        #expect(throws: LanguageTestExtensionError.invalidRelativePath) {
            _ = try capability.launchPlan(for: LanguageRunExtensionRequest(relativeFilePath: "../escape.ts"))
        }
    }

    @Test
    func languageTestServicePassesPackageJSONManifestToWebTestExtensionBeforePlanning() throws {
        let workspace = URL(fileURLWithPath: "/fixture/web-manifest-test", isDirectory: true)
        let testFile = workspace.appendingPathComponent("src/math.test.ts")
        let packageJSONURL = workspace.appendingPathComponent("package.json")
        let packageJSONData = Data(#"""
        {
          "name": "vitest-zero-config",
          "packageManager": "yarn@4.5.0",
          "devDependencies": {
            "vitest": "^2.1.0"
          }
        }
        """#.utf8)

        let session = RecordingWebExecutionSession()
        let capability = WebExecutionCapability(executionSession: session)
        let support = try #require(
            OfficialPluginCatalog.manifests
                .first(where: { $0.id == PluginID(webPluginID) })?
                .languageSupports?.first
        )
        let resolver = RecordingWebExecutableResolver()
        var observedMaxBytes: Int?
        let service = LanguageTestService(
            catalog: .compatibilityFallback,
            executableResolver: resolver,
            processFactory: { UnusedWebStreamingProcess() },
            extensionRequiredLanguageIDs: [webLanguageID],
            manifestFileReader: { url, maxBytes in
                observedMaxBytes = maxBytes
                return url.standardizedFileURL == packageJSONURL.standardizedFileURL ? packageJSONData : nil
            }
        )
        #expect(service.registerLanguageTestExtension(capability, support: support))

        service.run(
            providerID: webLanguageID,
            scope: .file(testFile),
            workspaceURL: workspace,
            projectFiles: [packageJSONURL, testFile]
        )

        #expect(observedMaxBytes == 2 * 1024 * 1024)
        #expect(service.errorMessage == nil)
        #expect(service.activePlan?.frameworkID == "vitest")
        if case .command(let commandName) = resolver.lastPlan?.executable {
            #expect(commandName == "yarn")
        } else {
            Issue.record("Expected `.command(\"yarn\")` executable plan")
        }
        #expect(resolver.lastPlan?.arguments == ["vitest", "run", "src/math.test.ts"])
        #expect(session.startedRequest?.arguments == ["vitest", "run", "src/math.test.ts"])
        service.stop()

        // Oversized manifest returned by a reader is rejected safely and falls back cleanly
        let oversizedService = LanguageTestService(
            catalog: .compatibilityFallback,
            executableResolver: resolver,
            processFactory: { UnusedWebStreamingProcess() },
            extensionRequiredLanguageIDs: [webLanguageID],
            manifestFileReader: { _, maxBytes in
                Data(repeating: UInt8(ascii: " "), count: maxBytes + 1)
            }
        )
        #expect(oversizedService.registerLanguageTestExtension(capability, support: support))
        oversizedService.run(
            providerID: webLanguageID,
            scope: .file(testFile),
            workspaceURL: workspace,
            projectFiles: [packageJSONURL, testFile]
        )
        #expect(oversizedService.errorMessage == nil)
        #expect(oversizedService.activePlan?.frameworkID == "node-test")
        oversizedService.stop()
    }

    @Test
    func monorepoPackageManifestOverridesWorkspaceRootForNestedTestFiles() throws {
        let workspace = URL(fileURLWithPath: "/fixture/web-monorepo", isDirectory: true)
        let rootPkgURL = workspace.appendingPathComponent("package.json")
        let rootLockURL = workspace.appendingPathComponent("pnpm-lock.yaml")
        let fooPkgURL = workspace.appendingPathComponent("packages/foo/package.json")
        let fooTestURL = workspace.appendingPathComponent("packages/foo/src/math.test.ts")
        let barPkgURL = workspace.appendingPathComponent("packages/bar/package.json")
        let barTestURL = workspace.appendingPathComponent("packages/bar/src/bar.test.js")
        let siblingConfigURL = workspace.appendingPathComponent("packages/other/jest.config.js")

        let rootPkgData = Data(#"""
        {
          "name": "mono-root",
          "devDependencies": {
            "jest": "^29.7.0"
          },
          "scripts": {
            "test": "turbo run test"
          }
        }
        """#.utf8)
        let fooPkgData = Data(#"""
        {
          "name": "@mono/foo",
          "packageManager": "yarn@4.5.0",
          "devDependencies": {
            "vitest": "^2.1.0"
          }
        }
        """#.utf8)
        let barPkgData = Data(#"""
        {
          "name": "@mono/bar"
        }
        """#.utf8)

        let manifestsByPath: [String: Data] = [
            rootPkgURL.standardizedFileURL.path: rootPkgData,
            fooPkgURL.standardizedFileURL.path: fooPkgData,
            barPkgURL.standardizedFileURL.path: barPkgData
        ]
        let projectFiles = [
            rootPkgURL, rootLockURL, fooPkgURL, fooTestURL, barPkgURL, barTestURL, siblingConfigURL
        ]

        let session = RecordingWebExecutionSession()
        let capability = WebExecutionCapability(executionSession: session)
        let support = try #require(
            OfficialPluginCatalog.manifests
                .first(where: { $0.id == PluginID(webPluginID) })?
                .languageSupports?.first
        )
        let resolver = RecordingWebExecutableResolver()
        let service = LanguageTestService(
            catalog: .compatibilityFallback,
            executableResolver: resolver,
            processFactory: { UnusedWebStreamingProcess() },
            extensionRequiredLanguageIDs: [webLanguageID],
            manifestFileReader: { url, _ in
                manifestsByPath[url.standardizedFileURL.path]
            }
        )
        #expect(service.registerLanguageTestExtension(capability, support: support))

        // 1. Nested package `packages/foo` uses its own `package.json` (`yarn` + `vitest`),
        //    sets `workingDirectory: "packages/foo"`, and passes package-relative `src/math.test.ts`.
        service.run(
            providerID: webLanguageID,
            scope: .file(fooTestURL),
            workspaceURL: workspace,
            projectFiles: projectFiles
        )
        #expect(service.errorMessage == nil)
        #expect(service.activePlan?.frameworkID == "vitest")
        if case .command(let cmd) = resolver.lastPlan?.executable {
            #expect(cmd == "yarn")
        } else {
            Issue.record("Expected `.command(\"yarn\")` for packages/foo")
        }
        #expect(resolver.lastPlan?.workingDirectory == "packages/foo")
        #expect(resolver.lastPlan?.arguments == ["vitest", "run", "src/math.test.ts"])
        #expect(session.startedRequest?.workingDirectory == workspace.appendingPathComponent("packages/foo").standardizedFileURL.path)
        service.stop()

        // 2. Nested package `packages/bar` with no local test framework inherits hoisted root `jest`
        //    and root `pnpm-lock.yaml`, scoped to `workingDirectory: "packages/bar"`.
        service.run(
            providerID: webLanguageID,
            scope: .file(barTestURL),
            workspaceURL: workspace,
            projectFiles: projectFiles
        )
        #expect(service.errorMessage == nil)
        #expect(service.activePlan?.frameworkID == "jest")
        if case .command(let cmd) = resolver.lastPlan?.executable {
            #expect(cmd == "pnpm")
        } else {
            Issue.record("Expected `.command(\"pnpm\")` for packages/bar")
        }
        #expect(resolver.lastPlan?.workingDirectory == "packages/bar")
        #expect(resolver.lastPlan?.arguments == ["exec", "jest", "src/bar.test.js"])
        #expect(session.startedRequest?.workingDirectory == workspace.appendingPathComponent("packages/bar").standardizedFileURL.path)
        service.stop()
    }

    @Test
    func monorepoPackageLocalNodeModulesBinResolvesBeforeVersionManagerTools() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("macidea-web-monorepo-bin-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let fakeHome = tempRoot.appendingPathComponent("home", isDirectory: true)
        let workspace = tempRoot.appendingPathComponent("workspace", isDirectory: true)
        let nvmBin = fakeHome.appendingPathComponent(".nvm/versions/node/v22.17.1/bin", isDirectory: true)
        let nvmNode = nvmBin.appendingPathComponent("node")
        let nvmTSX = nvmBin.appendingPathComponent("tsx")
        let pkgBin = workspace.appendingPathComponent("packages/foo/node_modules/.bin", isDirectory: true)
        let pkgTSX = pkgBin.appendingPathComponent("tsx")
        let pkgVitest = pkgBin.appendingPathComponent("vitest")
        let pkgTSLS = pkgBin.appendingPathComponent("typescript-language-server")

        for tool in [nvmNode, nvmTSX, pkgTSX, pkgVitest, pkgTSLS] {
            try FileManager.default.createDirectory(at: tool.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("#!/bin/sh\nexit 0\n".utf8).write(to: tool)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)
        }

        let locator = FinderStubRuntimeLocator(environmentValues: ["PATH": "/usr/bin:/bin"])
        let runtimeService = ProjectRuntimeService(
            runtimeLocator: locator,
            store: WebPluginTestKeyValueStore(),
            toolDiscovery: MacRuntimeToolDiscovery(homeDirectoryURL: fakeHome)
        )
        runtimeService.openProject(at: workspace)
        let resolver = RunExecutableResolver(runtimeService: runtimeService)

        // 1. Running `packages/foo/src/index.ts` via `project-tsx` picks `packages/foo/node_modules/.bin/tsx`
        //    ahead of NVM's global `tsx` and enriches child PATH with both package bin & NVM node.
        let resolvedTSX = try resolver.resolve(
            SharedLaunchPlan(
                executable: .toolchain("project-tsx"),
                arguments: ["packages/foo/src/index.ts"],
                workingDirectory: "."
            ),
            projectURL: workspace,
            options: RunOptions()
        )
        #expect(resolvedTSX.executableURL.standardizedFileURL == pkgTSX.standardizedFileURL)
        let tsxPathParts = (resolvedTSX.environment["PATH"] ?? "").split(separator: ":").map(String.init)
        #expect(tsxPathParts.contains(pkgBin.standardizedFileURL.path))
        #expect(tsxPathParts.contains(nvmBin.standardizedFileURL.path))

        // 2. Running local `vitest` with `workingDirectory: "packages/foo"` resolves `packages/foo/node_modules/.bin/vitest`.
        let resolvedVitest = try resolver.resolve(
            SharedLaunchPlan(
                executable: .command("vitest"),
                arguments: ["run", "src/math.test.ts"],
                workingDirectory: "packages/foo"
            ),
            projectURL: workspace,
            options: RunOptions()
        )
        #expect(resolvedVitest.executableURL.standardizedFileURL == pkgVitest.standardizedFileURL)

        // 3. Missing local test runner fails cleanly instead of hitting npx/bunx registry.
        #expect(throws: RunExecutableResolutionError.self) {
            _ = try resolver.resolve(
                SharedLaunchPlan(
                    executable: .command("jest"),
                    arguments: ["src/math.test.ts"],
                    workingDirectory: "packages/foo"
                ),
                projectURL: workspace,
                options: RunOptions()
            )
        }

        // 4. Workspace-level Web LSP discovery & validation also find nested `packages/foo/node_modules/.bin/typescript-language-server`
        let commandRunner = RecordingWebLanguageToolCommandRunner()
        let toolService = LanguageServerToolService(
            runtimeService: runtimeService,
            commandRunner: commandRunner,
            settingsStore: StubWebLanguageToolSettingsStore()
        )
        let lspDescriptor = LanguageProviderDescriptor(
            id: webLanguageID,
            displayName: "TypeScript / JavaScript",
            fileExtensions: ["ts", "tsx", "js", "jsx"],
            capabilities: [.languageServer],
            activationPolicy: .onDemand,
            languageIdentifier: "javascript",
            languageServerLaunch: LanguageServerLaunchDescriptor(
                executableNames: ["typescript-language-server"],
                arguments: ["--stdio"],
                validationArguments: ["--version"]
            )
        )
        let usable = await toolService.refreshCandidates(for: lspDescriptor)
        #expect(usable.first?.executableURL.standardizedFileURL == pkgTSLS.standardizedFileURL)
        #expect(usable.first?.detail == "packages/foo/node_modules/.bin/typescript-language-server")
        let lspValidationPathParts = (commandRunner.lastEnvironment?["PATH"] ?? "").split(separator: ":").map(String.init)
        #expect(lspValidationPathParts.contains(pkgBin.standardizedFileURL.path))
        #expect(lspValidationPathParts.contains(nvmBin.standardizedFileURL.path))
    }

    @Test
    func javascriptDebugAdapterLaunchPropagatesDiscoveredNodeBinIntoPATH() throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("macidea-web-dap-path-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let fakeHome = tempRoot.appendingPathComponent("home", isDirectory: true)
        let workspace = tempRoot.appendingPathComponent("workspace", isDirectory: true)
        let nvmBin = fakeHome.appendingPathComponent(".nvm/versions/node/v22.17.1/bin", isDirectory: true)
        let nvmNode = nvmBin.appendingPathComponent("node")
        let nvmJSDebug = nvmBin.appendingPathComponent("js-debug-dap")
        let localBin = workspace.appendingPathComponent("node_modules/.bin", isDirectory: true)
        let localJSDebug = localBin.appendingPathComponent("js-debug-dap")

        for tool in [nvmNode, nvmJSDebug, localJSDebug] {
            try FileManager.default.createDirectory(at: tool.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("#!/bin/sh\nexit 0\n".utf8).write(to: tool)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)
        }

        // 1. Locator enriches PATH for NVM-installed `js-debug-dap` under minimal Finder PATH
        let nvmLocator = MacJavaScriptDebugAdapterLocator(
            environment: ["PATH": "/usr/bin:/bin"],
            homeDirectoryURL: fakeHome,
            executableOnPath: { $0 == "js-debug-dap" ? nvmJSDebug : nil }
        )
        let nvmLaunch = try nvmLocator.resolve(rootURL: workspace, nodeExecutableURL: nvmNode)
        #expect(nvmLaunch.executableURL.standardizedFileURL == nvmJSDebug.standardizedFileURL)
        let nvmPathParts = (nvmLaunch.environment["PATH"] ?? "").split(separator: ":").map(String.init)
        #expect(nvmPathParts.contains(nvmBin.standardizedFileURL.path))

        // 2. Locator enriches PATH for project-local `js-debug-dap` (no sibling `node`) with fallback NVM `node`
        let localLocator = MacJavaScriptDebugAdapterLocator(
            environment: ["PATH": "/usr/bin:/bin"],
            homeDirectoryURL: fakeHome,
            executableOnPath: { $0 == "js-debug-dap" ? localJSDebug : nil }
        )
        let localLaunch = try localLocator.resolve(rootURL: workspace, nodeExecutableURL: nvmNode)
        #expect(localLaunch.executableURL.standardizedFileURL == localJSDebug.standardizedFileURL)
        let localPathParts = (localLaunch.environment["PATH"] ?? "").split(separator: ":").map(String.init)
        #expect(localPathParts.contains(localBin.standardizedFileURL.path))
        #expect(localPathParts.contains(nvmBin.standardizedFileURL.path))

        // 3. DebugAdapterRuntimeFactory passes enriched PATH with NVM node bin to `nodeTransportFactory`
        let runtimeService = ProjectRuntimeService(
            runtimeLocator: FinderStubRuntimeLocator(environmentValues: ["PATH": "/usr/bin:/bin"]),
            store: WebPluginTestKeyValueStore(),
            toolDiscovery: MacRuntimeToolDiscovery(homeDirectoryURL: fakeHome)
        )
        runtimeService.openProject(at: workspace)

        var capturedNodeURL: URL?
        var capturedEnvironment: [String: String]?
        let factory = DebugAdapterRuntimeFactory(
            runtimeService: runtimeService,
            transportFactory: { _, _, _ in StubWebDebugAdapterTransport() },
            launches: [:],
            nodeTransportFactory: { executableURL, environment in
                capturedNodeURL = executableURL
                capturedEnvironment = environment
                return StubWebDebugAdapterTransport()
            }
        )
        let capability = WebExecutionCapability(executionSession: StubWebExecutionSession())
        let support = try #require(
            OfficialPluginCatalog.manifests
                .first(where: { $0.id == PluginID(webPluginID) })?
                .languageSupports?.first
        )
        #expect(factory.registerExtension(capability, support: support))

        let descriptor = DebugProviderDescriptor(
            id: webLanguageID,
            displayName: "Node.js",
            fileExtensions: ["ts", "js"]
        )
        let session = factory.makeSession(for: descriptor, rootURL: workspace)
        #expect(session != nil)
        #expect(capturedNodeURL?.standardizedFileURL == nvmNode.standardizedFileURL)
        let factoryPathParts = (capturedEnvironment?["PATH"] ?? "").split(separator: ":").map(String.init)
        #expect(factoryPathParts.contains(nvmBin.standardizedFileURL.path))
    }

    @Test
    func debugLaunchConfigurationResolverPreservesPackageManagerAndDebugsWebTestsAndBenchmarks() throws {
        let workspace = URL(fileURLWithPath: "/fixture/web-debug-config", isDirectory: true)
        let pkgDir = workspace.appendingPathComponent("packages/app", isDirectory: true)
        let pkgJSON = pkgDir.appendingPathComponent("package.json")
        let pnpmLock = workspace.appendingPathComponent("pnpm-lock.yaml")
        let yarnLock = workspace.appendingPathComponent("yarn.lock")
        let bunLock = workspace.appendingPathComponent("bun.lockb")
        let testFile = pkgDir.appendingPathComponent("src/math.test.ts")
        let benchFile = pkgDir.appendingPathComponent("src/math.bench.ts")

        let nodeProvider = LanguageProviderDescriptor(
            id: webLanguageID,
            displayName: "TypeScript / JavaScript",
            fileExtensions: ["ts", "tsx", "js", "jsx"],
            capabilities: [.debugAdapter],
            activationPolicy: .onDemand,
            languageIdentifier: "javascript"
        )
        let devScriptConfig = RunConfiguration(
            id: "npm:app:dev",
            name: "dev",
            kind: .process(provider: "npm.script"),
            execution: .service,
            modulePath: "packages/app",
            mainClass: nil
        )

        // 1. pnpm project debugging a package.json script uses `pnpm run dev` (not hardcoded `npm`)
        let pnpmPkgData = Data(#"{"name":"app","devDependencies":{"vitest":"^2.0.0"},"scripts":{"dev":"vite"}}"#.utf8)
        let pnpmFiles: Set<String> = [pkgJSON.standardizedFileURL.path, pnpmLock.standardizedFileURL.path]
        let pnpmResolver = DebugLaunchConfigurationResolver(
            fileExists: { pnpmFiles.contains($0.standardizedFileURL.path) },
            readData: { $0.standardizedFileURL.path == pkgJSON.standardizedFileURL.path ? pnpmPkgData : nil }
        )
        let pnpmDebugScript = try pnpmResolver.resolve(
            provider: nodeProvider,
            documentURL: pkgJSON,
            workspaceURL: workspace,
            configurations: [devScriptConfig],
            selectedConfiguration: devScriptConfig,
            options: { _ in RunOptions() }
        )
        #expect(pnpmDebugScript.arguments["runtimeExecutable"] == .string("pnpm"))
        #expect(pnpmDebugScript.arguments["runtimeArgs"] == .array([.string("run"), .string("dev")]))
        #expect(pnpmDebugScript.arguments["cwd"] == .string(pkgDir.standardizedFileURL.path))

        // 2. Yarn project (packageManager field beats lockfile) uses `yarn dev`
        let yarnPkgData = Data(#"{"name":"app","packageManager":"yarn@4.5.0","scripts":{"dev":"vite"}}"#.utf8)
        let yarnFiles: Set<String> = [pkgJSON.standardizedFileURL.path, pnpmLock.standardizedFileURL.path, yarnLock.standardizedFileURL.path]
        let yarnResolver = DebugLaunchConfigurationResolver(
            fileExists: { yarnFiles.contains($0.standardizedFileURL.path) },
            readData: { $0.standardizedFileURL.path == pkgJSON.standardizedFileURL.path ? yarnPkgData : nil }
        )
        let yarnDebugScript = try yarnResolver.resolve(
            provider: nodeProvider,
            documentURL: pkgJSON,
            workspaceURL: workspace,
            configurations: [devScriptConfig],
            selectedConfiguration: devScriptConfig,
            options: { _ in RunOptions() }
        )
        #expect(yarnDebugScript.arguments["runtimeExecutable"] == .string("yarn"))
        #expect(yarnDebugScript.arguments["runtimeArgs"] == .array([.string("dev")]))

        // 3. Bun project (`bun.lockb` beats `pnpm-lock.yaml`) uses `bun run dev`
        let bunFiles: Set<String> = [pkgJSON.standardizedFileURL.path, bunLock.standardizedFileURL.path, pnpmLock.standardizedFileURL.path]
        let bunResolver = DebugLaunchConfigurationResolver(
            fileExists: { bunFiles.contains($0.standardizedFileURL.path) },
            readData: { _ in nil }
        )
        let bunDebugScript = try bunResolver.resolve(
            provider: nodeProvider,
            documentURL: pkgJSON,
            workspaceURL: workspace,
            configurations: [devScriptConfig],
            selectedConfiguration: devScriptConfig,
            options: { _ in RunOptions() }
        )
        #expect(bunDebugScript.arguments["runtimeExecutable"] == .string("bun"))
        #expect(bunDebugScript.arguments["runtimeArgs"] == .array([.string("run"), .string("dev")]))

        // 4. `resolveLanguageTest` supports `"node"` for Vitest test cases AND benchmarks
        let vitestDebugTest = try pnpmResolver.resolveLanguageTest(
            provider: nodeProvider,
            scope: .testCase(identifier: "adds values", fileURL: testFile),
            workspaceURL: workspace,
            configurations: [devScriptConfig],
            selectedConfiguration: nil,
            options: { _ in RunOptions() }
        )
        #expect(vitestDebugTest.arguments["type"] == .string("pwa-node"))
        #expect(vitestDebugTest.arguments["cwd"] == .string(pkgDir.standardizedFileURL.path))
        #expect(vitestDebugTest.arguments["runtimeExecutable"] == .string("pnpm"))
        #expect(vitestDebugTest.arguments["runtimeArgs"] == .array([
            .string("exec"), .string("vitest"), .string("run"),
            .string("src/math.test.ts"), .string("-t"), .string("adds values")
        ]))

        let vitestDebugBench = try pnpmResolver.resolveLanguageTest(
            provider: nodeProvider,
            scope: .testCase(identifier: "bench:fast multiply", fileURL: benchFile),
            workspaceURL: workspace,
            configurations: [devScriptConfig],
            selectedConfiguration: nil,
            options: { _ in RunOptions() }
        )
        #expect(vitestDebugBench.name == "fast multiply")
        #expect(vitestDebugBench.arguments["runtimeArgs"] == .array([
            .string("exec"), .string("vitest"), .string("bench"), .string("--run"),
            .string("src/math.bench.ts"), .string("-t"), .string("fast multiply")
        ]))

        // 5. npm/Bun Vitest & `tsx` DAP launches resolve project-local `node_modules/.bin/<tool>`
        let localVitest = pkgDir.appendingPathComponent("node_modules/.bin/vitest")
        let rootTSX = workspace.appendingPathComponent("node_modules/.bin/tsx")
        let npmLocalFiles: Set<String> = [
            pkgJSON.standardizedFileURL.path,
            localVitest.standardizedFileURL.path,
            rootTSX.standardizedFileURL.path
        ]
        let npmVitestResolver = DebugLaunchConfigurationResolver(
            fileExists: { npmLocalFiles.contains($0.standardizedFileURL.path) },
            readData: { $0.standardizedFileURL.path == pkgJSON.standardizedFileURL.path ? pnpmPkgData : nil }
        )
        let npmDebugVitest = try npmVitestResolver.resolveLanguageTest(
            provider: nodeProvider,
            scope: .file(testFile),
            workspaceURL: workspace,
            configurations: [],
            selectedConfiguration: nil,
            options: { _ in RunOptions() }
        )
        #expect(npmDebugVitest.arguments["runtimeExecutable"] == .string(localVitest.standardizedFileURL.path))
        #expect(npmDebugVitest.arguments["runtimeArgs"] == .array([.string("run"), .string("src/math.test.ts")]))

        let plainTSResolver = DebugLaunchConfigurationResolver(
            fileExists: { npmLocalFiles.contains($0.standardizedFileURL.path) },
            readData: { _ in Data(#"{"name":"app"}"#.utf8) }
        )
        let tsNodeTestDebug = try plainTSResolver.resolveLanguageTest(
            provider: nodeProvider,
            scope: .file(testFile),
            workspaceURL: workspace,
            configurations: [],
            selectedConfiguration: nil,
            options: { _ in RunOptions() }
        )
        #expect(tsNodeTestDebug.arguments["runtimeExecutable"] == .string(rootTSX.standardizedFileURL.path))
        #expect(tsNodeTestDebug.arguments["runtimeArgs"] == .array([.string("--test"), .string("src/math.test.ts")]))
    }

    @Test
    func webLanguageServerPreservesPerExtensionDocumentLanguageIDsOnSync() async throws {
        let runtime = ModuleRuntime()
        let workspace = BuiltInModuleCatalog.manifest(for: .workspace)!
        try runtime.register(ModuleFactory(manifest: workspace) {
            WebPluginTestWorkspaceModule(manifest: workspace)
        })
        for factory in try WebSupportPluginEntrypoint().moduleFactories(context: .empty) {
            try runtime.register(factory)
        }
        try runtime.validateGraph()

        do {
            let provider = try #require(
                try await runtime.activateCapability(.languageServerExtension(webLanguageID))
                    as? any LanguageServerExtensionProviding
            )
            let support = try #require(
                OfficialPluginCatalog.manifests
                    .first(where: { $0.id == PluginID(webPluginID) })?
                    .languageSupports?.first
            )
            let recordingSession = RecordingWebLanguageServerSession()
            let factory = RecordingWebLanguageProviderRuntimeFactory(session: recordingSession)
            let manager = LanguageToolingSessionManager(
                catalog: .compatibilityFallback,
                runtimeFactory: factory,
                extensionRequiredProviderIDs: [webLanguageID]
            )
            #expect(manager.registerLanguageServerExtension(provider, support: support))

            let root = URL(fileURLWithPath: "/fixture/web-lsp", isDirectory: true)
            let cases: [(file: String, expectedLanguageID: String)] = [
                ("src/app.js", "javascript"),
                ("src/esm.mjs", "javascript"),
                ("src/cjs.cjs", "javascript"),
                ("src/Widget.jsx", "javascriptreact"),
                ("src/service.ts", "typescript"),
                ("src/util.mts", "typescript"),
                ("src/types.cts", "typescript"),
                ("src/Page.tsx", "typescriptreact")
            ]
            for entry in cases {
                try manager.synchronizeLanguageServer(
                    for: root.appendingPathComponent(entry.file),
                    text: "export const ok = 1;\n",
                    rootURL: root
                )
            }
            #expect(recordingSession.synchronizedLanguageIDs == cases.map(\.expectedLanguageID))
            manager.unregisterLanguageServerExtension(languageID: webLanguageID)
            #expect(!recordingSession.isRunning)
        } catch {
            await runtime.shutdownAll()
            throw error
        }
        await runtime.shutdownAll()
    }

    @Test
    func finderLaunchChildEnvironmentPropagatesDiscoveredNodeManagerBinsIntoPATH() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("macidea-web-path-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let fakeHome = tempRoot.appendingPathComponent("home", isDirectory: true)
        let workspace = tempRoot.appendingPathComponent("workspace", isDirectory: true)
        let nvmBin = fakeHome.appendingPathComponent(".nvm/versions/node/v22.17.1/bin", isDirectory: true)
        let localBin = workspace.appendingPathComponent("node_modules/.bin", isDirectory: true)
        let nvmNode = nvmBin.appendingPathComponent("node")
        let nvmNpm = nvmBin.appendingPathComponent("npm")
        let localTSX = localBin.appendingPathComponent("tsx")
        let localTSLS = localBin.appendingPathComponent("typescript-language-server")

        for tool in [nvmNode, nvmNpm, localTSX, localTSLS] {
            try FileManager.default.createDirectory(at: tool.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("#!/bin/sh\nexit 0\n".utf8).write(to: tool)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)
        }

        let locator = FinderStubRuntimeLocator(environmentValues: ["PATH": "/usr/bin:/bin"])
        let runtimeService = ProjectRuntimeService(
            runtimeLocator: locator,
            store: WebPluginTestKeyValueStore(),
            toolDiscovery: MacRuntimeToolDiscovery(homeDirectoryURL: fakeHome)
        )
        runtimeService.openProject(at: workspace)

        // 1. RunExecutableResolver `.command("npm")` propagates NVM bin dir into child PATH
        let resolver = RunExecutableResolver(runtimeService: runtimeService)
        let npmResolved = try resolver.resolve(
            SharedLaunchPlan(executable: .command("npm"), arguments: ["run", "dev"], workingDirectory: "."),
            projectURL: workspace,
            options: RunOptions()
        )
        #expect(npmResolved.executableURL.standardizedFileURL == nvmNpm.standardizedFileURL)
        let npmPathParts = (npmResolved.environment["PATH"] ?? "").split(separator: ":").map(String.init)
        #expect(npmPathParts.contains(nvmBin.standardizedFileURL.path))

        // 2. RunExecutableResolver `.toolchain("project-tsx")` propagates BOTH node_modules/.bin AND NVM node dir
        let tsxResolved = try resolver.resolve(
            SharedLaunchPlan(executable: .toolchain("project-tsx"), arguments: ["src/index.ts"], workingDirectory: "."),
            projectURL: workspace,
            options: RunOptions()
        )
        #expect(tsxResolved.executableURL.standardizedFileURL == localTSX.standardizedFileURL)
        let tsxPathParts = (tsxResolved.environment["PATH"] ?? "").split(separator: ":").map(String.init)
        #expect(tsxPathParts.contains(localBin.standardizedFileURL.path))
        #expect(tsxPathParts.contains(nvmBin.standardizedFileURL.path))

        // 3. StdioLanguageProviderRuntime propagates BOTH local LSP bin dir AND NVM node dir into LSP child PATH
        let fakeCore = RecordingWebLSPCore()
        let descriptor = LanguageProviderDescriptor(
            id: webLanguageID,
            displayName: "TypeScript / JavaScript",
            fileExtensions: ["ts", "tsx", "js", "jsx"],
            capabilities: [.languageServer],
            activationPolicy: .onDemand,
            languageIdentifier: "javascript"
        )
        let lspRuntime = StdioLanguageProviderRuntime(
            descriptor: descriptor,
            runtimeService: runtimeService,
            languageServerLaunch: LanguageServerLaunchDescriptor(
                executableNames: ["typescript-language-server"],
                arguments: ["--stdio"]
            ),
            languageServerCore: fakeCore,
            moduleID: .languageServerExtension(webLanguageID)
        )
        let session = try #require(lspRuntime.makeLanguageServerSession())
        try session.start(rootURL: workspace, workspaceFingerprint: nil)
        defer { session.stop() }
        let lspPathParts = (fakeCore.startedEnvironment?["PATH"] ?? "").split(separator: ":").map(String.init)
        #expect(lspPathParts.contains(localBin.standardizedFileURL.path))
        #expect(lspPathParts.contains(nvmBin.standardizedFileURL.path))

        // 4. Explicit PATH node runtime is NEVER shadowed by fallback NVM node when launching local LSP wrapper
        let customNodeBin = tempRoot.appendingPathComponent("custom-node-20/bin", isDirectory: true)
        let customNode = customNodeBin.appendingPathComponent("node")
        try FileManager.default.createDirectory(at: customNodeBin, withIntermediateDirectories: true)
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: customNode)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: customNode.path)

        let customLSPCore = RecordingWebLSPCore()
        let customLSPRuntime = StdioLanguageProviderRuntime(
            descriptor: descriptor,
            runtimeService: runtimeService,
            languageServerLaunch: LanguageServerLaunchDescriptor(
                executableNames: ["typescript-language-server"],
                arguments: ["--stdio"],
                environment: ["PATH": "\(customNodeBin.standardizedFileURL.path):/usr/bin:/bin"]
            ),
            languageServerCore: customLSPCore,
            moduleID: .languageServerExtension(webLanguageID)
        )
        let customSession = try #require(customLSPRuntime.makeLanguageServerSession())
        try customSession.start(rootURL: workspace, workspaceFingerprint: nil)
        defer { customSession.stop() }
        let customLSPPathParts = (customLSPCore.startedEnvironment?["PATH"] ?? "").split(separator: ":").map(String.init)
        let customIndex = try #require(customLSPPathParts.firstIndex(of: customNodeBin.standardizedFileURL.path))
        if let fallbackIndex = customLSPPathParts.firstIndex(of: nvmBin.standardizedFileURL.path) {
            #expect(customIndex < fallbackIndex)
        }

        // 5. LanguageServerToolService validation (`--version`) also enriches child PATH with local bin & fallback NVM node
        let commandRunner = RecordingWebLanguageToolCommandRunner()
        let toolService = LanguageServerToolService(
            runtimeService: runtimeService,
            commandRunner: commandRunner,
            settingsStore: StubWebLanguageToolSettingsStore()
        )
        let validatedDescriptor = LanguageProviderDescriptor(
            id: webLanguageID,
            displayName: "TypeScript / JavaScript",
            fileExtensions: ["ts", "tsx", "js", "jsx"],
            capabilities: [.languageServer],
            activationPolicy: .onDemand,
            languageIdentifier: "javascript",
            languageServerLaunch: LanguageServerLaunchDescriptor(
                executableNames: ["typescript-language-server"],
                arguments: ["--stdio"],
                validationArguments: ["--version"]
            )
        )
        let usable = await toolService.refreshCandidates(for: validatedDescriptor)
        #expect(usable.first?.executableURL.standardizedFileURL == localTSLS.standardizedFileURL)
        let validationPathParts = (commandRunner.lastEnvironment?["PATH"] ?? "").split(separator: ":").map(String.init)
        #expect(validationPathParts.contains(localBin.standardizedFileURL.path))
        #expect(validationPathParts.contains(nvmBin.standardizedFileURL.path))
    }

    // MARK: - tsconfig.json, Toolchain Discovery & LSP Configuration

    @Test
    func tsConfigJSONCParsingAndLSPResolutionProvideGracefulFallback() throws {
        let tsConfigData = Data(#"""
        {
          // Base TypeScript configuration
          "extends": "./tsconfig.base.json",
          "compilerOptions": {
            "target": "ES2022",
            "module": "ESNext",
            /* Bundler resolution */
            "moduleResolution": "Bundler",
            "jsx": "react-jsx",
            "strict": true,
            "noEmit": true,
            "rootDir": "src", // comment after value
            "outDir": "dist",
          },
        }
        """#.utf8)

        let summary = try WebProjectDetector.parseTSConfig(tsConfigData)
        #expect(summary.isTypeScriptProject)
        #expect(summary.target == "ES2022")
        #expect(summary.module == "ESNext")
        #expect(summary.moduleResolution == "Bundler")
        #expect(summary.jsx == "react-jsx")
        #expect(summary.strict == true)
        #expect(summary.noEmit == true)
        #expect(summary.extendsPath == "./tsconfig.base.json")

        let initOpts = WebLanguageServerCapability.initializationOptions(
            tsConfig: summary,
            tsServerPath: "/fixture/workspace/node_modules/typescript/lib/tsserver.js"
        )
        if case .object(let root) = initOpts {
            #expect(root["hostInfo"] == .string("MacIDEA"))
            #expect(root["tsserver"] == .object(["path": .string("/fixture/workspace/node_modules/typescript/lib/tsserver.js")]))
        } else {
            Issue.record("Expected object initializationOptions")
        }

        // Injectable discovery prioritizing node_modules/.bin and newest NVM semver without personal paths
        let fakeHome = "/fixture/home"
        let fakeWorkspace = "/fixture/app"
        let existingExecutables: Set<String> = [
            "\(fakeWorkspace)/node_modules/.bin/typescript-language-server",
            "\(fakeHome)/.nvm/versions/node/v20.11.0/bin/node",
            "\(fakeHome)/.nvm/versions/node/v22.17.1/bin/node",
            "\(fakeHome)/.nvm/versions/node/v22.17.1/bin/js-debug-dap",
            "\(fakeHome)/.nvm/versions/node/v9.11.0/bin/node",
            "\(fakeHome)/.volta/bin/pnpm",
            "\(fakeHome)/.bun/bin/bun",
            "/opt/homebrew/bin/vscode-html-language-server"
        ]
        let discovery = WebToolchainDiscovery(
            environment: ["PATH": "/usr/bin"],
            homeDirectoryPath: fakeHome,
            isExecutable: { existingExecutables.contains($0) },
            directoryEntries: { dir in
                if dir == "\(fakeHome)/.nvm/versions/node" {
                    return ["v9.11.0", "v20.11.0", "v22.17.1"]
                }
                return []
            }
        )

        let snapshot = discovery.discoverSnapshot(workspacePath: fakeWorkspace)
        #expect(snapshot.node?.executablePath == "\(fakeHome)/.nvm/versions/node/v22.17.1/bin/node")
        #expect(snapshot.node?.source == .nvm)
        #expect(snapshot.node?.versionHint == "v22.17.1")
        #expect(snapshot.pnpm?.source == .volta)
        #expect(snapshot.bun?.source == .bun)
        #expect(snapshot.typescriptLanguageServer?.source == .projectLocal)
        #expect(discovery.candidates(for: "js-debug-dap", workspacePath: fakeWorkspace).first?.source == .nvm)

        let tsResolution = WebLanguageServerCapability.resolveServer(
            role: .typeScript,
            discovery: discovery,
            workspacePath: fakeWorkspace
        )
        #expect(tsResolution.isAvailable)

        let htmlResolution = WebLanguageServerCapability.resolveServer(
            role: .html,
            discovery: discovery,
            workspacePath: fakeWorkspace
        )
        #expect(htmlResolution.isAvailable)

        // CSS LSP absent -> graceful unavailable fallback with install guidance
        let cssResolution = WebLanguageServerCapability.resolveServer(
            role: .css,
            discovery: discovery,
            workspacePath: fakeWorkspace
        )
        #expect(!cssResolution.isAvailable)
        if case .unavailable(let cfg, let hint) = cssResolution {
            #expect(cfg.executableNames == ["vscode-css-language-server"])
            #expect(hint.contains("vscode-langservers-extracted"))
        } else {
            Issue.record("Expected unavailable fallback for missing CSS language server")
        }
    }

    // MARK: - Diagnostics, Formatters & Declarative Pack Coordination

    @Test
    func toolActionPlannerBuildsDiagnosticsAndFormatterPlansAndParsesTSCOutput() throws {
        let planner = WebToolActionCapability()

        let tscPlan = try planner.plan(for: WebToolActionRequest(
            action: .typeCheck(tsConfigPath: "tsconfig.json"),
            packageManager: .pnpm
        ))
        #expect(tscPlan.executable == .companion("pnpm"))
        #expect(tscPlan.arguments == ["exec", "tsc", "--noEmit", "-p", "tsconfig.json"])

        let nodeCheck = try planner.plan(for: WebToolActionRequest(
            action: .syntaxCheck(relativeFilePath: "scripts/release.mjs")
        ))
        #expect(nodeCheck.executable == .companion("node"))
        #expect(nodeCheck.arguments == ["--check", "scripts/release.mjs"])

        let formatPlan = try planner.plan(for: WebToolActionRequest(
            action: .formatWrite(paths: ["src"]),
            packageManager: .npm,
            detectedFormatters: [.biome, .prettier]
        ))
        #expect(formatPlan.executable == .companion("biome"))
        #expect(formatPlan.arguments == ["check", "--write", "src"])

        let tscOutput = """
        src/index.ts(12,5): error TS2322: Type '(string | undefined)' is not assignable to type 'number'.
        app/(auth)/login/page.tsx(8,3): error TS2304: Cannot find name 'Foo' (did you mean 'Bar'?).
        src/utils.ts(4,10): warning TS6133: 'unused' is declared but its value is never read.
        """
        let parsed = WebToolActionCapability.parseTypeScriptDiagnostics(tscOutput)
        #expect(parsed == [
            WebParsedDiagnostic(
                filePath: "src/index.ts",
                line: 12,
                column: 5,
                severity: .error,
                code: "TS2322",
                message: "Type '(string | undefined)' is not assignable to type 'number'."
            ),
            WebParsedDiagnostic(
                filePath: "app/(auth)/login/page.tsx",
                line: 8,
                column: 3,
                severity: .error,
                code: "TS2304",
                message: "Cannot find name 'Foo' (did you mean 'Bar'?)."
            ),
            WebParsedDiagnostic(
                filePath: "src/utils.ts",
                line: 4,
                column: 10,
                severity: .warning,
                code: "TS6133",
                message: "'unused' is declared but its value is never read."
            )
        ])

        // Verify WebExecutionCapability exposes ProjectToolActionProviding & DocumentRunnableProviding
        let execCapability = WebExecutionCapability(executionSession: StubWebExecutionSession())
        let buildAction = try execCapability.toolPlan(for: ProjectToolActionRequest(action: .build, directory: "."))
        #expect(buildAction.executable == .companion("tsc"))
        #expect(buildAction.arguments == ["--noEmit"])
        let formatAction = try execCapability.toolPlan(for: ProjectToolActionRequest(action: .checkFormatting, directory: "."))
        #expect(formatAction.executable == .companion("prettier"))
        #expect(formatAction.arguments == ["--check", "."])
        #expect(throws: WebToolActionError.unsupportedAction(.moduleTidy)) {
            _ = try execCapability.toolPlan(for: ProjectToolActionRequest(action: .moduleTidy, directory: "."))
        }

        var capabilityRunnables: [DocumentRunnable] = []
        execCapability.runnables(
            documentURL: URL(fileURLWithPath: "/fixture/web/package.json"),
            text: #"{"name":"demo","scripts":{"dev":"vite","test":"vitest run"}}"#,
            revision: 1
        ) { result in
            if case .success(let set) = result { capabilityRunnables = set.runnables }
        }
        #expect(Set(capabilityRunnables.map(\.displayName)) == ["dev", "test"])

        // Verify host editor DocumentRunnableDiscovery wires Web files & package.json gated by language enablement
        let pkgURL = URL(fileURLWithPath: "/fixture/web/package.json")
        let tsTestURL = URL(fileURLWithPath: "/fixture/web/src/calc.test.ts")
        let tsEntryURL = URL(fileURLWithPath: "/fixture/web/src/index.ts")
        #expect(DocumentRunnableDiscovery.languageID(for: pkgURL) == "node")
        #expect(DocumentRunnableDiscovery.languageID(for: tsTestURL) == "node")
        #expect(DocumentRunnableDiscovery.languageID(for: tsEntryURL) == "node")

        let editorPkgRunnables = DocumentRunnableDiscovery.discover(
            in: "{\n  \"name\": \"demo\",\n  \"scripts\": { \"dev\": \"vite\", \"test\": \"vitest run\" }\n}\n",
            url: pkgURL,
            isLanguageEnabled: { $0 == "node" }
        )
        #expect(editorPkgRunnables.map(\.displayName) == ["dev", "test"])
        #expect(editorPkgRunnables.allSatisfy { $0.line == 3 })

        let editorDisabledRunnables = DocumentRunnableDiscovery.discover(
            in: "test(\"adds\", () => {});\n",
            url: tsTestURL,
            isLanguageEnabled: { _ in false }
        )
        #expect(editorDisabledRunnables.isEmpty)

        let editorTestRunnables = DocumentRunnableDiscovery.discover(
            in: "describe(\"Math\", () => {\n  it(\"adds\", () => {});\n});\n",
            url: tsTestURL,
            isLanguageEnabled: { $0 == "node" }
        )
        #expect(editorTestRunnables.map(\.displayName) == ["Math", "adds"])
        #expect(editorTestRunnables.map(\.line) == [1, 2])

        let defaultExportEntry = DocumentRunnableDiscovery.discover(
            in: "export default function main() {\n  console.log('ok');\n}\n",
            url: URL(fileURLWithPath: "/fixture/web/src/worker.ts"),
            isLanguageEnabled: { $0 == "node" }
        )
        #expect(defaultExportEntry.map(\.displayName) == ["main"])
        #expect(defaultExportEntry.map(\.line) == [1])

        let constMainEntry = DocumentRunnableDiscovery.discover(
            in: "const main = async () => {\n  console.log('ok');\n};\n",
            url: URL(fileURLWithPath: "/fixture/web/src/job.ts"),
            isLanguageEnabled: { $0 == "node" }
        )
        #expect(constMainEntry.map(\.displayName) == ["main"])
        #expect(constMainEntry.map(\.line) == [1])
    }

    @Test
    func webSupportCoordinatesCleanlyWithDeclarativeWebLanguagePacksWithoutCollisions() throws {
        let repoRoot = Self.repoRootURL()
        let webManifestURL = repoRoot.appendingPathComponent("Plugins/mac/Official/WebSupport/plugin.json")
        let webManifest = try JSONDecoder().decode(PluginManifest.self, from: Data(contentsOf: webManifestURL))

        let packJSONURL = repoRoot.appendingPathComponent("Plugins/mac/Official/LanguagePacks/pack.json")
        let packRoot = try #require(
            try JSONSerialization.jsonObject(with: Data(contentsOf: packJSONURL)) as? [String: Any]
        )
        let languages = try #require(packRoot["languages"] as? [[String: Any]])
        let declarativePluginIDs = Set(languages.compactMap { $0["pluginID"] as? String })
        let declarativeLanguageIDs = Set(languages.compactMap { ($0["support"] as? [String: Any])?["id"] as? String })
        let declarativeExtensions = Set(languages.flatMap {
            (($0["support"] as? [String: Any])?["fileExtensions"] as? [String]) ?? []
        })

        // Verify zero plugin ID, language ID, or file extension collisions with HTML/CSS/Vue/Svelte packs.
        #expect(!declarativePluginIDs.contains(webManifest.id.rawValue))
        for support in webManifest.languageSupports ?? [] {
            #expect(!declarativeLanguageIDs.contains(support.id))
            #expect(Set(support.fileExtensions).isDisjoint(with: declarativeExtensions))
        }
        #expect(declarativePluginIDs.contains("dev.macidea.plugin.html-support"))
        #expect(declarativePluginIDs.contains("dev.macidea.plugin.css-support"))

        // Verify syntax JSON decodes cleanly with full enrichment metadata.
        let definitions = try MacPluginPackageStore.loadSyntaxDefinitions(
            at: repoRoot.appendingPathComponent("Plugins/mac/Official/WebSupport", isDirectory: true),
            manifest: webManifest
        )
        #expect(definitions.count == 1)
        #expect(definitions[0].profile == WebSyntaxProfiles.node)
        #expect(definitions[0].enrichment == WebSyntaxProfiles.nodeEnrichment)
    }

    // MARK: - Built Native Bundle & Real Node.js Execution Smoke Test

    @Test
    func hostRuntimeToolDiscoveryFindsProjectLocalAndVersionManagerNodeTools() throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("macidea-web-discovery-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let fakeHome = tempRoot.appendingPathComponent("home", isDirectory: true)
        let workspace = tempRoot.appendingPathComponent("workspace", isDirectory: true)
        let localTSC = workspace.appendingPathComponent("node_modules/.bin/tsc")
        let nvmOldNode = fakeHome.appendingPathComponent(".nvm/versions/node/v20.11.0/bin/node")
        let nvmNewNode = fakeHome.appendingPathComponent(".nvm/versions/node/v22.17.1/bin/node")
        let nvmJSDebugDAP = fakeHome.appendingPathComponent(".nvm/versions/node/v22.17.1/bin/js-debug-dap")
        let fnmYarn = fakeHome.appendingPathComponent(".fnm/node-versions/v22.12.0/installation/bin/yarn")
        let voltaPnpm = fakeHome.appendingPathComponent(".volta/bin/pnpm")
        let bunBin = fakeHome.appendingPathComponent(".bun/bin/bun")

        for toolURL in [localTSC, nvmOldNode, nvmNewNode, nvmJSDebugDAP, fnmYarn, voltaPnpm, bunBin] {
            try FileManager.default.createDirectory(
                at: toolURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try Data("#!/bin/sh\nexit 0\n".utf8).write(to: toolURL)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: toolURL.path)
        }

        let discovery = MacRuntimeToolDiscovery(homeDirectoryURL: fakeHome)
        let emptyEnv: [String: String] = ["PATH": ""]

        let tscCandidates = discovery.candidates(for: "tsc", projectURL: workspace, environment: emptyEnv)
        #expect(tscCandidates.first?.executableURL.standardizedFileURL == localTSC.standardizedFileURL)
        #expect(tscCandidates.first?.source == .project)

        let nodeCandidates = discovery.candidates(for: "node", projectURL: workspace, environment: emptyEnv)
        #expect(nodeCandidates.first?.executableURL.standardizedFileURL == nvmNewNode.standardizedFileURL)

        let jsDebugCandidates = discovery.candidates(for: "js-debug-dap", projectURL: workspace, environment: emptyEnv)
        #expect(jsDebugCandidates.first?.executableURL.standardizedFileURL == nvmJSDebugDAP.standardizedFileURL)

        let yarnCandidates = discovery.candidates(for: "yarn", projectURL: workspace, environment: emptyEnv)
        #expect(yarnCandidates.first?.executableURL.standardizedFileURL == fnmYarn.standardizedFileURL)

        let pnpmCandidates = discovery.candidates(for: "pnpm", projectURL: workspace, environment: emptyEnv)
        #expect(pnpmCandidates.first?.executableURL.standardizedFileURL == voltaPnpm.standardizedFileURL)

        let bunCandidates = discovery.candidates(for: "bun", projectURL: workspace, environment: emptyEnv)
        #expect(bunCandidates.first?.executableURL.standardizedFileURL == bunBin.standardizedFileURL)
    }

    @Test
    func realWebSupportBundlePassesOfficialPluginVerifierOutOfProcessWhenBuilt() async throws {
        let repoRoot = Self.repoRootURL()
        let archTriple: String
        #if arch(arm64)
        archTriple = "arm64-apple-macosx"
        #else
        archTriple = "x86_64-apple-macosx"
        #endif
        let buildRoot = repoRoot.appendingPathComponent(".build/\(archTriple)/debug", isDirectory: true)
        let verifierBinary = buildRoot.appendingPathComponent("MacIDEAOfficialPluginVerifier")
        let builtPackageURL = buildRoot.appendingPathComponent(
            "OfficialPlugins/dev.macidea.plugin.web-support",
            isDirectory: true
        )
        guard FileManager.default.isExecutableFile(atPath: verifierBinary.path),
              FileManager.default.fileExists(atPath: builtPackageURL.appendingPathComponent("WebSupport.bundle").path) else {
            // Bundle verification runs unconditionally in scripts/verify-official-plugins.sh;
            // skip gracefully when `swift test` runs before `build-official-plugins.sh`.
            return
        }

        let manifest = try JSONDecoder().decode(
            PluginManifest.self,
            from: Data(contentsOf: builtPackageURL.appendingPathComponent("plugin.json"))
        )
        #expect(OfficialPluginCatalog.manifests.contains(manifest))

        // Execute OfficialPluginVerifier out-of-process so WebSupport.bundle loads cleanly
        // without colliding Objective-C class symbols against the statically linked test bundle.
        let registry = ManagedProcessRegistry()
        let host = MacLanguageExecutionHost(processRegistry: registry)
        let result = try await runBoundedSession(
            host: host,
            executablePath: verifierBinary.path,
            arguments: [builtPackageURL.path],
            workingDirectory: repoRoot.path,
            operationID: "web-official-plugin-verifier"
        )
        #expect(result.exitCode == 0)
        #expect(result.output.contains("Verified current dev.macidea.plugin.web-support"))
        #expect(registry.processIDs(for: .languageExecutionExtension(webLanguageID)).isEmpty)
    }

    @Test
    func realNodeJSSmokeExecutesJSAndTypeScriptPlansThroughExecutionHost() async throws {
        let discovery = MacRuntimeToolDiscovery()
        guard let nodeCandidate = discovery.candidates(
            for: "node",
            projectURL: nil,
            environment: ProcessInfo.processInfo.environment
        ).first else {
            // Skip cleanly on hosts without Node.js installed.
            return
        }

        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("macidea-web-smoke-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        // 1. Execute a real JavaScript file via WebExecutionCapability's launch plan.
        let jsFile = tempRoot.appendingPathComponent("hello.mjs")
        try Data("console.log('MACIDEA_JS_OK:' + (20 + 22));\n".utf8).write(to: jsFile)

        // 2. Execute a real Node test file via WebExecutionCapability's `node --test` plan.
        let testFile = tempRoot.appendingPathComponent("sum.test.mjs")
        try Data("""
        import test from 'node:test';
        import assert from 'node:assert/strict';
        test('adds numbers', () => {
          assert.equal(2 + 3, 5);
        });
        """.utf8).write(to: testFile)

        let registry = ManagedProcessRegistry()
        let host = MacLanguageExecutionHost(processRegistry: registry)
        let capability = WebExecutionCapability(
            executionSession: host.makeSession(ownerModuleID: .languageExecutionExtension(webLanguageID))
        )

        let jsPlan = try capability.launchPlan(
            for: LanguageRunExtensionRequest(relativeFilePath: "hello.mjs"),
            runtime: .node
        )
        let jsResult = try await runBoundedSession(
            host: host,
            executablePath: nodeCandidate.executableURL.path,
            arguments: jsPlan.arguments,
            workingDirectory: tempRoot.path,
            operationID: "web-smoke-js"
        )
        #expect(jsResult.exitCode == 0)
        #expect(jsResult.output.contains("MACIDEA_JS_OK:42"))

        let nodeTestPlan = try capability.testPlan(for: LanguageTestExtensionRequest(
            scope: .file(relativePath: "sum.test.mjs"),
            relativeProjectFilePaths: ["sum.test.mjs"]
        ))
        #expect(nodeTestPlan.frameworkID == "node-test")
        let testResult = try await runBoundedSession(
            host: host,
            executablePath: nodeCandidate.executableURL.path,
            arguments: nodeTestPlan.launchPlan.arguments,
            workingDirectory: tempRoot.path,
            operationID: "web-smoke-test"
        )
        #expect(testResult.exitCode == 0)
        #expect(testResult.output.contains("adds numbers"))

        // 3. Execute a real TypeScript file via `node --experimental-strip-types` when Node >= 22.6.
        let tsFile = tempRoot.appendingPathComponent("typed.ts")
        try Data("""
        const greet = (name: string, count: number): string => `MACIDEA_TS_OK:${name}:${count}`;
        console.log(greet("WebSupport", 7));
        """.utf8).write(to: tsFile)

        let versionResult = try await runBoundedSession(
            host: host,
            executablePath: nodeCandidate.executableURL.path,
            arguments: ["--version"],
            workingDirectory: tempRoot.path,
            operationID: "web-smoke-version"
        )
        #expect(versionResult.exitCode == 0)
        let parsedNodeVersion = WebNodeVersion.parse(versionResult.output)
        if let parsedNodeVersion, parsedNodeVersion.supportsExperimentalStripTypes {
            let tsPlan = try capability.launchPlan(
                for: LanguageRunExtensionRequest(relativeFilePath: "typed.ts"),
                runtime: .nodeStripTypes,
                nodeVersion: parsedNodeVersion
            )
            #expect(tsPlan.executable == .toolchain("project-node"))
            #expect(tsPlan.arguments == ["--experimental-strip-types", "typed.ts"])
            let tsResult = try await runBoundedSession(
                host: host,
                executablePath: nodeCandidate.executableURL.path,
                arguments: tsPlan.arguments,
                workingDirectory: tempRoot.path,
                operationID: "web-smoke-ts"
            )
            #expect(tsResult.exitCode == 0)
            #expect(tsResult.output.contains("MACIDEA_TS_OK:WebSupport:7"))
        }

        // Confirm zero leftover child processes remain tracked.
        #expect(registry.processIDs(for: .service).isEmpty)
        #expect(registry.processIDs(for: .languageExecutionExtension(webLanguageID)).isEmpty)
    }

    // MARK: - Helpers

    private func runBoundedSession(
        host: MacLanguageExecutionHost,
        executablePath: String,
        arguments: [String],
        workingDirectory: String,
        operationID: String
    ) async throws -> (exitCode: Int32, output: String) {
        let session = host.makeSession(ownerModuleID: .languageExecutionExtension(webLanguageID))
        let collector = SmokeOutputCollector()
        let finished = TestGate()
        session.onOutput = { chunk in collector.append(chunk) }
        session.onTermination = { code in
            collector.recordExitCode(code)
            finished.open()
        }
        defer { session.stop() }

        try session.start(LanguageExecutionProcessRequest(
            operationID: operationID,
            executablePath: executablePath,
            arguments: arguments,
            workingDirectory: workingDirectory,
            environment: ProcessInfo.processInfo.environment
        ))

        let completed = await finished.waitUntilOpen(timeout: .seconds(5))
        if !completed {
            _ = await session.stopAndWait()
            Issue.record("Bounded Node.js execution timed out for \(operationID)")
        }
        return (collector.exitCode, collector.output)
    }

    private static func repoRootURL() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }
}

private final class SmokeOutputCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var chunks: [String] = []
    private var code: Int32 = -1

    func append(_ chunk: String) {
        lock.withLock { chunks.append(chunk) }
    }

    func recordExitCode(_ exitCode: Int32) {
        lock.withLock { code = exitCode }
    }

    var output: String {
        lock.withLock { chunks.joined() }
    }

    var exitCode: Int32 {
        lock.withLock { code }
    }
}

@MainActor
private final class StubWebExecutionSession: LanguageExecutionSession {
    var isRunning = false
    var onOutput: (@Sendable (String) -> Void)?
    var onTermination: (@Sendable (Int32) -> Void)?
    var onStateChange: (@Sendable (LanguageExecutionLifecycleEvent) -> Void)?
    func start(_ request: LanguageExecutionProcessRequest) throws { isRunning = true }
    func stop() { isRunning = false }
    func stopAndWait() async -> Bool { stop(); return true }
}

@MainActor
private final class RecordingWebExecutionSession: LanguageExecutionSession {
    var isRunning = false
    var onOutput: (@Sendable (String) -> Void)?
    var onTermination: (@Sendable (Int32) -> Void)?
    var onStateChange: (@Sendable (LanguageExecutionLifecycleEvent) -> Void)?
    private(set) var startedRequest: LanguageExecutionProcessRequest?

    func start(_ request: LanguageExecutionProcessRequest) throws {
        startedRequest = request
        isRunning = true
    }
    func stop() { isRunning = false }
    func stopAndWait() async -> Bool { stop(); return true }
}

@MainActor
private final class RecordingWebExecutableResolver: RunExecutableResolving {
    private(set) var lastPlan: SharedLaunchPlan?
    func resolve(
        _ plan: SharedLaunchPlan,
        projectURL _: URL,
        options _: RunOptions
    ) throws -> ResolvedRunExecutable {
        lastPlan = plan
        return ResolvedRunExecutable(
            executableURL: URL(fileURLWithPath: "/fixture/yarn"),
            environment: [:]
        )
    }
    func candidates(projectURL _: URL) -> [ProjectToolchainCandidate] { [] }
    func refreshCandidates(projectURL _: URL) async {}
}

private final class UnusedWebStreamingProcess: StreamingProcess, @unchecked Sendable {
    var isRunning = false
    var onOutput: (@Sendable (String) -> Void)?
    var onTermination: (@Sendable (Int32) -> Void)?
    var onStateChange: (@Sendable (ProcessLifecycleEvent) -> Void)?
    func start(_ request: ProcessRequest) throws { isRunning = true }
    func send(_ input: Data) throws {}
    func stop() { isRunning = false }
}

@MainActor
private final class WebPluginTestWorkspaceModule: MacIDEAModule {
    let manifest: ModuleManifest
    init(manifest: ModuleManifest) { self.manifest = manifest }
    func activate(context _: ModuleContext) async throws {}
    func prepareForSleep() async throws {}
    func sleep() async {}
    func shutdown() async {}
    func exportedCapabilities() -> [ModuleCapabilityID: AnyObject] { [.workspaceFoundation: self] }
}

@MainActor
private final class RecordingWebLanguageProviderRuntimeFactory: LanguageProviderRuntimeFactory {
    let session: RecordingWebLanguageServerSession
    init(session: RecordingWebLanguageServerSession) { self.session = session }
    func makeRuntime(for descriptor: LanguageProviderDescriptor) -> (any LanguageProviderRuntime)? {
        RecordingWebLanguageProviderRuntime(descriptor: descriptor, session: session)
    }
    func makeRuntime(
        for descriptor: LanguageProviderDescriptor,
        languageServerLaunch _: LanguageServerLaunchDescriptor,
        ownerModuleID _: ModuleID
    ) -> (any LanguageProviderRuntime)? {
        RecordingWebLanguageProviderRuntime(descriptor: descriptor, session: session)
    }
}

@MainActor
private final class RecordingWebLanguageProviderRuntime: LanguageProviderRuntime {
    let descriptor: LanguageProviderDescriptor
    let supportsLanguageServerSession = true
    let unavailableToolingMessage: String? = nil
    private let session: RecordingWebLanguageServerSession

    init(descriptor: LanguageProviderDescriptor, session: RecordingWebLanguageServerSession) {
        self.descriptor = descriptor
        self.session = session
    }

    func makeLanguageServerSession() -> (any LanguageServerSession)? { session }
}

@MainActor
private final class RecordingWebLanguageServerSession: LanguageServerSession {
    var isRunning = false
    var sessionIdentity: String? = "web-test-session"
    var javaTestRunnerURL: URL? = nil
    var onDiagnostics: ((URL, [LanguageServerDiagnostic]) -> Void)?
    var onLog: ((LanguageServerLogLevel, String, String?, String?) -> Void)?
    var onStateChange: ((LanguageServerSessionState) -> Void)?
    var features: LanguageServerFeatureSet = []
    var onFeaturesChange: ((LanguageServerFeatureSet) -> Void)?
    var serverInfo: LanguageServerInfo?
    var onServerInfoChange: ((LanguageServerInfo?) -> Void)?
    private(set) var synchronizedLanguageIDs: [String] = []

    func synchronizedDocumentSnapshot(for _: URL) -> LanguageServerSynchronizedDocumentSnapshot? { nil }
    func start(rootURL _: URL, workspaceFingerprint _: String?) throws {
        isRunning = true
        onStateChange?(.ready)
    }
    func stop() { isRunning = false; onStateChange?(.stopped) }
    func synchronize(fileURL _: URL, text _: String, languageID: String) throws {
        synchronizedLanguageIDs.append(languageID)
    }
    func completions(fileURL _: URL, position _: LanguageServerPosition, completion: @escaping (Result<[LanguageServerCompletionItem], Error>) -> Void) throws { completion(.success([])) }
    func hover(fileURL _: URL, position _: LanguageServerPosition, completion: @escaping (Result<LanguageServerHover?, Error>) -> Void) throws { completion(.success(nil)) }
    func navigate(method _: String, fileURL _: URL, position _: LanguageServerPosition, completion: @escaping (Result<[LanguageServerLocation], Error>) -> Void) throws { completion(.success([])) }
    func prepareRename(fileURL _: URL, position _: LanguageServerPosition, completion: @escaping (Result<LanguageServerPrepareRenameResult?, Error>) -> Void) throws { completion(.success(nil)) }
    func rename(fileURL _: URL, position _: LanguageServerPosition, newName _: String, completion: @escaping (Result<LanguageServerWorkspaceEdit, Error>) -> Void) throws { completion(.success(LanguageServerWorkspaceEdit())) }
    func format(fileURL _: URL, completion: @escaping (Result<[LanguageServerTextEdit], Error>) -> Void) throws { completion(.success([])) }
    func codeActions(fileURL _: URL, range _: LanguageServerRange, diagnostics _: [LanguageServerDiagnostic], completion: @escaping (Result<[LanguageServerCodeAction], Error>) -> Void) throws { completion(.success([])) }
    func resolveCompletion(_ item: LanguageServerCompletionItem, fileURL _: URL, completion: @escaping (Result<LanguageServerCompletionItem, Error>) -> Void) throws { completion(.success(item)) }
    func resolveCodeAction(_ action: LanguageServerCodeAction, fileURL _: URL, completion: @escaping (Result<LanguageServerCodeAction, Error>) -> Void) throws { completion(.success(action)) }
    func execute(_ _: LanguageServerCommand, fileURL _: URL, completion: @escaping (Result<Void, Error>) -> Void) throws { completion(.success(())) }
    func resolveVirtualDocument(uri _: String, completion: @escaping (Result<String, Error>) -> Void) throws { completion(.success("")) }
    func inlayHints(fileURL _: URL, range _: LanguageServerRange, completion: @escaping (Result<[LanguageServerInlayHint], Error>) -> Void) throws { completion(.success([])) }
    func signatureHelp(fileURL _: URL, position _: LanguageServerPosition, completion: @escaping (Result<LanguageServerSignatureHelp?, Error>) -> Void) throws { completion(.success(nil)) }
    func documentHighlight(fileURL _: URL, position _: LanguageServerPosition, completion: @escaping (Result<[LanguageServerDocumentHighlight], Error>) -> Void) throws { completion(.success([])) }
    func documentSymbols(fileURL _: URL, completion: @escaping (Result<[LanguageServerDocumentSymbol], Error>) -> Void) throws { completion(.success([])) }
    func semanticTokens(fileURL _: URL, completion: @escaping (Result<[LanguageServerSemanticToken], Error>) -> Void) throws { completion(.success([])) }
}

private struct FinderStubRuntimeLocator: RuntimeLocator {
    let environmentValues: [String: String]
    func environment() -> [String: String] { environmentValues }
    func discover() -> RuntimeDiscoveryResult {
        RuntimeDiscoveryResult(javaRuntimes: [])
    }
    func validJavaHome(path _: String) -> URL? { nil }
    func javaRuntime(at _: URL) -> JavaRuntimeCandidate? { nil }
    func isExecutable(at url: URL) -> Bool { FileManager.default.isExecutableFile(atPath: url.path) }
}

private final class WebPluginTestKeyValueStore: KeyValueStore, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: Any] = [:]
    func data(forKey key: String) -> Data? { lock.withLock { values[key] as? Data } }
    func object(forKey key: String) -> Any? { lock.withLock { values[key] } }
    func string(forKey key: String) -> String? { lock.withLock { values[key] as? String } }
    func stringArray(forKey key: String) -> [String]? { lock.withLock { values[key] as? [String] } }
    func set(_ value: Any?, forKey key: String) {
        lock.withLock {
            if let value {
                values[key] = value
            } else {
                _ = values.removeValue(forKey: key)
            }
        }
    }
}

private final class RecordingWebLSPCore: LanguageServerRuntimeCore, @unchecked Sendable {
    private let lock = NSLock()
    private var capturedEnvironment: [String: String]?

    var startedEnvironment: [String: String]? {
        lock.withLock { capturedEnvironment }
    }

    func startLanguageServer(
        providerID _: String,
        executableURL _: URL,
        arguments _: [String],
        environment: [String: String],
        rootURL _: URL,
        workingDirectoryURL _: URL,
        initializationOptions _: ToolingJSONValue?,
        runtimeExecutableURL _: URL?,
        jdtlsLaunchResources _: JDTLSLaunchResources?,
        cacheDirectoryURL _: URL?,
        workspaceFingerprint _: String?,
        initializeTimeout _: TimeInterval,
        requestTimeout _: TimeInterval,
        shutdownTimeout _: TimeInterval
    ) -> Result<LanguageServerRuntimeStart, LanguageServerRuntimeFailure> {
        lock.withLock { capturedEnvironment = environment }
        return .success(LanguageServerRuntimeStart(sessionID: "web-lsp-1", state: "ready", processID: nil))
    }

    func stopLanguageServer(sessionID _: String) {}
    func syncLanguageServerDocument(
        sessionID _: String,
        fileURL _: URL,
        languageID _: String,
        text _: String
    ) -> Result<LanguageServerDocumentSync, LanguageServerRuntimeFailure> {
        .success(LanguageServerDocumentSync(documentVersion: 1, changed: true))
    }
    func closeLanguageServerDocument(sessionID _: String, fileURL _: URL) {}
    func requestLanguageServerOperation(
        sessionID _: String,
        operation _: LanguageServerOperation,
        fileURL _: URL?,
        virtualURI _: String?,
        position _: LanguageServerPosition?,
        newName _: String?,
        range _: LanguageServerRange?,
        diagnostics _: [LanguageServerDiagnostic],
        completionItem _: LanguageServerCompletionItem?,
        codeAction _: LanguageServerCodeAction?,
        command _: LanguageServerCommand?
    ) -> Result<LanguageServerRuntimeOperation, LanguageServerRuntimeFailure> {
        .success(LanguageServerRuntimeOperation(operationID: "op-1"))
    }
    func requestJavaNavigationMarkers(
        sessionID _: String,
        fileURL _: URL,
        documentVersion _: Int
    ) -> Result<LanguageServerRuntimeOperation, LanguageServerRuntimeFailure> {
        .success(LanguageServerRuntimeOperation(operationID: "op-nav"))
    }
    func resolveJavaNavigation(
        sessionID _: String,
        fileURL _: URL,
        marker _: JavaNavigationMarker,
        documentVersion _: Int
    ) -> Result<LanguageServerRuntimeOperation, LanguageServerRuntimeFailure> {
        .success(LanguageServerRuntimeOperation(operationID: "op-resolve"))
    }
    func cancelLanguageServerOperation(sessionID _: String, operationID _: String) {}
    func pollLanguageServerEvents(sessionID _: String) -> [LanguageServerRuntimeEvent] { [] }
    func destroyLanguageServer(sessionID _: String) {}
}

private final class RecordingWebLanguageToolCommandRunner: LanguageToolCommandRunning, @unchecked Sendable {
    private let lock = NSLock()
    private var capturedEnvironment: [String: String]?

    var lastEnvironment: [String: String]? {
        lock.withLock { capturedEnvironment }
    }

    func runLanguageToolCommand(
        operationID _: String,
        executableURL _: URL,
        arguments _: [String],
        environment: [String: String],
        timeoutMilliseconds _: Int
    ) -> LanguageToolCommandResult {
        lock.withLock { capturedEnvironment = environment }
        return LanguageToolCommandResult(output: "4.3.3", exitCode: 0)
    }
}

private final class StubWebLanguageToolSettingsStore: LanguageToolSettingsStoring {
    private var paths: [String: String] = [:]
    func loadLanguageToolExecutablePaths() -> [String: String] { paths }
    func saveLanguageToolExecutablePaths(_ paths: [String: String]) { self.paths = paths }
}

@MainActor
private final class StubWebDebugAdapterTransport: DebugAdapterTransport {
    var isRunning = false
    var onData: ((Data) -> Void)?
    var onErrorOutput: ((Data) -> Void)?
    var onTermination: ((Int) -> Void)?
    func start(rootURL _: URL) throws { isRunning = true }
    func send(_ _: Data) throws {}
    func stop() { isRunning = false }
}
