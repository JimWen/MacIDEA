# Markdown preview third-party notices

All preview dependencies are bundled with MacIDEA and loaded from the application resource bundle. The runtime does not load scripts, styles, or fonts from a CDN.

- KaTeX 0.16.0 and its fonts — MIT — `vendor/katex-LICENSE`
- Mermaid 11.14.0 — MIT — `vendor/mermaid-LICENSE`
- D3 6.7.0 — ISC — `vendor/d3-LICENSE`
- markmap-lib 0.14.1 — MIT — `vendor/markmap-lib-LICENSE`
- markmap-view 0.14.0 — MIT — `vendor/markmap-view-LICENSE`

These files come from the matching npm distributions. Code-block syntax highlighting is rendered in Rust Core via `syntect` + `two-face`. PlantUML and its encoder are intentionally not included.
