# MacIDEA Engineering & Lightweight Performance Principles

> **Status**: Active Governance (Last synced: 2026-11-30, branch `main`)
> **Design Goal**: A **lightweight, high-performance, native macOS IDE** (AppKit/`NSTextView` + Swift 6 modular kernel + deterministic Rust Core), delivering JetBrains-grade daily ergonomics for **Go / Rust / Python**, Postman-grade **HTTP Client**, offline **Markdown & JSON/YAML/XML/TOML** tooling, **3-tier large-file virtualization**, pluggable **i18n Language Packs**, and native **AI Agent** collaboration at a fraction of JVM memory and startup cost.

Established as MacIDEA's closed-loop engineering standards and refined from MacIDEA's actual macOS / Rust Core / sidecar production history, these rules apply to every implementation, review, and optimization batch.

---

## 1. Core Architectural Invariants

1. **macOS-Only Native Product**:
   - Ship macOS only (`arm64` Apple Silicon primary). Exclude Windows targets/CI, Java ecosystem increments (Maven/Spring/MyBatis/JDT/JDTLS/bundled JDK), Linux.do, and Monaco editor migration.
   - Retain native AppKit `NSTextView` with stable native `UndoManager`, UTF-16 surrogate-pair safety, and IME `NSTextInputClient` marked-text deferral.
2. **Strict Layer Ownership** (enforced by `./scripts/verify-service-boundaries.sh`, `./scripts/verify-module-boundaries.sh`, and `./scripts/verify-localization-usage.sh`):
   - `macos/Sources/MacIDEA/Views/`: SwiftUI/AppKit presentation only; never import or call Rust C ABI directly; never spawn OS processes or open raw file handles.
   - `macos/Sources/MacIDEA/{Core,Services,Application,Models}/` + `MacIDEACoreContracts` + `MacIDEA*Module`: **zero `SwiftUI` / `AppKit` imports**; `Models/` must also never call `FileManager.default` directly (use `services.fileOperations` / `services.fileStorage`).
   - `macos/Sources/MacIDEA/Platform/MacOS/`: macOS adapters, process groups, keychains, plugin loaders, and composition root (`MacServiceContainer`).
   - `Plugins/mac/Official/{GoSupport,RustSupport,PythonSupport,HTTPSupport}`: independent signed native bundles statically unlinked from executable target `MacIDEA`; import only `Foundation`, `MacIDEACoreContracts`, `MacIDEAModuleAPI`, `MacIDEALanguageExtensionSupport`; never directly spawn `Process`/`Pipe`/`FileHandle`/`FileManager`. Official declarative syntax & language packs (`14` packs) ship zero native code.
   - `rust/macidea-core/`: deterministic, platform-neutral Rust engine linked statically into `MacIDEA` via JSON + handle C ABI (`-force_load`), powered by mature Rust crates (`comrak`, `syntect`+`two-face`, `jsonc-parser`, `saphyr-parser`, `roxmltree`, `toml_edit`, `memmap2`, `ropey`, `memchr`, `roaring`, `rustc-hash`, `rayon`, `nucleo-matcher`).
   - `rust/macidea-db-sidecar/`, `rust/macidea-db-mcp/`, `rust/macidea-git-host/`, `rust/macidea-http-sidecar/`: isolated helper executables with bounded stdio/RPC protocols.
3. **Frozen Native Plugin ABI v1**:
   - **Never add stored properties** to non-resilient v1 structs passed/returned by value across `.bundle` boundaries (**`PluginManifest`**, `LanguageServerExtensionConfiguration`, `LanguageSyntaxProfile`).
   - Extend plugin capabilities exclusively via opt-in protocols (`LanguageServerInitializationOptionsProviding`, `LanguageSyntaxExtensionProviding`) or side-table decoders (`PluginLanguagePackEnvelope`, `LanguageSyntaxEnrichment`) decoded from `plugin.json` / `Resources/syntax.json`.

---

## 2. Rust Core & Helper Development Principles

1. **Zero-Panic FFI Boundary (`rust/macidea-core/src/runtime/ffi.rs`)**:
   - Every `extern "C"` entry point MUST wrap execution in `std::panic::catch_unwind(AssertUnwindSafe(...))` and return a structured JSON error (`ErrorCode::Unknown`) or safe sentinel (`0`) rather than unwinding across C ABI (UB / instant IDE abort).
   - Never use unchecked `Instant::now() + Duration` for caller-supplied timeouts; always use `checked_add`.
   - Pair every allocated `CString::into_raw` with `macidea_core_free_string`.
2. **Subprocess Signal, Safety & Lifecycle Discipline**:
   - Because `macidea-core` is linked as a static library into a macOS GUI app (no Rust `main()` installing `SIG_IGN` on `SIGPIPE`), every spawned child process with piped `stdin` MUST apply `libc::fcntl(fd, libc::F_SETNOSIGPIPE, 1)` on macOS so writing to a crashed server (`gopls`, `rust-analyzer`, etc.) returns `EPIPE` instead of terminating MacIDEA.
   - Never pass untrusted arguments without `--`; use `--literal-pathspecs` and NUL-delimited `-z` output for Git path operations.
   - Never use unbounded `Command::output()` on user repositories; route through bounded capture with explicit timeout, cooperative cancellation, and output byte caps (e.g., 32 MiB).
   - Reap every child process (LSP, Git, SSH tunnel, DB sidecar) via `Drop` + `wait()` or process-group termination; never leave orphans or zombies.
3. **Zero Hot-Path O(N²) & Idle CPU Discipline**:
   - Build line-start / UTF-16 offset tables once per document (`O(n)`) for LSP edits, symbol extraction, completions, hover, and breakpoint relocation; never rescan from byte 0 per symbol or edit.
   - Prefer single-pass scanning and trigram pruning (do not disable trigrams globally for non-ASCII comments).
   - Avoid fixed-interval busy polling (e.g. 10ms wakeups in idle LSP/Git loops); prefer `Condvar`, event-driven I/O, or adaptive backoff.
4. **Symlink-Safe, Bounded Filesystem Traversal**:
   - Recursive directory scans MUST inspect `entry.file_type()` (never `path.is_dir()`, which follows symlink cycles like `a -> .` or Bazel `bazel-*`).
   - Skip unreadable directories gracefully (`let Ok(entries) = fs::read_dir(...) else { continue; }`) rather than failing the entire workspace command.
   - Enforce explicit visited-entry/byte budgets and share a single canonical `VisibilityRules` implementation across file tree, search, replacement, and Local History.
   - Reject FIFOs / non-regular files before blocking reads (`read_regular_file`), and use atomic temp-file + rename for durable writes.
5. **Security & Data Integrity at the True Boundary**:
   - Validate SQL statements via `sqlparser` AST (never hand-rolled regexes alone) and enforce database read-only guarantees inside `macidea-db-sidecar` (`BEGIN READ ONLY ... ROLLBACK`, `START TRANSACTION READ ONLY`, `PRAGMA query_only=ON`).
   - Reject `<unsupported>` cells before writing SQL recovery snapshots; execute PG/SQLite restore DROP + INSERT atomically inside transactions; restore SQLite `PRAGMA foreign_keys=ON` and MySQL `SET FOREIGN_KEY_CHECKS=1` on every exit path and close poisoned pooled connections if restoration fails.
   - Start `macidea-db-mcp` sidecar timeouts **before** writing `stdin` payloads so a stalled child filling the pipe buffer is still reaped within budget.
   - Write local secrets atomically with `0o600` (`O_CREAT|O_EXCL|O_NOFOLLOW`), never create-then-`chmod`.
6. **Code Style & Comments**:
   - Every `pub` item in `rust/macidea-core/` MUST have English Rustdoc (`./scripts/verify-rust-core-comments.sh`); format with `cargo fmt --manifest-path rust/Cargo.toml --all --check`.

---

## 3. macOS Swift & Native UI Performance Rules

1. **Zero `@MainActor` Blocking I/O or Subprocess Spawns**:
   - Never call synchronous `FileManager` scans, Rust heavy queries, or `MacProcessRunner` (`java_home -V`, `git`, `go`, `cargo`) directly on `@MainActor`. Use `Task.detached` or cached background snapshots (`ProjectRuntimeService.javaRuntimes`).
   - Deduplicate external file-change batches with `Set` (`O(changes + files)`), never `Array.contains` or nested `projectFiles.contains` (`O(changes × files)`).
2. **Smooth Editor, Large-File Virtualization, Tab Switch & Streaming Rendering**:
   - Preserve the memory-budgeted Warm Tab Pool (`EditorAreaView`, up to 16 views / 24 MiB of raw UTF-8 across windows, including reservations and pending evictions) with immediate close eviction, deactivation `breakUndoCoalescingForDeactivation()`, O(1) `document.bufferRevision` diff guards, and registry-revision-aware highlight invalidation.
   - Respect `EditorDocumentTier` (Tier 0 standard ≤ 2 MiB / ≤ 50k lines / ≤ 4 KiB line; Tier 1 fast-native 2–20 MiB or oversized line/count; Tier 2 Rust `memmap2`+`ropey`+`memchr` virtualized viewer > 20 MiB up to 2 GiB), reclassifying dynamically on edits and reopening virtual handles on external disk inode swaps.
   - Keep `VirtualizedCodeView` Rust FFI page reads strictly off AppKit `draw(_:)` via asynchronous page prefetching, and update `CodeTextView.softWrapMetrics()` incrementally in O(edited line) without rescanning the full buffer per keystroke.
   - Never call full-document `NSLayoutManager.ensureLayout(for: textContainer)` on caret movement, fold updates, or tab click; use `ensureLayout(forCharacterRange:)` or `ensureLayout(forBoundingRect:in:)` with `allowsNonContiguousLayout = true`.
   - Use O(1) revision counters (`textRevision`, `bufferRevision`, `gitCommitsVersion`, `LanguageSyntaxProfileRegistry.revision`) instead of hashing full strings/arrays in SwiftUI `.task(id:)` or `updateNSView`.
   - Coalesce high-frequency streaming text deltas (e.g., 40ms leading/trailing window in `AIAgentFeatureModel`) with synchronous flush barriers before structural events, approvals, or completion.
   - Pause background timers and `CVDisplayLink` (`FrameRateMonitor`) when `NSApp` resigns active.
3. **High-Performance Resizable Panels, Pluggable i18n & Native Focus/IME**:
   - Use `MacIDEASplitPaneView` + `SplitHandleView` for all draggable panels (editor split, Markdown source/preview split, docked tool windows); commit layout widths only on drag end.
   - Route non-modal shortcuts through `MacFocusHandoffCoordinator`; defer IME marked text (`hasMarkedText()`) in every local key monitor (`MacShortcutDetector`, `MacReturnKeyMonitor`, `CodeTextView`).
   - Use `.macideaContextMenu` everywhere (never raw SwiftUI `.contextMenu`). Ship `en.lproj` as the sole host localization, route dynamic strings through `MacIDEALocalizationRuntime` / `L10n`, preserve arbitrary BCP-47 locales in `AppSettings.selectedLanguageID`, and keep `en.lproj` + `ChineseSimplifiedLanguagePack/Resources/messages.json` in sync (verified by `AppLocalizationTests` & `./scripts/verify-localization-usage.sh`).
4. **Concurrency, Process Registry & Operation-ID Hygiene**:
   - Guard every async subprocess/network/search/refresh callback with an `operationID` or `generation` token (`RunService`, `LanguageTestService`, `GitFeatureModel`, `SearchFeatureModel`, `AIAgentFeatureModel`, `VirtualizedCodeView`, `FileStructurePopoverView`) so late callbacks from restarted or cancelled work can never clear or pollute active state.
   - Keep stopped `MacRawProcessSession` tokens registered in `ManagedProcessRegistry` until async termination cleanup completes.
   - Provide `contentIdentity: { featureIdentity(...) }` on every optional module renderer in `WorkbenchModuleUIComposition` wrapped in `.equatable()`.
5. **Swift 6.2 (`macos-15`) CI Compatibility & Cross-Arch Packaging Discipline**:
   - Local development may run Swift 6.4 + macOS 26.5 SDK while GitHub Actions `macos-15` runs **Swift 6.2.1 + macOS 15.5 SDK**. Never use property-wrapper closure parameter syntax (`ForEach($items) { $item in ... }`) because Swift 6.2.1 aborts `swift-frontend` with `LocalDiscriminator == InvalidDiscriminator` (`Decl.cpp:3803`) on conditional/nested closures—pass `Binding<Element>` to a child `View` with `@Binding var` instead. Also never rely on Swift 6.4-only type inference such as bare leading-dot `.white` / `.white.opacity(...)` inside ternary expressions passed to generic `.foregroundStyle<S: ShapeStyle>(...)` (always use explicit `Color.white`), never call `@MainActor`-isolated helpers from `NSView`/`NSTextField` `deinit`, always keep `CommandMenu`/`Menu`/`@CommandsBuilder` blocks at ≤10 direct children using `Group { ... }`, and write explicit `import Combine` when declaring `ObservableObject`/`@Published`.
   - Every CI lane whose test filter runs sidecar-backed plugin tests (`HTTPClientPluginTests`) MUST build `macidea-http-sidecar` first; `build-official-plugins.sh` MUST check `lipo -verify_arch` for the requested triple instead of falling back to untargeted host binaries; `package-app.sh` MUST fail loudly if an `x86_64` sidecar slice is missing in universal mode. Enforced statically by `scripts/verify-macos-app-build-safety.sh`.

---

## 4. Closed-Loop Workflow: Build -> Review -> Test -> Doc Sync

For every non-trivial feature, optimization, or bug-fix batch:

1. **Red -> Green Regression Tests**: Reproduce the bug or performance invariant with a bounded deterministic test (following `.agents/skills/write-stable-tests/SKILL.md`) before declaring completion.
2. **Independent Codex CLI Review**: Run `codex review --uncommitted -c model="codex-auto-review"` and resolve all P0/P1 and actionable P2 findings until clean.
3. **Full Multi-Dimensional Verification**:
   - All 11 static/contract/boundary/localization/stability checks: `cargo fmt --check`, `verify-rust-core-comments.sh`, `verify-rust-core-layout.sh`, `verify-service-boundaries.sh`, `verify-module-boundaries.sh`, `verify-shared-contracts.sh`, `verify-localization-usage.sh`, `verify-test-stability.sh`, `verify-core.sh`, `verify-git-graph.sh`, `verify-official-plugins.sh` (18/18), `git diff --check`.
   - Full timed Rust 5-crate workspace suites (`run-rust-tests-with-timing.mjs` across `macidea-core`, `macidea-db-sidecar`, `macidea-db-mcp`, `macidea-git-host`, `macidea-http-sidecar`), `./scripts/verify-rust-core.sh`, and full timed macOS Swift suite (`test-stability-macos.sh` with `SDKROOT=MacOSX26.5.sdk`, `MACIDEA_SWIFT_BUILD_SYSTEM=native`, `-Xlinker -force_load`).
4. **Clean Release Packaging & Live Verification**:
   - Commit cleanly by logical feature batch (never mix unrelated changes), build Release from clean `HEAD` (`MACIDEA_ARCH=arm64 ./scripts/package-app.sh`), verify `MacIDEABuildGitRevision == HEAD` + `MacIDEABuildGitDirty == false` + `codesign --verify --deep --strict` + `en.lproj`-only host + all 18 official plugins, safely replace `/Applications/MacIDEA.app` with rollback protection, launch/quit live check, and confirm **zero leftover MacIDEA/LSP/DAP/sidecar processes**.
5. **Mandatory Documentation Sync (every completed batch)**:
   - Update:
     - [docs/architecture/product-roadmap-and-rust-review.md](product-roadmap-and-rust-review.md)
     - [docs/architecture/goland-parity-implementation.md](goland-parity-implementation.md)
     - [docs/architecture/performance-optimization.md](performance-optimization.md)
     - Feature-specific docs (e.g., [plugin-architecture.md](plugin-architecture.md), [ai-agent-t3code-done.md](ai-agent-t3code-done.md))
     - [AGENTS.md](../../AGENTS.md), [README.md](../../README.md), and [README.zh-CN.md](../../README.zh-CN.md) when baselines or product capabilities evolve.
   - Record ONLY verified numbers and honest limitations; never invent unmeasured metrics.
