# MacIDEA Agent Entry Point

Before any work in this repository, load and follow the `develop-macidea` skill
at `.agents/skills/develop-macidea/SKILL.md`. That skill is the single source of
truth for AI coding and verification rules, including the required Rust Core
comment standard.

If a task creates, modifies, or reviews test code or test infrastructure,
additionally load `.agents/skills/write-stable-tests/SKILL.md` before
proceeding. That skill defines the mandatory bounded-wait, deterministic-time,
cleanup, and per-test timing rules for macOS and shared Rust.

If a task prepares, validates, or publishes a stable MacIDEA release,
additionally load `.agents/skills/release-macidea/SKILL.md` before changing
release notes, version metadata, tags, or release workflows.

### Release Log & About Metadata Rules

- **Mandatory Release Log Structure**: Every stable release log
  (`docs/releases/v<version>.md`, validated by
  `node scripts/validate-stable-release-notes.mjs docs/releases/v<version>.md`)
  MUST state the release objectives first (`### 本版本目标` / `### Release Goal`)
  and then clearly separate user-visible changes in strict order:
  **功能新增** (`#### ✨ 功能新增` / `#### ✨ New Features`),
  **功能增强** (`#### ⚡ 功能增强` / `#### ⚡ Enhancements`), and
  **问题修复** (`#### 🛠 问题修复` / `#### 🛠 Bug Fixes`).
- **About Window & Release Date**: Clicking **MacIDEA → About MacIDEA** (or
  running `About MacIDEA` from Search Everywhere / Welcome screen) MUST open
  MacIDEA's dedicated About window (`AboutMacIDEAView`) displaying the version,
  build number, explicit **Release Date (`发布时间`, `MacIDEAReleaseDate`)**,
  build timestamp (`MacIDEABuildTimestamp`), commit revision, and runtime
  architecture. Every stable release bump MUST update
  `CFBundleShortVersionString`, `CFBundleVersion`, and `MacIDEAReleaseDate` in
  `macos/Resources/Info.plist`.

## Architecture Documentation

Follow the "Maintain architecture documents by feature" section of
[develop-macidea](.agents/skills/develop-macidea/SKILL.md#maintain-architecture-documents-by-feature)
when creating, updating, renaming, or completing architecture documents. It owns
the feature naming, `-done` status, acceptance summary, and reference-update rules.

## Product Scope & Architecture Principles

MacIDEA (`https://github.com/JimWen/MacIDEA`) is an independent, macOS-only
lightweight high-performance open-source IDE with native AI Agent collaboration.

- Ship macOS only. Do not add Windows targets, plugins, resources, build
  dependencies, or Windows CI jobs. Keep Rust Core contracts deterministic and
  cleanly separated from platform adapters.
- Prioritize **Go, Rust, and Python** as Tier-1 languages plus Postman-grade
  **HTTP Client** and Tier-2 **Web stack (TypeScript / JavaScript / Node.js /
  HTML / CSS)** via separate signed official native bundles (`GoSupport`,
  `RustSupport`, `PythonSupport`, `HTTPSupport`, `WebSupport`), paired with
  zero-code declarative JSON syntax & localization packs (`13` syntax packs +
  `ChineseSimplifiedLanguagePack`). Exclude Java framework/JDK/JDTLS/Maven/Spring/MyBatis
  packaging and unrelated external integrations.
- Ship **English (`en.lproj`) as the sole built-in host localization**
  (`CFBundleLocalizations = ["en"]`). Deliver additional UI languages exclusively
  as declarative Language Pack plugins (`category: "language-pack"`) loaded at
  runtime through `MacIDEALocalizationRuntime` / `L10n` with zero-restart hot
  switching.
- Retain the native AppKit/`NSTextView` editor with memory-budgeted Warm Tab
  Pool (16 views / 24 MiB raw UTF-8 across all windows), 3-tier large-file engine (`EditorDocumentTier`:
  standard / fast-native / Rust `memmap2`+`ropey`+`memchr` virtualized viewer),
  and single-pass syntax lexing; do not migrate the editor to Monaco or
  Electron.
- Preserve module ownership, mutation leases, document freshness checks,
  transactional project-wide replacement Apply with exclusions, shared
  Undo/Redo, disk compensation, and native AI Agent workflows.
- Always run affected and full verification gates plus independent Codex CLI
  review (`codex review --uncommitted -c model="codex-auto-review"`) before
  releasing or replacing `/Applications/MacIDEA.app`, verifying build identity,
  codesign, rollback safety, and clean process teardown.

`CLAUDE.md` summarizes the same scope and points here for the full rules.

## Test Process Lifecycle and Cleanup

Unless the user gives a specific instruction to keep a process running, any
MacIDEA application started for building, testing, debugging, previewing, or
verification must be shut down when the task or test run is complete. Clean up
all child processes, helper processes, temporary app instances, and related
resources, then verify that no MacIDEA processes remain before handing the work
back. Do not launch duplicate MacIDEA instances during repeated checks, and do
not leave test-built applications open in the user's application list. If a
process cannot be stopped cleanly, report it explicitly and make a bounded
best-effort cleanup before continuing.

## High-Performance UI Interaction and Resizable Layout Requirements

When working on draggable splitters, resizable panels, continuous dragging,
scrolling, or other high-frequency UI interactions, prioritize reusing the
project's existing high-performance layout containers and interaction
components. Do not quickly implement these behaviors by stacking custom
`DragGesture` handlers in a business parent view, writing to multiple `@State`
properties on every event, or duplicating splitter logic.

- Resizable macOS panels must use `MacIDEASplitPaneView` and `SplitHandleView`
  whenever possible. If they genuinely cannot be reused, explain why in the
  change summary and preserve the same behavioral contract.
- Drag handling must use a stable coordinate space, preferably global
  coordinates for continuous dragging, to prevent the moving splitter from
  changing the coordinate origin and causing jumps.
- High-frequency drag events must be throttled, coalesced, or filtered with a
  dead zone. Do not trigger unnecessary parent-view reconstruction on every
  pointer event. Keep mutable size state in a local layout container whenever
  possible so dragging does not recompute the entire feature page.
- Provide explicit minimum and maximum sizes and available-space constraints so
  adjacent panels retain their minimum usable widths. Window resizing, panel
  hiding, and panel restoration must not produce negative sizes or layout
  overflow.
- Interaction behavior should match existing Git, editor, and tool windows,
  including hover/drag highlighting, the platform-appropriate resize cursor,
  help text, and accessibility labels.
- If sizes must persist across refreshes or restarts, commit the final size
  through the existing layout-persistence mechanism rather than continuously
  writing to persistent storage during dragging.
- After adding or modifying this type of UI, at minimum complete the relevant
  product build, `git diff --check`, and boundary checks. During code review,
  explicitly confirm that dragging does not cause high-frequency full-page
  redraws.

These requirements apply to the shipped macOS product and retained shared
contracts. They do not authorize restoring the excluded Windows product.

## Closed-Loop Development, Quality & Acceptance Principles

Established as MacIDEA's closed-loop engineering standards and refined from MacIDEA's actual macOS / Rust Core history, apply
these rules to every non-trivial fix, refactor, or feature batch:

### 1. Architecture, Performance & Concurrency Guardrails

- **Enforce strict layer ownership**: keep SwiftUI/AppKit out of `Core/`,
  `Services/`, `Application/`, `MacIDEACoreContracts`, and `MacIDEA*Module`;
  keep `FileManager.default` out of `Models/` (use `services.fileOperations` /
  `services.fileStorage`); keep macOS platform adapters in
  `macos/Sources/MacIDEA/Platform/MacOS/`; keep deterministic cross-platform
  logic in `rust/macidea-core/`; keep helper sidecars in
  `rust/macidea-db-sidecar/`, `rust/macidea-db-mcp/`, `rust/macidea-git-host/`,
  and `rust/macidea-http-sidecar/`; keep official external plugins in
  `Plugins/mac/Official/`. Validate with `./scripts/verify-service-boundaries.sh`,
  `./scripts/verify-module-boundaries.sh`, and
  `./scripts/verify-localization-usage.sh`.
- **Zero hot-path O(N²), redundant redraw, or unbounded work debt**:
  - Prefer single-pass lexing/scanning over overlapping multi-pass regexes for
    syntax highlighting and SQL analysis.
  - Use O(1) version counters rather than hashing large arrays in SwiftUI
    `.task(id:)` identities, and avoid redundant `@Published` emissions on
    unchanged or no-op resets (e.g., `EditorChromeModel.reset()`).
  - Bound background work and buffers (throttled Local History pruning, diff
    line-count precomputation and similarity caps, bounded subprocess output
    caps, and paged/backend-filtered Git history).
- **Concurrency, lifecycle, and process-ownership discipline**:
  - Deduplicate concurrent `ModuleRuntime.activate(_:)` calls in flight without
    making `shutdown(_:)` block on gated activations.
  - Coordinate workspace switches by awaiting `awaitModuleRuntimeShutdown()`
    before lazy workspace-module activation.
  - Register every spawned child process (LSP, DAP, Run, project tools, SSH
    tunnels) with `ManagedProcessRegistry` / `MacProcessGroup` or Rust `Drop` +
    `wait()` so teardown leaves neither orphans nor zombies.
- **Security & edit-transaction hygiene**:
  - Write local secrets atomically with `0o600` (`O_CREAT|O_EXCL|O_NOFOLLOW`),
    never via create-then-`chmod`.
  - Prevent subprocess/SSH argument or shell injection (`--` separator,
    allowlisted tokens, no unsanitized `ProxyCommand`).
  - Preserve mutation leases, document freshness checks, shared Undo/Redo, and
    disk compensation for multi-file edits, and roll back multi-statement DB
    transactions on intermediate failure.

### 2. Production-Verified Pitfalls Checklist (Do Not Regress)

Each item below corresponds to a real defect diagnosed in MacIDEA's history; keep
its regression tests intact:

1. **Swift 6.2.4 `IRGen` crash on bare `swift test`**: always execute macOS
   tests via `./scripts/test-macos.sh` or
   `./.agents/skills/write-stable-tests/scripts/test-stability-macos.sh` (which
   pass `-disable-round-trip-debug-types`, `MacOS13SDKCompatibility.h`, and
   `-Xlinker -force_load` for Rust Core).
2. **Shortcut focus handoff & keystroke leakage (`⌥F12` / `⌘⇧O` / `⇧ ⇧`)**:
   never dispatch non-modal shortcuts via async `Task { @MainActor }` without
   synchronously detaching the active editor first responder through
   `MacFocusHandoffCoordinator`; keep early terminal input buffered until the
   PTY starts, keep Search Everywhere input on native AppKit without overlay
   animations, defer plain Control chords to `MacIDEATerminalView` (`#1360`), and
   defer marked text to `NSTextInputClient` (IME).
3. **`ModuleRuntime` concurrent activation vs project-switch teardown**: keep
   in-flight deduplication in `activate(_:)` (prevents dual `gopls` spawns),
   but never `await` in-flight activations inside `shutdown(_:)` (deadlocks
   gated project-switch teardown and races `openProjectDirectly` against lazy
   activations). Workspace module activators (Git/Execution/Debug/LSP) must
   await `awaitModuleRuntimeShutdown()` first.
4. **Restored/background tabs & cross-file LSP freshness**: synchronizing only
   `activeDocument` on server ready/restart leaves restored sibling tabs without
   a server snapshot and triggers `staleSource` rejections during rename. Keep
   full provider-tab synchronization on ready/restart and sibling-tab sync in
   `captureLanguageEditContext`.
5. **Plugin-owned debuggers & `/tmp` symlinks**:
   `PluginLanguageProviderCatalogSource` strips `.debugAdapter` when
   `debugModuleID` is missing, and `LanguagePackRegistry` omits host defaults
   for extension-owned languages. Export `.languageDebugExtension(id)` without
   mutating frozen v1 plugin manifests, avoid redirecting non-Java `.currentFile`
   debug launches to `.javaMain`, and match breakpoint/frame URLs via
   `resolvingSymlinksInPath().standardizedFileURL` (`/tmp` vs `/private/tmp`).
6. **LSP capability honesty & protocol fixtures**:
   `shared/fixtures/lsp/client-initialize-v1.json` locks emitted capabilities.
   Keep `workspace.applyEdit: false` and resource operations unadvertised until
   their host transactions exist; probe nested flags
   (`renameProvider.prepareProvider`, `resolveProvider`) in both static
   `initialize` and dynamic `client/registerCapability`/`unregisterCapability`;
   keep `.prepareRename` separate from `.rename`.
7. **Multi-language search, trigram & replacement Apply guards**: index symbols
   across Go/Rust/Python/JS-TS/C-family/Java (not Java-only); do not disable
   trigrams for whole files solely on non-ASCII content; never classify binary
   or unindexed files as `parse_failed` in replacement previews (which blocks
   Apply).
8. **Git history, diff, blame & stash correctness**: run filtered Git log
   queries in the Rust backend with `--date=format-local:` (not author
   timezone); avoid O(N²) line counting in `parse_diff`; check `stash@{0}` OID
   before reporting auto-stash conflicts; propagate non-zero `git diff` exit
   codes; inject `GIT_EDITOR=true` on `--continue`; parse `git blame --porcelain`
   content after the leading `\t` with 40/64-char hex OID validation.
9. **Database sidecar correctness, SQL AST & tunnel safety**: decode
   SQLite/`AnyRow` cells by runtime value type (never `<unsupported>` on
   expression columns); validate SQL statements via `sqlparser` AST (not
   fragile hand-rolled regexes) and enforce DB-level read-only transactions on
   query endpoints; restore SQLite `PRAGMA foreign_keys=ON` and MySQL
   `SET FOREIGN_KEY_CHECKS=1` on every restore exit path (closing poisoned
   pooled connections if restoration fails); start `macidea-db-mcp` sidecar
   deadlines before writing `stdin` payloads; escape MySQL backslashes and
   format decimals verbatim in SQL exports; emit `IS NULL` for null mutation
   keys; roll back SQL Server transactions on error; reap `SshTunnel` in `Drop`.
10. **Native `NSTextView`, large-file tiering, UTF-16 & pluggable i18n
    invariants**: preserve native `UndoManager` across editor lifetimes (call
    `breakUndoCoalescing()` + `breakNativeEditCoalescing` on pooled tab
    deactivation); never split UTF-16 surrogate pairs; keep `EditorChromeModel`
    silent on no-op resets; defer IME marked text in `MacReturnKeyMonitor`;
    update `softWrapMetrics` incrementally on single-line edits without full
    buffer rescans; keep `VirtualizedCodeView` Rust FFI page reads off
    AppKit `draw(_:)` and reclassify `EditorDocument.documentTier` on mutations
    and disk inode swaps; keep host `en.lproj` only (`zh-Hans` lives in
    `Plugins/mac/Official/ChineseSimplifiedLanguagePack/Resources/messages.json`),
    preserve arbitrary BCP-47 locales in `AppSettings.selectedLanguageID`, and
    add both English (`en.lproj`) and official Chinese pack entries for every
    `MacIDEACommandCatalog` command (enforced by `AppLocalizationTests` &
    `./scripts/verify-localization-usage.sh`).
11. **Rust FFI safety, SIGPIPE, symlink walks, process registry & frozen v1
    plugin ABI**: wrap every `extern "C"` FFI entry (including
    `macidea_core_git_askpass` and `macidea_vdoc_*`) in
    `std::panic::catch_unwind`; set `F_SETNOSIGPIPE` on macOS child `stdin`
    pipes and reset child signals via `POSIX_SPAWN_SETSIGMASK | SETSIGDEF`; keep
    stopped `MacRawProcessSession` tokens registered in `ManagedProcessRegistry`
    until asynchronous termination cleanup finishes; use `entry.file_type()`
    (never `path.is_dir()`) and skip unreadable dirs in recursive Rust walks;
    **never add stored properties to frozen v1 structs crossing `.bundle`
    boundaries (`PluginManifest`, `LanguageServerExtensionConfiguration`,
    `LanguageSyntaxProfile`)**—extend exclusively via opt-in protocols or
    side-table decoders (`PluginLanguagePackEnvelope`,
    `LanguageSyntaxEnrichment`). See
    `docs/architecture/engineering-principles.md` for full Rust/Swift rules.
12. **Swift 6.4 local vs Swift 6.2 (`macos-15`) CI compatibility, menu builder
    limits & sidecar CI prerequisites**: GitHub Actions `macos-15` compiles with
    **Swift 6.2 + macOS 15 SDK** (strictly older than local Swift 6.4 +
    macOS 26.5 SDK). To prevent green-local / red-CI releases:
    - **Never use Swift property-wrapper closure parameter syntax
      (`ForEach($collection) { $item in ... }`)**: Swift 6.2.1 on `macos-15`
      crashes `swift-frontend` with SIGABRT (`Assertion failed:
      LocalDiscriminator == InvalidDiscriminator, Decl.cpp:3803`) when a
      `{ $item in ... }` closure combines conditional `@ViewBuilder` branches or
      nested closures referencing the synthesized `$item`/`item` wrapper
      storage. Always pass the element `Binding<Element>` (`ForEach($items) {
      itemBinding in ... }`) into a child `View` with `@Binding var item`
      (enforced statically by `scripts/verify-macos-app-build-safety.sh`).
    - **Never write leading-dot colors inside ternaries passed to generic
      `.foregroundStyle<S: ShapeStyle>(...)`** (e.g.,
      `.foregroundStyle(isSelected ? .white : ...)` or
      `.foregroundStyle(isSelected ? .white.opacity(0.8) : ...)`): Swift 6.4
      infers `Color`, whereas Swift 6.2 fails with `cannot infer contextual base
      in reference to member 'white'`. Always spell out `Color.white`,
      `Color.clear`, etc. (enforced statically by
      `scripts/verify-macos-app-build-safety.sh`).
    - **Never call `@MainActor`-isolated methods from `deinit`** on `NSView` /
      `NSTextField` / `NSResponder` subclasses (e.g., `QuickPopupFilterTextField`
      calling `removeMonitor()` in `deinit`); inline `NSEvent.removeMonitor(...)`
      directly on stored monitor handles in `deinit`.
    - **Write explicit `import Combine`** in files declaring `ObservableObject`
      or `@Published`, and keep every SwiftUI `CommandMenu` / `Menu` /
      `@CommandsBuilder` block at **≤10 direct children** via `Group { ... }`.
    - **Build required Rust sidecars before Swift plugin tests in CI and verify
      sidecar architecture slices during packaging**: any workflow running
      `HTTPClientPluginTests` (`ci-plugins.yml`) MUST install Rust and run
      `MACIDEA_RUST_CONFIGURATION=debug ./scripts/build-http-sidecar.sh` first;
      `scripts/build-official-plugins.sh` MUST validate `lipo -verify_arch`
      against the requested triple (never fall back to an untargeted host
      binary); and `scripts/package-app.sh` MUST fail explicitly if either arch
      slice is missing when building universal sidecars (enforced by
      `scripts/verify-macos-app-build-safety.sh`).

### 3. Multi-Dimensional Verification Gates & Acceptance Baseline

For any significant functional, concurrency, protocol, search, Git, debug, or
database change, do not declare completion from a narrow unit filter alone. Run
independent Codex CLI review (`codex review --uncommitted -c model="codex-auto-review"`)
plus the full applicable verification matrix and iterate red → green until all
gates pass:

1. **Static, contract, boundary & localization gates (13 gates, must be 0 errors)**:
   - `cargo fmt --manifest-path rust/Cargo.toml --all --check`
   - `./scripts/verify-rust-core-comments.sh` & `./scripts/verify-rust-core-layout.sh`
   - `./scripts/verify-service-boundaries.sh` & `./scripts/verify-module-boundaries.sh`
   - `./scripts/verify-shared-contracts.sh` & `./scripts/verify-localization-usage.sh`
   - `./scripts/verify-macos-app-build-safety.sh`
   - `./.agents/skills/write-stable-tests/scripts/verify-test-stability.sh`
   - `./scripts/verify-core.sh`, `./scripts/verify-git-graph.sh`,
     `./scripts/verify-official-plugins.sh`
   - `git diff --check`
2. **Full timed test suites and benchmark baselines**
   - **v14 Phase 2 working tree** (2026-12-14, based on `d72dc411`). All
     13 gates and the Rust Core bridge passed. The six Rust suites passed
     663 cases (608 Core, 6 Git host, 4 DB common, 31 DB sidecar, 6 DB MCP,
     8 HTTP sidecar). Swift passed 1,962 cases across 235 suites and skipped
     14 conditional cases. See `.artifacts/test-stability/phase2-full.json`
     and `.artifacts/phase2/gates`. A quarantined module must reject activation
     until its original resource scope drains. A queued LSP stop alone does
     not release process ownership. Wait for the terminal event and destruction.
     The dirty arm64 run in `.artifacts/phase2/e2e.json` measured 829.6 MiB
     steady, 85.4% recovery, and zero background LSP or database workers
     after idle. The 650 MiB target and two marginal budgets were missed.
     The 65% reduction still needs a matched clean baseline.
   - **Rust workspace timed suites** passed **650/650** on 2026-12-14 at
     `00841105` with the Phase 0 working tree. Across all 6 crates,
     `run-rust-tests-with-timing.mjs` measured `macidea-core` 595,
     `macidea-git-host` 6, `macidea-db-common` 4, `macidea-db-sidecar` 31,
     `macidea-db-mcp` 6 and `macidea-http-sidecar` 8.
   - **Clean Phase 0 GUI baseline pending.** Capture with
     `node scripts/bench-integration-baseline.mjs --suite multi-project-e2e --mode baseline`
     using the Release app built from the committed probe revision, its corresponding
     Release core library and adjacent `.build.json`, 5 warmups and 50 measured
     rounds. Put `gopls` on PATH or set `MACIDEA_BENCH_GOPLS` for the
     additional mixed-workload sample. Retain the JSON with
     its build identity, samples, confidence intervals and per-stage PID evidence.
     The installed app checked on 2026-12-14 was at `81ad031e`. The staged
     `00841105` app includes uncommitted probes and carries the dirty build flag.
     Its diagnostic run completed all eight memory handoffs. Five projects,
     40 tabs and three previews used 838.4 MiB, including three WebContent
     processes and one GPU and one Networking helper. The mixed workload used
     1,169.5 MiB with a terminal shell, Git, two gopls processes and a database
     sidecar. Closing four workspaces recovered 82.3% of the incremental
     lightweight footprint. The matched repeat measured 854.3 MiB lightweight,
     1,163.8 MiB mixed, and 83.2% recovery. Warm-tab p99 differed by 22.7%
     between runs, exceeding the proposal's 10% repeatability target. The
     other observed latency p99s differed by less than 8%. See
     `.artifacts/phase0/final.json` and `.artifacts/phase0/comparison.json`.
     The separate H-3 run persisted snapshots for the 40,000-file fixture and
     NebulaGraph at `426266b5`. Kubernetes at `b63bb470` removed its temporary
     snapshot before publication. Its final byte size is unknown. In H-4, a real
     child paused its 1 MiB LSP document body after reading the frame header.
     The synchronous C ABI caller remained pending until the reader resumed.
     See `.artifacts/phase0/h3-h4-verify.json`.
     A diagnostic close with the Database workspace still visible triggered
     `AppModel.databaseFeature`'s precondition during SwiftUI teardown. The
     mixed workload switches back to the source editor with SQLite connected
     before sampling. Phase 2 keeps the retired database model readable by outgoing SwiftUI
     views. The native hosting regression closes the visible workspace after
     stopping its module and verifies that no database work remains.
   - **macOS full Swift timed suite** passed on 2026-12-14 in the Phase 0
     working tree with `SDKROOT=MacOSX26.5.sdk`, `MACIDEA_SWIFT_BUILD_SYSTEM=native`
     and `-Xlinker -force_load -Xlinker "$RUST_LIB"`. Of 1,935 cases across
     231 suites, 1,921 ran and passed and 14 conditional cases were skipped.
     Two earlier runs observed exit code 0 instead of 127 in
     `badInterpreterProducesNormalizedExitAndVisibleRetryError`. The full rerun
     passed. See `.artifacts/test-stability/phase0-full-final.json`.
   - **Official plugins** (`./scripts/verify-official-plugins.sh`): **19/19**
     (**5** signed native bundles: `GoSupport.bundle`, `RustSupport.bundle`,
     `PythonSupport.bundle`, `HTTPSupport.bundle` + `macidea-http-sidecar`,
     `WebSupport.bundle`; plus **14** zero-code declarative packs: 13 language
     syntax packs and `dev.macidea.plugin.langpack-zh-hans` with 2,518 messages).
   - **Rust Core & C-bridge integration** (`./scripts/verify-rust-core.sh`):
     Swift C-bridge, strong linked symbols, `ProjectMetadataOperationsTests`,
     `test-git-execution.py`, and Git/LSP/Run bridge integration suites.
   - **Repeatable integration & system-resource benchmark** (`scripts/bench-integration-baseline.mjs`):
     Small/Medium/Large Go/Rust/Python/TS repos + 1,000-commit Git repo + 24 MiB
     virtualized large file + DB sidecar + isolated `MacIDEA.app` cold/warm GUI
     launches + GoLand 2026.2.3 comparison (see
     `docs/performance/integration-benchmark-baseline.md`).
3. **Release packaging, real toolchain smoke & installed-app verification**:
   - Build Release from clean committed `HEAD` (`MACIDEA_ARCH=arm64 ./scripts/package-app.sh`)
     and verify `MacIDEABuildGitRevision == HEAD`, `MacIDEABuildGitDirty == false`,
     `codesign --verify --deep --strict`, `arm64` slices, strong Rust symbols
     (`macidea_core_execute_json`, `macidea_vdoc_open`), `en.lproj`-only host
     (no `zh-Hans.lproj`), packaged `AppIcon.icns`, all 19 official plugins
     (5 native + 14 declarative), and absence of retired JDK/JDTLS/Linux.do
     resources.
   - Run bounded real-tool smoke checks matching the change (e.g., real `gopls`
     protocol negotiation/`prepareRename`/`rename`, real `cargo + lldb-dap`
     breakpoint + locals inspection, packaged `macidea-db-sidecar` SQLite query).
   - When replacing `/Applications/MacIDEA.app`, stage with `ditto`, preserve a
     rollback copy until post-install `codesign` + SHA-256 + launch/quit checks
     succeed, unregister and remove any staged `dist/MacIDEA-*.app` bundles from
     LaunchServices (`lsregister -u` + `rm -rf`) so macOS only exposes a single
     `/Applications/MacIDEA.app`, and confirm zero leftover
     MacIDEA/LSP/DAP/sidecar processes.
4. **Zero-tolerance correctness vs rational engineering stop boundaries**:
   - Functional regressions, data corruption, silent wrong results, races, and
     leaks have zero tolerance: locate the root cause, add a deterministic
     bounded regression test, fix, and re-verify.
   - Only stop pursuing further optimization or parity scope when the next
     increment would violate layer/fork boundaries, require disproportionate
     complexity, or depend on tools/services absent from the current host—and
     always record the exact gap and trade-off honestly.
5. **Mandatory doc sync, commit hygiene & milestone reporting**:
   - After major verified batches, update the owning feature documents
     (`docs/architecture/goland-parity-implementation.md`,
     `docs/architecture/performance-optimization.md`,
     `docs/architecture/engineering-principles.md`,
     `docs/architecture/plugin-architecture.md`,
     `docs/architecture/goland-parity-b6-refactor.md`,
     `shared/contracts/rust-core-api.md`, `README.zh-CN.md`, `README.md`, and
     this file when baselines/pitfalls change) with only actually verified
     results and honest limitations.
   - When asked to commit, split commits cleanly by logical feature batch (do
     not push or tag unless explicitly requested).
   - On long multi-stage tasks, report concise milestone updates after each
     stage (scope finished, verified numbers, regressions caught, next step)
     instead of remaining silent until the end.
