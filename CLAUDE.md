@.agents/skills/develop-macidea/SKILL.md

Read and follow [AGENTS.md](AGENTS.md) for MacIDEA's product scope, layer
boundaries, lifecycle/layout requirements, closed-loop engineering &
verification gates, and production-verified pitfalls checklist.

Key invariants:
- Ship macOS only (Swift 6 + SwiftUI/AppKit + native `NSTextView` + Rust Core);
  exclude Windows, Java framework/JDK/JDTLS packaging, and Monaco/Electron.
- Prioritize Go, Rust, and Python via separate signed official bundles plus
  zero-code declarative JSON syntax plugins, and native AI Agent collaboration.
- Preserve module ownership, document leases/freshness, transactional
  replacement Apply, shared Undo/Redo, disk rollback, and clean process cleanup.
- For test work also load `.agents/skills/write-stable-tests/SKILL.md`. For
  release work also load `.agents/skills/release-macidea/SKILL.md`.
- Do not push, create tags, or publish releases unless explicitly requested.
