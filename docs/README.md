# MacIDEA Documentation Index

## Core Architecture & Engineering Standards

- [Repository Layout & Shared Boundaries](architecture/repository-layout.md) — Directory ownership, Swift/Rust C-ABI boundary, and module structure.
- [Engineering Principles](architecture/engineering-principles.md) — Rust Core & native macOS performance rules, security hygiene, and verification gates.
- [Performance Optimization & Roadmap](architecture/performance-optimization.md) — Measured baselines, completed hot-path optimizations, and prioritized optimization batches.
- [Product Roadmap & Rust Core Review](architecture/product-roadmap-and-rust-review.md) — Prioritized P0–P3 evolution plan, mature Rust crate upgrade review, Markdown & structured format enhancements, large-file engine design, and pluggable i18n language packs.
- [macOS Service Boundaries](architecture/mac-service-boundaries.md) — Layer separation between `Core/`, `Services/`, `Platform/MacOS/`, and SwiftUI/AppKit views.
- [Module Runtime](architecture/module-runtime.md) — On-demand feature module lifecycle (`activate` / `sleep` / `shutdown`).
- [Plugin Architecture](architecture/plugin-architecture.md) — Official signed native `.bundle` plugins (`GoSupport`, `RustSupport`, `PythonSupport`, `HTTPSupport` + `macidea-http-sidecar`, `WebSupport`) and zero-code declarative JSON syntax & localization language packs (`14` packs including `dev.macidea.plugin.langpack-zh-hans`).
- [macOS Rust Core Linking](architecture/macos-rust-linking.md) — Strong static linking (`libmacidea_core.a`) and verification contract.

## Feature Architecture & Design

- [AI Agent Workbench](architecture/ai-agent-t3code-done.md) — Native right-sidebar AI Agent module supporting Antigravity CLI (ACP), Codex CLI, Claude Code CLI, Direct HTTP Streaming, Plan mode, Git worktrees, and checkpoints.
- [Go / Rust / Python Parity Overview](architecture/goland-parity-implementation.md) — Feature progress, benchmark methodology, and parity tracking against GoLand / RustRover / PyCharm.
- [Refactoring Status (B6)](architecture/goland-parity-b6-refactor.md) — Ordered `WorkspaceEdit`, `prepareRename`, inline rename, and cross-file undo.
- [Syntax & Completion Architecture](architecture/syntax-and-completion.md) — Single-pass lexers, default Lightweight Mode, and on-demand Precision LSP.
- [Language Support](architecture/language-support.md) & [Language Tooling](architecture/language-tooling.md) — Language providers, runtime discovery, and tool integration.
- [Project Toolchain Configuration](architecture/project-toolchain-configuration.md) — `.macidea/` layered configuration schemas and toolchain validation.
- [Git Execution & Console](architecture/git-execution-and-project-console.md), [Git Status Observation](architecture/git-status-observation.md), & [macOS Git Graph](architecture/macos-git-graph.md).
- [macOS Updates](architecture/macos-updates.md) — Release manifest, optional Sparkle EdDSA feeds, and rollback safety.

## Operations, Performance & Releases

- [CI Builds & Workflows](ci-builds.md)
- [macOS Interaction Performance Baseline](performance/macos-interaction-baseline.md)
- [Integration & System-Resource Benchmark Baseline](performance/integration-benchmark-baseline.md)
- [Release Notes Template](releases/TEMPLATE.md), [v0.5.0 Release Notes](releases/v0.5.0.md), [v0.4.1 Release Notes](releases/v0.4.1.md), [v0.4.0 Release Notes](releases/v0.4.0.md), [v0.3.0 Release Notes](releases/v0.3.0.md), [v0.2.0 Release Notes](releases/v0.2.0.md), & [v0.1.0 Release Notes](releases/v0.1.0.md)
- [Shared Contracts](../shared/README.md)
