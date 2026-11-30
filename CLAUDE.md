@.agents/skills/develop-macidea/SKILL.md

Read and follow [AGENTS.md](AGENTS.md) for MacIDEA's product scope, layer
boundaries, lifecycle/layout requirements, closed-loop engineering &
verification gates, and production-verified pitfalls checklist.

Key invariants:
- Ship macOS only (Swift 6 + SwiftUI/AppKit + native `NSTextView` + Rust Core +
  3-tier `memmap2`/`ropey` large-file engine); exclude Windows, Java
  framework/JDK/JDTLS packaging, and Monaco/Electron.
- Ship English (`en.lproj`) as the sole built-in host language; deliver Chinese
  (`dev.macidea.plugin.langpack-zh-hans`) and additional languages via zero-code
  declarative Language Pack plugins.
- Prioritize Go, Rust, Python, and HTTP Client via 4 separate signed official
  native bundles (`GoSupport`, `RustSupport`, `PythonSupport`, `HTTPSupport`)
  plus 14 declarative syntax & localization packs, and native AI Agent
  collaboration. Never add stored properties to frozen v1 ABI structs
  (`PluginManifest`, `LanguageServerExtensionConfiguration`,
  `LanguageSyntaxProfile`).
- Preserve module ownership, document leases/freshness, transactional
  replacement Apply, shared Undo/Redo, disk rollback, and clean process cleanup.
- Run independent Codex CLI review (`codex review --uncommitted -c model="codex-auto-review"`)
  and full verification gates (including `./scripts/verify-localization-usage.sh`)
  for every non-trivial change.
- For test work also load `.agents/skills/write-stable-tests/SKILL.md`. For
  release work also load `.agents/skills/release-macidea/SKILL.md`.
- Do not push, create tags, or publish releases unless explicitly requested.
