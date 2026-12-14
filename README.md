<div align="center">
  <img src="./macos/Resources/AppIcon.png" width="112" alt="MacIDEA app icon">

  <h1>MacIDEA</h1>

  <p><strong>A lightweight, high-performance native macOS IDE built for AI Agent collaboration (Go / Rust / Python / Web)</strong></p>

  <p>
    <a href="./README.zh-CN.md"><strong>简体中文</strong></a> ·
    <a href="#why-macidea">Why MacIDEA</a> ·
    <a href="#core-goals">Core goals</a> ·
    <a href="#capabilities-and-benchmarks">Capabilities &amp; benchmarks</a> ·
    <a href="#roadmap">Roadmap</a> ·
    <a href="#download-and-install">Download</a> ·
    <a href="#architecture">Architecture</a> ·
    <a href="#build-from-source">Build</a> ·
    <a href="#origins-and-acknowledgments">Acknowledgments</a>
  </p>

  <p>
    <a href="https://github.com/JimWen/MacIDEA/releases/latest"><img src="https://img.shields.io/github/v/release/JimWen/MacIDEA?style=flat&label=release&logo=github&logoColor=white" alt="Latest release"></a>
    <img src="https://img.shields.io/badge/macOS-13%2B-111827?style=flat&logo=apple&logoColor=white" alt="macOS 13+">
    <img src="https://img.shields.io/badge/arch-Apple%20Silicon%20%7C%20Intel-0f172a?style=flat" alt="Apple Silicon and Intel">
    <img src="https://img.shields.io/badge/baseline%20memory-~300--400%20MB-159957?style=flat" alt="300 to 400 MB baseline memory">
    <a href="./LICENSE"><img src="https://img.shields.io/badge/license-Apache%202.0-2563eb?style=flat" alt="Apache License 2.0"></a>
    <a href="https://github.com/JimWen/MacIDEA/issues"><img src="https://img.shields.io/badge/feedback-Issues%20Only-0ea5e9?style=flat&logo=github" alt="Feedback via Issues"></a>
  </p>
</div>

## Why MacIDEA

AI coding assistants and autonomous agents now write and edit a rapidly growing share of our code. Yet day-to-day engineering still depends on a fast, trustworthy native IDE to **read large repositories, jump through symbols, run and breakpoint-debug apps/tests, review every Git diff, inspect databases, and supervise AI agents inside a safe local loop** (transactional multi-file edits, isolated Git worktrees, one-click checkpoint rollback, and interactive tool approvals).

Keeping a multi-gigabyte JVM IDE or an Electron shell open all day just for those core workflows feels unnecessarily heavy on modern Macs. **MacIDEA** was created to deliver the crisp, native responsiveness of macOS (Swift 6 + SwiftUI/AppKit + native `NSTextView`) paired with a deterministic **Rust Core** and first-class **AI Agent collaboration**—without heavyweight bloat.

## Core Goals

1. **Lightweight, native macOS performance first:**
   - Pure native **AppKit / `NSTextView`** editor with a **Warm Tab Pool**, viewport-bounded single-pass syntax highlighting, zero hot-path O(N²), and background power savings (display-link monitoring automatically pauses when inactive).
   - **Process-free Lightweight Intelligence by default** (in-process Rust Core symbol, trigram, folding, hover, and signature engine using ~18 MB with 0 LSP child processes), with one-click upgrade to **Precision LSP** on demand.
   - Typical baseline memory of **~300–400 MB** on regular projects, with terminals, language servers, debuggers, and database helpers starting strictly on demand.
2. **Native AI Agent collaboration workbench (`⌘⇧L`):**
   - Built-in resizable right-sidebar AI Agent module inspired by **T3 Code**, supporting **Antigravity CLI (`agy acp`, ACP v1 JSON-RPC 2.0 with live interactive approvals)**, **Codex CLI**, **Claude Code CLI**, and **Direct HTTP Streaming** (including image attachments).
   - Native SwiftUI block-level streaming Markdown renderer (zero `WKWebView`), unified model & reasoning-effort selector, Plan mode proposal execution, isolated **Git worktrees**, universal Git-tree + dirty-buffer **checkpoint rollback**, inline Diff review / single-file discard / AI Commit & Push, and editor context-menu actions.
3. **Go / Rust / Python as Tier-1 languages (modular plugin architecture):**
   - Delivered as separate, signed native official bundles (**`GoSupport.bundle`**, **`RustSupport.bundle`**, **`PythonSupport.bundle`**) targeting **GoLand / RustRover / PyCharm** ergonomics: project environment & External Libraries views, single-pass + semantic highlighting, modern non-blocking completion popup, inline rename (`⇧F6`), Refactor This (`⌃T`), runnable app/test/benchmark gutters, and breakpoint debugging (`dlv`, `lldb-dap`, `debugpy`).
   - Zero-code **declarative JSON language plugins** (`syntax.json`) for rapid syntax/file-type expansion without compiling native code.
   - **Tier-2 planned:** Web stack (**TypeScript / JavaScript / HTML / CSS**).
4. **Complete local development loop:**
   - Focus-safe Double-Shift / `⌘⇧O` Search Everywhere, project-wide transactional search & replace with exclusions and shared Undo/Redo, Git history graph & side-by-side Diff/Blame/Stash/Worktrees, Metal-accelerated native terminal (SwiftTerm), Local History, and a multi-database SQL workspace (`SQLite`, `PostgreSQL`, `MySQL`, `SQL Server`, `MongoDB`, `Redis`, `Nacos`) with an integrated MCP helper.

## Capabilities and Benchmarks

### Delivered Capabilities

| Area | Highlights in MacIDEA |
| --- | --- |
| **Editor, Markdown & Large Files** | Native `NSTextView` with memory-budgeted Warm Tab Pool (16 views / 24 MiB raw UTF-8 across all windows), 3-tier large-file engine (`standard` / 2–20 MiB `fast-native` / >20 MiB–2 GiB Rust `memmap2`+`ropey`+`memchr` virtualized viewer), UTF-16 & IME safety, single-pass lexers + LSP `semanticTokens`, JetBrains-style TOML/JSON/JSONC/SQL/INI/HTML folding (`Ctrl+Shift+-/+` & `⌘⇧-/+`), `comrak` + `syntect`/`two-face` Markdown split preview, and Web/HTML/JS/TS smart editing (plugin-gated floating browser bar with live reload, Emmet-lite, paired tag rename, gutter color picker) |
| **AI Agent & Inline AI** | On-demand `MacIDEAAIAgentModule` (`⌘⇧L`, AI-first right docking default), Antigravity CLI ACP + Codex + Claude Code + Direct HTTP, native streaming Markdown, Plan mode, Git worktree isolation, checkpoint rollback, inline Diff review & AI Commit; plus inline `⌘K` streaming edits, `@file`/`@symbol`/`@git` context chips, opt-in Ghost Text, and loopback IDE MCP Server / external MCP clients |
| **Official plugin ecosystem (19 packs)** | 5 signed native bundles (`GoSupport`, `RustSupport`, `PythonSupport`, Postman-grade `HTTPSupport` + `macidea-http-sidecar`, and `WebSupport` for TypeScript/JavaScript/Node.js/HTML/CSS) + 14 zero-code declarative packs (13 split language syntax packs + Simplified Chinese language pack `dev.macidea.plugin.langpack-zh-hans` with zero-restart hot switching; English-default host) |
| **GoLand-grade themes, terminal & navigation** | Decoupled GoLand UI Themes & Editor Color Schemes (`.icls` / `.theme.json` import), local iTerm2 profile alignment, Compact Mode, File Colors, Scratch Files, TODO panel, Default Lightweight Mode + on-demand Precision LSP, empty-editor shortcuts & popups (`⌘O`, `⇧⌘O`, `⌘E`, ``⌃` ``, `⇧ ⇧`, `⌘F12`), non-blocking completion popup, inline rename (`⇧F6`), `Refactor This` (`⌃T`), and draggable docked tool windows |
| **Run & breakpoint debugging** | Auto-detected project run configs (`.macidea/`), runnable gutters for main/test/benchmark targets, and multi-language breakpoint debugging (`dlv` / `lldb-dap` / `debugpy` / Node Inspector) with process-group cleanup |
| **Search, Git, Terminal & DB** | Hierarchical `.gitignore` + streaming zero-copy async disk-backed Rust `roaring`/Trigram/`nucleo-matcher` search, safe transactional replace, single-subprocess `git.status` + `imara-diff`/`similar` Diff engine + streaming Git log (50k commits) & branch graph, native SwiftTerm terminal with synchronous focus handoff, and multi-DB SQL workspace (native AppKit recycled `NSTableView` grid + `sqlparser` AST read-only guards) + `macidea-db-mcp` |

### Measured Performance Baseline

> Desktop comparisons come from side-by-side benchmarks on Apple Silicon macOS against GoLand, RustRover, and PyCharm; full methodology and logs are documented in [goland-parity-implementation.md](./docs/architecture/goland-parity-implementation.md) and [performance-optimization.md](./docs/architecture/performance-optimization.md).

| Metric | Scenario | MacIDEA Measured | Reference |
| --- | --- | --- | --- |
| **Lightweight Rust Core** | In-process symbol / hover / folding / completion | **18.36 MB RSS · 0 LSP processes** (def 1.09 ms · hover 0.96 ms · fold 0.59 ms · completion 2.16 ms) | Process-free default |
| **Baseline app RSS** | Opening a regular project | **~300–400 MB** | Heavyweight IDEs typically 1.5–2+ GB |
| **Large-repo main RSS** | Hugo (2,619 files + Git log, 120s median) | **349.9 MiB** | GoLand main 1,815.8 MiB (~1/5) |
| **Git log hot open** | Hugo (1,037 commits, `⌘9`) | **773–807 ms** | GoLand 1,867–2,100 ms (**2.3×–2.6× faster**) |
| **Core Search Everywhere** | Release Core hot median (×5) | Hugo **11.1 ms** · Cargo **9.6 ms** · Django **111.3 ms** · Vue **2.6 ms** | Trigram + multi-language symbol index |
| **Run to first output** | Minimal app (`21 × 2` → `42`) | Go **665 ms** · Rust **501 ms** · Python **58 ms** | Direct native launch |
| **SQLite query latency** | Expression aggregate query via `macidea-db-sidecar` | **22–35 ms** | GoLand SQLite JDBC 85–500 ms |

## Roadmap

- [x] **v0.1.0 Foundation:** Native macOS workbench, Warm Tab Pool, default Lightweight Mode + on-demand Precision LSP, Go / Rust / Python signed native bundles, T3 Code–style AI Agent sidebar, Git / Terminal / Database workspaces, and automated macOS CI + dual-arch Release pipeline.
- [x] **v0.2.0 — Native Performance, HTTP Client, Large Files & Pluggable i18n:** Postman-grade Rust `HTTPSupport.bundle` plugin, 13 split declarative syntax packs, `comrak`+`syntect` Markdown split preview & JSON/JSONL/YAML/XML/TOML offline engine, GoLand empty-editor shortcuts/popups (`⌘O`, `⇧⌘O`, `⌘E`, ``⌃` ``, `⇧ ⇧`, `⌘F12`) & 6-zone draggable docked tool windows, 3-tier `memmap2`+`ropey` virtualized large-file engine (20 MiB–2 GiB), English-default host + zero-code Chinese Language Pack (`dev.macidea.plugin.langpack-zh-hans`), dedicated About MacIDEA window with release date, `sqlparser` AST & DB read-only guards, Git smart refresh & batch staging, and `macidea-db-sidecar --serve` persistent pool caching.
- [x] **v0.3.0 — Large-Project Memory Reclamation & Click-to-Open Speed:** Immediate editor TextKit 1 and Markdown `WKWebView` teardown on tab close, per-file Git/Blame/diagnostics/symbol/undo cache eviction, bounded LRU Rust search index & LSP close cancellation, single-pass YAML lexer with coalesced attribute state runs, flattened `LazyVStack` Project sidebar virtualization, and off-main incremental file watching & single-hop file loading.
- [x] **v0.4.0 — GoLand Themes, iTerm2 & Right Docking, Mature Components, Web Stack & Inline AI:** Decoupled GoLand UI Themes & Editor Color Schemes (`.icls`/`.theme.json` import), local iTerm2 profile alignment & AI-first right docking, Compact Mode / File Colors / Scratch Files / TODO panel, `imara-diff`+`similar` diff engine, native AppKit recycled `NSTableView` DB grid, hierarchical `.gitignore` + zero-copy async disk-backed search index, single-subprocess `git.status`, SIMD `memchr2` `vdoc` find, official signed `WebSupport.bundle` (19/19 official plugins), plugin-gated HTML floating browser bar with live reload + Web/JS/TS smart editing, JetBrains TOML/JSON/SQL/INI/HTML folding (`Ctrl+Shift+-/+`), inline `⌘K` streaming edit + `@symbol`/`@git` chips + opt-in Ghost Text + loopback IDE MCP Server, and repeatable integration & CPU/memory/disk regression benchmark harness ([integration-benchmark-baseline.md](./docs/performance/integration-benchmark-baseline.md)).
- [x] **v0.4.1 — GoLand Settings Parity, Standalone File Experience & Track 0–2 Core Speedups:** GoLand-aligned collapsible Settings hierarchy (Appearance & Behavior, Editor General/Editing/Font/Color Scheme/Code Style/File Encodings, save normalization), standalone right-click Markdown/HTML/SVG split-preview & window-tab parity, polished HTML floating preview bar, faster large JSON folding, Release `-O -wmo` official plugins (`-23.7%` binary size) with parallel live signature verification (`7.5×`), persistent `macidea-db-sidecar --serve` (`355×`) & `macidea-http-sidecar --serve` v2 (`894×`) with zero-TOCTOU live-PID verification, additive binary FFI ABI v2 with versioned Rope handles (`175×–9,420×`), backpressured `lsp.waitEvents` push pump, and Swift `-O` FFI/sidecar regression gating in `bench-integration-baseline.mjs`.
- [x] **v0.5.0 — Multi-Project Memory Governance, Fast File Open & GoLand Markdown Wide/Narrow Preview:** GoLand-aligned Markdown preview Wide (default) and Narrow layout switching with zero diagram re-render, non-blocking Markdown rendering with bounded highlighting and lazy script loading, background preview hibernation and idle warm-editor/module reclamation across multi-project windows, compressed v3 search index snapshots (`-62.5%` snapshot size) with bounded memory budget, faster cold opens for regular and multi-megabyte editable files, and hardened LSP/sidecar/terminal lifecycle teardown.
- [ ] **Next — Deep Codebase Modularity & Tab-Switch Broadcast Pruning:** Decouple active-tab selection from workbench-wide view invalidation, prune unused grammars from the main binary, and continue phased codebase reduction.
- [ ] **Explicitly Out of Scope:** Windows builds, bundled JDK / JDTLS / Maven / Spring / MyBatis frameworks, and replacing native `NSTextView` with Monaco/Electron.

## Download and Install

- **GitHub Releases (macOS 13+):** Download `MacIDEA-<version>-arm64.dmg` (Apple Silicon) or `MacIDEA-<version>-x86_64.dmg` (Intel) from [GitHub Releases](https://github.com/JimWen/MacIDEA/releases/latest).
- **Homebrew Cask:**

```bash
brew tap jimwen/macidea https://github.com/JimWen/MacIDEA.git
brew install --cask jimwen/macidea/macidea
brew upgrade --cask macidea
```

### If macOS says it cannot open `MacIDEA.app`

Early releases are ad-hoc signed and not yet notarized by Apple. After confirming your download came from [GitHub Releases](https://github.com/JimWen/MacIDEA/releases/latest):

1. In **Applications**, Control-click `MacIDEA.app` and choose **Open**.
2. If macOS still blocks it, remove the quarantine attribute in Terminal (only for trusted downloads):

```bash
xattr -dr com.apple.quarantine /Applications/MacIDEA.app
```

## Architecture

```mermaid
flowchart TB
    subgraph UI["Native macOS Workbench (SwiftUI / AppKit)"]
        Editor["Native NSTextView + VirtualizedCodeView · Warm Pool · Single-pass Lexer · Folding"]
        Panels["Draggable Docked Panels · Project · Structure · Search · Git/Diff · Run/Debug · SwiftTerm · Go/Cargo · HTTP · Database"]
        AgentUI["Right Sidebar AI Agent · Native Streaming Markdown · Plan · Worktree · Diff Review"]
    end

    subgraph Kernel["Swift 6 Modular Application Kernel"]
        AppModel["AppModel + Services + WorkspaceTextEditCoordinator (Leases / Freshness / Shared Undo)"]
        Modules["On-demand Modules · Workspace · LanguageIntelligence · Execution · Debug · Git · Search · LocalHistory · Terminal · Database · AIAgent · AIAssistance"]
        Plugins["Official Plugins (18) · 4 Signed Bundles (Go / Rust / Python / HTTP) + 14 Declarative Packs (13 Syntax + zh-Hans i18n)"]
    end

    subgraph Platform["macOS Platform Adapters (Platform/MacOS)"]
        Adapters["MacServiceContainer · ManagedProcessRegistry · Toolchain Discovery · Atomic 0o600 Secret Store"]
    end

    subgraph Rust["Deterministic Rust Core & Standalone Helpers"]
        Core["macidea-core (Static Lib · JSON + Handle C ABI) · Lightweight LSP · memmap2/ropey · Structured Data · comrak+syntect · Roaring/Nucleo Search · Git Graph"]
        Helpers["Standalone Helpers · macidea-git-host · macidea-db-sidecar · macidea-db-mcp · macidea-http-sidecar"]
    end

    UI --> AppModel
    AppModel --> Modules
    Modules --> Plugins
    AppModel --> Adapters
    Adapters -->|"JSON C ABI"| Core
    Adapters -->|"JSON-RPC / stdio / TCP"| Helpers
```

Browse the full [Documentation Index](./docs/README.md) for architecture, plugin, performance, and contract references.

## Build from Source

Requirements: macOS 13+, Swift 6.2+ (Xcode or Command Line Tools), Rust stable toolchain (`aarch64-apple-darwin` / `x86_64-apple-darwin`), and Node.js 20+ (for verification scripts).

```bash
# Run development preview (builds Rust Core + launches MacIDEA)
./scripts/preview.sh

# Build release app bundle (arm64 / x86_64 / universal)
MACIDEA_ARCH=arm64 ./scripts/package-app.sh
open dist/MacIDEA-arm64.app

# Run core verification gates
./scripts/test-macos.sh
./scripts/verify-core.sh
./scripts/verify-service-boundaries.sh
./scripts/verify-module-boundaries.sh
./scripts/verify-shared-contracts.sh
./scripts/verify-localization-usage.sh
./scripts/verify-official-plugins.sh
./scripts/verify-rust-core.sh
```

## Feedback & Collaboration

MacIDEA currently welcomes bug reports and feature requests through **[GitHub Issues](https://github.com/JimWen/MacIDEA/issues)**. External pull requests are temporarily closed during early rapid iteration—see [CONTRIBUTING.md](./CONTRIBUTING.md).

## Origins and Acknowledgments

MacIDEA is an independent open-source project originally forked from **[Lithe-IDEA](https://github.com/1lck/Lithe-IDEA)** (Apache License 2.0). We sincerely thank [@1lck](https://github.com/1lck) and all upstream Lithe-IDEA contributors for the initial Swift + Rust macOS IDE foundation.

MacIDEA also relies on and thanks these open-source projects:
- [DBX](https://github.com/t8y2/dbx) (Apache License 2.0 — database tooling reference, connection import compatibility, and database brand icons)
- [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm) (MIT License)
- [Sparkle](https://github.com/sparkle-project/Sparkle) (MIT License)
- [JetBrains IntelliJ Platform Icons](https://github.com/JetBrains/intellij-community) (Apache License 2.0)
- [Tree-sitter](https://tree-sitter.github.io/tree-sitter/) (MIT License)

See [NOTICE](./NOTICE) for full attribution details.

## License

MacIDEA is licensed under the [Apache License 2.0](./LICENSE).

*Disclaimer: MacIDEA is an independent open-source project and is not affiliated with, sponsored by, or endorsed by Apple Inc. or JetBrains s.r.o.*
