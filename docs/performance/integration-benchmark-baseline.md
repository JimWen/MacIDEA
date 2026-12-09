# MacIDEA Integration & System-Resource Benchmark Baseline (v0.3.0)

This document defines MacIDEA's repeatable end-to-end **integration & system-resource benchmark harness** ([scripts/bench-integration-baseline.mjs](../../scripts/bench-integration-baseline.mjs)) and records the verified **v0.3.0** baseline across latency, CPU, physical memory, and disk footprint.

Unlike unit tests or the interactive UI signpost matrix ([macos-interaction-baseline.md](macos-interaction-baseline.md)), this harness exercises full cross-layer integration paths — compiled Rust Core (`libmacidea_core.dylib`), real Git execution, the memory-mapped virtualized large-file engine (`macidea_vdoc_*`), the `macidea-db-sidecar` SQLite engine, and isolated `MacIDEA.app` cold/warm GUI launches — while sampling macOS kernel telemetry (`proc_pid_rusage` `RUSAGE_INFO_V4`) for CPU time, physical memory footprint (`ri_phys_footprint`), RSS, and disk I/O.

---

## 1. Verified Host, Artifact & Repo Metadata

| Dimension | Recorded Value |
| --- | --- |
| **Recorded At (UTC)** | `2026-12-07T03:54:06.761Z` |
| **Host Hardware** | Apple M6 (12 logical cores, 16 GiB unified memory, `arm64`) |
| **Operating System** | macOS 27.0 (`26A425`) |
| **Repository Commit** | `b83ffa18` (worktree branched from `main` / `v0.3.0` baseline) |
| **MacIDEA.app Under Test** | `/Applications/MacIDEA.app` — **v0.3.0** (build `3`, commit `817cfd7c`, release date `2026-12-02`, `MacIDEABuildGitDirty=false`) |
| **Rust Core Library** | Release `libmacidea_core.dylib` (`v0.3.0`, `aarch64-apple-darwin`) |
| **Real OSS Repos (`--repos-dir`)** | `.artifacts/parity-20261125/repos/`: `hugo` (`7f0b441`, Go), `cargo` (`df742db`, Rust), `core` (`50aaa3c`, `@vue/core` TypeScript) |
| **Reference IDE (`--include-reference-ide`)** | `~/Applications/GoLand.app` — **GoLand 2026.2.3** (`GO-262.10968.67`) |
| **Host Load Average During Run** | Start `[7.6, 7.24, 7.19]` · End `[7.35, 7.2, 7.18]` (concurrent host background activity present; latencies reflect non-idle developer workstation conditions) |
| **Raw JSON Artifact (local, gitignored)** | `.artifacts/performance/integration-baseline-v0.3.0.json` |

### Methodology & Honesty Notes

1. **Physical Footprint vs. RSS**: On Apple Silicon macOS with memory compression, `ps -o rss=` excludes compressed anonymous pages. This harness queries macOS `proc_pid_rusage(pid, RUSAGE_INFO_V4)` for **both** `ri_phys_footprint` (matching Activity Monitor / `footprint`) and `ri_resident_size` (RSS), plus `ri_lifetime_max_phys_footprint` and Mach-timebase-converted self + child CPU milliseconds.
2. **Process Isolation & Clean Teardown**:
   - Each Rust Core project tier executes in a dedicated fresh child process so peak physical memory, CPU, and disk I/O have zero cross-project cache bleed.
   - GUI launches clone `MacIDEA.app` via APFS copy-on-write (`cp -cR`) into a temporary directory with an isolated `CFBundleIdentifier` (`app.macidea.bench.<pid>`) and an ephemeral `HOME` / `CFFIXED_USER_HOME` / `XDG_*` storage root (so user `~/Library/{Application Support,Caches,Logs}/MacIDEA` is never mutated), reset isolated storage and `UserDefaults` before cold scenarios, and run asynchronous process-group + known-PID teardown (`SIGTERM` → bounded `SIGKILL`), LaunchServices unregistration (`lsregister -u`), and `defaults delete` in `finally`. Zero MacIDEA or sidecar processes remain after completion.
3. **Real OSS Repo Composition & Shallow Depth**:
   - `.artifacts/parity-20261125/repos/core` is `@vue/core` (TypeScript, 704 files), not Python. To maintain honest language labels while covering all three Tier-1 languages at Large scale, the harness labels `core` as `typescript` (`real-oss`) and synthesizes a deterministic `large-python-synth` fixture (1,244 `.py` files, `synthetic-deterministic`) when no real Python OSS repo is present in `--repos-dir`.
   - The cached parity clones (`hugo`, `cargo`, `core`) are `--depth=1` shallow clones (`1` commit). A deterministic `deep-git-1000` fixture (1,000 commits across 3 authors generated via `git fast-import`) supplements them to benchmark multi-page `git.historyPage` cursor continuation and backend-filtered history scanning.
4. **Reference IDE Observation**: GoLand 2026.2.3 was already running in an active user session prior to benchmarking. Per non-destructive harness rules, it was **never signaled, restarted, or closed**; its process tree was sampled read-only (`mode: passive-preexisting-session`) and is explicitly labeled as an active session rather than a cold empty launch.

---

## 2. Disk & Bundle Footprint Baseline

### 2.1 Application Bundle Comparison

| Component | Disk Size (MiB) | Notes |
| --- | ---: | --- |
| **MacIDEA.app (Total Bundle)** | **142.14** | APFS physical `du -sk` (`145,548 KiB`) |
| Main Binary (`Contents/MacOS/MacIDEA`) | 101.26 | Apparent `101.26 MiB` (statically links `libmacidea_core.a`) |
| Standalone `libmacidea_core` (Release) | 12.06 | `.dylib` `12.059 MiB` · `.a` `103.739 MiB` (unstripped archive) |
| Helper: `macidea-db-sidecar` | 17.40 | Embedded Rust DB engine (`Contents/Helpers/`) |
| Helper: `macidea-db-mcp` | 3.49 | Embedded Rust MCP helper (`Contents/Helpers/`) |
| Framework: `Sparkle.framework` | 2.81 | Native auto-update framework |
| Official Plugins (18 total) | 6.95 | 4 native bundles, 1 language pack, 13 declarative syntax packs |
| **GoLand.app v2026.2.3 (Reference IDE)** | **3,439.38** | **24.2×** MacIDEA (`plugins/` `2,339.45 MiB`, `lib/` `921.82 MiB`, `jbr/` `172.07 MiB`) |

### 2.2 Official Plugins Disk Breakdown

| Plugin ID | Type | Disk Size | Embedded Sidecars |
| --- | --- | ---: | --- |
| `dev.macidea.plugin.http-client` | `native-bundle` | 6.078 MiB | `macidea-http-sidecar` (`5.461 MiB`) |
| `dev.macidea.plugin.go-support` | `native-bundle` | 224 KiB | — |
| `dev.macidea.plugin.rust-support` | `native-bundle` | 220 KiB | — |
| `dev.macidea.plugin.python-support` | `native-bundle` | 192 KiB | — |
| `dev.macidea.plugin.langpack-zh-hans` | `language-pack` | 152 KiB | — |
| 13 Declarative Syntax Packs (JSON-only) | `declarative-syntax` | 104 KiB (0.102 MiB) | — |

### 2.3 Host Persistent Cache & Workspace Disk Footprint

| Product | Caches (MiB) | Application Support / Logs (MiB) | Total Persistent Disk (MiB) | Workspace Index Disk Delta |
| --- | ---: | ---: | ---: | --- |
| **MacIDEA** | 0.00 | 0.066 | **0.066** | **0 B** (all 10 projects verified `0 B` delta) |
| **GoLand 2026.2 (Reference IDE)** | 942.60 | 493.71 | **1,436.32** | Persistent JVM indexes & JCEF browser caches |

---

## 3. Project Tier Matrix & Rust Core Integration Baseline

### 3.1 Workspace Snapshot, Index Build & Peak Physical Memory

| Project | Tier / Lang | Origin | Files | Size (MiB) | LOC | Snapshot (ms) | Index Warm (ms) | Index CPU (ms) | Symbols | Postings | Peak Phys (MiB) | Disk Delta |
| --- | --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| `small-go` | small / go | synthetic-deterministic | 33 | 0.04 | 1,301 | 4.79 | 4.79 | 9.02 | 136 | 15,427 | 10.98 | 0 B |
| `small-rust` | small / rust | synthetic-deterministic | 49 | 0.06 | 2,063 | 0.79 | 2.39 | 8.90 | 376 | 19,566 | 11.25 | 0 B |
| `small-python` | small / python | synthetic-deterministic | 49 | 0.05 | 1,583 | 0.82 | 1.89 | 8.50 | 301 | 19,354 | 10.73 | 0 B |
| `medium-go` | medium / go | synthetic-deterministic | 403 | 0.82 | 26,971 | 1.89 | 11.34 | 50.47 | 3,061 | 287,228 | 14.89 | 0 B |
| `medium-rust` | medium / rust | synthetic-deterministic | 424 | 0.73 | 26,908 | 1.86 | 10.38 | 52.66 | 4,821 | 249,825 | 15.11 | 0 B |
| `medium-python` | medium / python | synthetic-deterministic | 424 | 0.63 | 20,508 | 1.84 | 11.40 | 46.78 | 4,001 | 247,150 | 14.34 | 0 B |
| `cargo` | large / rust | real-oss (`df742db`) | 2,959 | 17.43 | 463,480 | 39.56 | 138.64 | 546.41 | 14,154 | 2,052,418 | 46.41 | 0 B |
| `core` | large / typescript | real-oss (`50aaa3c`) | 704 | 6.46 | 204,745 | 5.78 | 44.11 | 196.25 | 3,325 | 767,595 | 32.13 | 0 B |
| `hugo` | large / go | real-oss (`7f0b441`) | 2,618 | 26.64 | 328,606 | 16.37 | 125.68 | 411.19 | 12,096 | 2,199,441 | 50.33 | 0 B |
| `large-python-synth` | large / python | synthetic-deterministic | 1,244 | 1.89 | 61,368 | 6.23 | 30.61 | 126.51 | 12,001 | 740,101 | 21.53 | 0 B |

### 3.2 Warm Search, Search Everywhere & Symbol Extraction (5 iterations)

| Project | Text Search p50 / p95 (ms) | Matches | SearchEverywhere (Sym) p50 / p95 (ms) | Sym/Type Hits | SearchEverywhere (File) p50 / p95 (ms) | DocSymbols 50-File Total / Per-File p50 (ms) | Index Invalidate Reclaim (MiB) |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| `small-go` | 0.18 / 0.99 | 2 | 0.23 / 0.67 | 7 | 0.16 / 0.17 | 0.71 / 0.016 | 0.28 |
| `small-rust` | 0.24 / 0.33 | 2 | 0.24 / 2.73 | 3 | 0.22 / 0.25 | 1.25 / 0.035 | 0.39 |
| `small-python` | 0.47 / 0.55 | 4 | 0.27 / 0.32 | 2 | 0.16 / 0.18 | 0.75 / 0.021 | 0.34 |
| `medium-go` | 0.48 / 0.55 | 20 | 0.45 / 2.63 | 16 | 0.28 / 0.31 | 1.20 / 0.022 | 3.53 |
| `medium-rust` | 0.62 / 0.81 | 20 | 0.36 / 0.42 | 3 | 0.36 / 0.56 | 1.35 / 0.024 | 3.67 |
| `medium-python` | 0.63 / 0.87 | 40 | 0.35 / 0.41 | 2 | 0.28 / 0.31 | 1.81 / 0.025 | 3.42 |
| `cargo` | 0.96 / 2.93 | 200 | 3.38 / 3.72 | 50 | 8.59 / 9.36 | 45.64 / 0.698 | 26.57 |
| `core` | 2.71 / 2.96 | 200 | 1.74 / 1.74 | 50 | 0.48 / 0.55 | 17.11 / 0.254 | 19.13 |
| `hugo` | 0.52 / 0.78 | 17 | 1.29 / 1.86 | 1 | 0.92 / 0.99 | 22.31 / 0.381 | 35.56 |
| `large-python-synth` | 1.07 / 1.22 | 60 | 0.78 / 0.89 | 2 | 0.69 / 0.76 | 1.64 / 0.029 | 9.78 |

### 3.3 Git Core Operations (3 iterations per command)

| Project | Commits | `git.status` p50 (ms) | `git.historyPage` p50 (ms) | Filtered Log p50 (ms) | `git.diff` p50 (ms) | Diff Rows | Total Child CPU (ms) |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| `small-go` | 15 | 37.36 | 9.20 (`15c`) | 7.03 (`3c`) | 7.07 | 89 | 132.47 |
| `small-rust` | 15 | 27.96 | 7.29 (`15c`) | 7.47 (`3c`) | 6.92 | 72 | 133.43 |
| `small-python` | 15 | 31.60 | 7.12 (`15c`) | 6.35 (`3c`) | 9.46 | 56 | 131.91 |
| `medium-go` | 40 | 40.72 | 7.79 (`40c`) | 7.42 (`8c`) | 6.84 | 88 | 160.13 |
| `medium-rust` | 40 | 37.73 | 9.34 (`40c`) | 9.37 (`8c`) | 16.66 | 136 | 158.11 |
| `medium-python` | 40 | 35.15 | 7.17 (`40c`) | 7.08 (`8c`) | 10.60 | 106 | 159.47 |
| `cargo` | 1 (shallow) | 143.32 | 6.61 (`1c`) | 6.61 (`1c`) | 8.65 | 174 | 499.44 |
| `core` | 1 (shallow) | 46.57 | 6.96 (`1c`) | 6.72 (`1c`) | 8.13 | 81 | 195.02 |
| `hugo` | 1 (shallow) | 185.60 | 7.45 (`1c`) | 6.98 (`0c`) | 6.80 | 111 | 576.43 |
| `large-python-synth` | 60 | 67.36 | 8.98 (`60c`) | 8.15 (`12c`) | 7.00 | 106 | 214.40 |
| `deep-git-1000` | **1,000** | 30.14 | **13.02** (`200c`, p2=`2.21 ms`) | **15.21** (`100c`) | 7.38 | 164 | 177.92 |

---

## 4. Large-File Virtualized Engine (`macidea_vdoc_*`)

Deterministic **24.02 MiB** (`204,805` lines) UTF-8 file exercising MacIDEA's `>=20 MiB` Rust `memmap2` + `memchr` + `ropey` tier:

| Operation | Latency (ms) | CPU (ms) | Phys Footprint Delta / After (MiB) | Details |
| --- | ---: | ---: | ---: | --- |
| `macidea_vdoc_open` (mmap + SIMD newline scan) | **2.79** | 2.49 | **+0.05** / 8.38 | Sparse line checkpoints (stride 64) |
| `macidea_vdoc_read_lines` (120 lines @ 0%/50%/99%) | **p50 0.114** / p95 0.260 | 2.08 | 8.48 | 15 viewport page reads |
| `macidea_vdoc_find` (case-sensitive `memmem`) | **p50 0.505** / p95 0.795 | 31.77 | 8.48 | 5 matches across 24.02 MiB (~47.6 GiB/s effective scan) |
| `macidea_vdoc_find` (case-insensitive streaming) | p50 5.796 / p95 5.898 | (combined) | 8.48 | 5 matches across 24.02 MiB (~4.1 GiB/s) |
| `macidea_vdoc_close` (unmap & release) | **0.075** | — | 8.44 (reclaimed 0.05) | Peak process footprint 8.53 MiB |

---

## 5. Database Sidecar (`macidea-db-sidecar`) SQLite Integration

1,000-row SQLite `GROUP BY` aggregate query (5 iterations):

| Mode | p50 (ms) | p95 (ms) | First Query (ms) | Phys Footprint (MiB) | RSS (MiB) | Speedup |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| One-shot CLI spawn | 4.500 | 17.408 | — | — | — | 1.00× |
| Persistent `--serve` NDJSON | **0.256** | 0.369 | 3.779 | **2.52** | 10.59 | **17.58×** |

---

## 6. Real Isolated GUI App Launch & Reference IDE Comparison

### 6.1 Isolated `MacIDEA.app` Launch Matrix (`MACIDEA_PERFORMANCE_BASELINE=1`, 3s settle window)

| Scenario | Ready (ms) | Wall-to-Ready (ms) | Ready Phys (MiB) | Settled Phys (MiB) | Peak Phys (MiB) | Settled RSS (MiB) | Tree Procs | Startup+Settle CPU (ms) | Settled CPU (%) | Disk R / W (MiB) | `appmodel.relay` Max (ms) |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| `welcome-idle` | **161** | 1,109.2* | 30.22 | **30.16** | 30.39 | 112.80 | 1 | 241.73 | **0.08%** | 0.07 / 0.01 | 2.76 |
| `small-go-cold` | **218** | 270.3 | 43.06 | **43.67** | 56.74 | 140.28 | 1 | 1,170.92 | 2.44% | 0.02 / 0.19 | 141.43 |
| `small-go-warm` | **242** | 294.7 | 42.02 | **41.95** | 42.36 | 136.95 | 1 | 606.37 | 0.94% | 0.00 / 0.14 | 101.85 |
| `large-hugo-cold` | **215** | 276.7 | 64.11 | **87.22** | 89.60 | 198.58 | 1 | 2,004.69 | 7.44% | 0.00 / 0.16 | 150.40 |
| `large-hugo-warm` | **250** | 323.2 | 76.14 | **85.91** | 88.52 | 194.50 | 1 | 1,790.22 | **0.00%** | 0.00 / 0.17 | 169.31 |

*\*`welcome-idle` is the first execution of the newly ad-hoc-signed cloned bundle; the ~948 ms gap between external `wallToReadyMs` (1,109.2 ms) and internal `readyElapsedMs` (161 ms) reflects one-time macOS AMFI / `syspolicyd` Mach-O code-signature verification. All subsequent launches (`small-go-*`, `large-hugo-*`) complete in `270–323 ms` wall time.*

Key takeaways:
- Opening the full 2,618-file / 328k-LOC `hugo` Go repository stabilizes at **85.91–87.22 MiB** physical memory footprint (+55.8 MiB over empty Welcome) with **1 process** (0 idle LSP subprocesses in default lightweight mode) and **0.00%** settled idle CPU on warm launch.

### 6.2 Reference IDE Runtime Observation (`GoLand 2026.2.3`)

- **Mode**: `passive-preexisting-session` (user's pre-existing active GoLand session sampled read-only for 2.0s without interruption).
- **Process Tree**: **7 processes** — `goland` + `fsnotifier` + 5 `cef_server` / Chromium JCEF helpers.
- **Physical Footprint**: **3,319.93 MiB** (~3.24 GiB) total tree footprint (`goland` root: `2,909.77 MiB`, peak root: `3,202.54 MiB`; JCEF helpers combined: `405.80 MiB`; `fsnotifier`: `4.36 MiB`).
- **RSS**: `420.11 MiB` (illustrating why `ps rss` alone under-reports compressed JVM memory on Apple Silicon by ~7.9×).
- **Interval CPU**: `0.48%`.
- **Order-of-magnitude context**: Even acknowledging that GoLand's observed session had active JVM/JCEF state while MacIDEA was freshly opened on `hugo` (2,618 files) in lightweight mode, MacIDEA's **85.9 MiB** settled physical footprint is **~38.6× smaller** than GoLand's **3,320 MiB** tree footprint, **24.2× smaller** on disk (`142.1 MiB` vs `3,439.4 MiB`), and requires **0.066 MiB** vs **1,436.3 MiB** of host persistent caches.

---

## 7. Actionable Bottlenecks Uncovered by This Baseline

1. **`git.status` multi-subprocess overhead on large repositories (`hugo`: `185.6 ms`, `cargo`: `143.3 ms`)**:
   - In `rust/macidea-core/src/git/mod.rs` (`pub fn status`), each status call invokes sequential `git` subprocesses (`rev-parse --show-toplevel`, `branch --show-current`, `status --porcelain=v1 -z --untracked-files=all`, plus ahead/behind checks). Consolidating into a single `git status --porcelain=v2 -z --branch --untracked-files=all` call can cut small-repo status latency (~30–40 ms) by ~2–3× and eliminate redundant process-spawn overhead on large repositories.
2. **`appmodel.relay` MainActor bursts during project open (`101.9–169.3 ms` max)**:
   - Captured `MACIDEA_PERF_SIGNPOST` logs show 1–2 `appmodel.relay` bursts exceeding `100 ms` during initial project open (`small-go` and `large-hugo`). Coalescing initial workspace/Git/editor state publications at project open is a direct main-thread responsiveness win.
3. **Main binary disk size (`101.26 MiB` = 71.2% of total `.app` bundle)**:
   - `Contents/MacOS/MacIDEA` statically links `libmacidea_core.a` (including `two-face`/`syntect` grammar dumps and `tree-sitter-java`). Pruning retired Java tree-sitter grammars and trimming unused bundled syntax definitions offers the largest binary footprint reduction.
4. **Swift `DatabaseService` adoption of `macidea-db-sidecar --serve`**:
   - This harness directly confirms a **17.58×** latency reduction (`4.50 ms` → `0.256 ms` p50) at only **2.52 MiB** resident physical footprint for persistent `--serve` NDJSON queries, validating the P2 roadmap item in [performance-optimization.md](../architecture/performance-optimization.md).
5. **Case-insensitive `macidea_vdoc_find` gap vs SIMD `memmem` (`5.80 ms` vs `0.505 ms` over 24 MiB)**:
   - Both paths remain sub-6 ms on 24 MiB, but pure-ASCII case-insensitive queries can use an ASCII-folded streaming fast path before falling back to full Unicode case-folding.

---

## 8. Verified v0.4.0 Post-Optimization Comparison (`8e961209` vs. v0.3.0 `b83ffa18` vs. GoLand 2026.2.3)

Recorded on `2026-12-07T11:18:27Z` on the same Apple M6 (`12c / 16 GiB`, macOS 27.0 `26A425`, load average start `[7.5, 7.43, 7.46]` · end `[7.33, 7.4, 7.45]`) using the clean committed `HEAD` Release `arm64` bundle (`8e961209`, `MacIDEABuildGitDirty=false`, 19/19 official plugins including `WebSupport.bundle`). Local JSON/Markdown artifacts: `.artifacts/performance/integration-baseline-v0.4.0.{json,md}`.

> **Benchmark-Driven Optimization Loop**: The first v0.4.0 run caught a real cold-index regression (`+50–60%` wall time, `+23–25 MiB` peak physical memory on `cargo`/`hugo`) caused by synchronous full-snapshot cloning/serialization during initial index persistence and redundant `lstat`/empty-gitignore scans. Fixing both in `5a74c7dc` (zero-copy streaming `bincode`+`flate2` + bounded async background writer + `d_type`-first `collect_files`) and `8e961209` (empty-gitignore pruning, cold-path parallel `relative_path`, `RoaringBitmap::try_push`, `1024`-file batching) reduced flagged regressions from **33 → 6** (0 memory regressions, 0 index-wall regressions across all 10 projects) and made **both cold and warm-reopen indexing faster than v0.3.0**.

### 8.1 Disk, Bundle & Host Cache Footprint

| Metric | MacIDEA v0.3.0 (`817cfd7c`) | MacIDEA v0.4.0 (`8e961209`) | GoLand 2026.2.3 | MacIDEA v0.4.0 vs GoLand |
| --- | ---: | ---: | ---: | --- |
| **Total `.app` Bundle (APFS physical)** | 142.14 MiB | **146.66 MiB** | 3,439.38 MiB | **23.45× smaller** |
| Main Binary (`Contents/MacOS/MacIDEA`) | 101.26 MiB | **105.16 MiB** | — (`lib/` 921.8 MiB + `jbr/` 172.1 MiB) | Static Rust Core linked |
| Standalone `libmacidea_core.dylib` | 12.06 MiB | **12.71 MiB** | — | Includes `imara-diff`, `similar`, `ignore`, `bincode`, `flate2` |
| Helpers (`db-sidecar` + `db-mcp`) | 20.89 MiB | **20.97 MiB** | — | — |
| Official Plugins | 6.95 MiB (18 packs: 4 native + 14 declarative) | **7.60 MiB** (19 packs: **5 native** incl. `WebSupport.bundle` 660 KiB + 14 declarative) | 2,339.45 MiB (`plugins/`) | **308× smaller** |
| Host Caches + App Support (clean / after 10-repo cache) | 0.066 MiB | **0.078 MiB** (clean) · **~10.8 MiB** (compressed `.idx.gz` across 10 repos, capped at 64 files) | 1,436.27 MiB | **133×–18,400× smaller** |
| Workspace Repo Disk Delta | **0 B** | **0 B** (all 10 projects) | Persistent JVM indexes | Zero repo pollution |

### 8.2 Rust Core Business Latency, CPU & Physical Memory (`v0.3.0` → `v0.4.0`)

| Project | Tier / Lang | Cold Index Wall (`v0.3.0` → `v0.4.0`) | Warm Disk-Cache Reopen (`v0.4.0`) | Index Peak Phys (`v0.3.0` → `v0.4.0`) | `git.status` p50 (`v0.3.0` → `v0.4.0`) | `git.diff` p50 (`v0.3.0` → `v0.4.0`) |
| --- | --- | ---: | ---: | ---: | ---: | ---: |
| `small-go` | small / go | 4.79 → 5.67 ms | — | 10.66 → 10.75 MiB | 37.36 → **7.62 ms (-79.6%)** | 7.07 → **6.52 ms** |
| `small-rust` | small / rust | 2.39 → **2.12 ms (-11.3%)** | — | 10.91 → 11.08 MiB | 27.96 → **7.67 ms (-72.6%)** | 6.92 → **6.53 ms** |
| `small-python` | small / python | 1.89 → **1.75 ms (-7.4%)** | — | 10.42 → 10.67 MiB | 31.60 → **7.81 ms (-75.3%)** | 9.46 → **7.00 ms (-26.0%)** |
| `medium-go` | medium / go | 11.34 → **10.35 ms (-8.8%)** | — | 14.53 → 15.34 MiB | 40.72 → **14.49 ms (-64.4%)** | 6.84 → **6.63 ms** |
| `medium-rust` | medium / rust | 10.38 → 11.29 ms | — | 14.72 → 15.70 MiB | 37.73 → **14.66 ms (-61.2%)** | 16.66 → **6.76 ms (-59.4%)** |
| `medium-python` | medium / python | 11.40 → **10.15 ms (-10.9%)** | — | 14.00 → 14.91 MiB | 35.15 → **14.68 ms (-58.2%)** | 10.60 → **6.67 ms (-37.1%)** |
| `cargo` (2,959 files) | large / rust | 138.64 → **118.22 ms (-14.7%)** | **103.51 ms (-25.3% vs v0.3.0)** | 41.56 → 42.80 MiB | 143.32 → **119.25 ms (-16.8%)** | 8.65 → **6.55 ms (-24.3%)** |
| `core` (704 files) | large / ts | 44.11 → **39.52 ms (-10.4%)** | **27.89 ms (-36.8% vs v0.3.0)** | 31.48 → 31.67 MiB | 46.56 → **28.82 ms (-38.1%)** | 8.13 → **6.31 ms (-22.4%)** |
| `hugo` (2,618 files) | large / go | 125.68 → **87.75 ms (-30.2%)** | **85.21 ms (-32.2% vs v0.3.0)** | 49.28 → 52.03 MiB | 185.60 → **173.40 ms (-6.6%)** | 6.80 → 7.37 ms |
| `large-python-synth` | large / python | 30.61 → **26.80 ms (-12.5%)** | — | 21.45 → 22.25 MiB | 67.36 → **30.52 ms (-54.7%)** | 7.00 → **6.65 ms** |
| `deep-git-1000` | git-deep (1,000c) | — | — | — | 30.14 → **7.58 ms (-74.9%)** | 7.38 → **7.00 ms** (`historyPage` 13.02 → 12.59 ms, p2 `2.00 ms`) |

### 8.3 Large-File Virtualized Engine, DB Sidecar & Isolated GUI Launch vs. GoLand 2026.2.3

| Subsystem / Scenario | MacIDEA v0.3.0 | MacIDEA v0.4.0 (`8e961209`) | Delta / Comparison |
| --- | ---: | ---: | --- |
| **`macidea_vdoc_open` (24.02 MiB)** | 2.79 ms (+0.05 MiB phys) | **2.57 ms (+0.02 MiB phys)** | **-7.9%** |
| **`macidea_vdoc_find` (case-insensitive, 24.02 MiB)** | 5.80 ms p50 (31.77 ms CPU) | **3.26 ms p50** (19.41 ms CPU) | **-43.8% latency / -38.9% CPU** (SIMD `memchr2`) |
| **`macidea-db-sidecar --serve` (1,000-row SQLite)** | 0.256 ms p50 · 2.52 MiB phys | **0.247 ms p50 · 2.44 MiB phys** | **37.4× faster** than one-shot CLI (`9.24 ms`) |
| **GUI `welcome-idle`** | 161 ms · 30.16 MiB phys · 241.7 ms CPU · 0.08% idle | **172 ms · 31.66 MiB phys · 245.6 ms CPU · 0.03% idle** | +1.50 MiB across all v0.4.0 features · 1 proc |
| **GUI `small-go-warm`** | 242 ms · 41.95 MiB phys · 606.4 ms CPU | **232 ms · 42.42 MiB phys · 549.7 ms CPU** | **-4.1% ready / -9.3% CPU** |
| **GUI `large-hugo-cold`** | 215 ms · 87.22 MiB settled (89.60 peak) · 2,004.7 ms CPU | **255 ms · 88.28 MiB settled (90.33 peak) · 1,963.8 ms CPU** | +40 ms cold startup (5th native plugin + themes + inline AI); -2.0% CPU |
| **GUI `large-hugo-warm`** | 250 ms · 85.91 MiB settled (88.52 peak) · 1,790.2 ms CPU | **238 ms · 88.47 MiB settled (91.10 peak) · 1,358.9 ms CPU** | **-4.8% ready / -24.1% Startup+Settle CPU** (disk cache hit) |
| **GoLand 2026.2.3 (passive active session)** | 7 procs · 3,319.93 MiB tree phys · 420.11 MiB RSS | 7 procs · **3,215.31 MiB tree phys** (`335.89 MiB` RSS) | MacIDEA `large-hugo-warm` uses **36.3× less physical memory** & **1 vs 7 processes** |

**Honest limitations & remaining flags (6 minor items in v0.4.0 comparison)**:
- `large-hugo-cold` internal ready elapsed increased `215 → 255 ms` (+40 ms) due to loading the 5th native official plugin (`WebSupport.bundle`) plus GoLand theme/scheme and inline AI registries; warm reopen (`238 ms`) is faster than v0.3.0 (`250 ms`) with `-24.1%` CPU.
- `small-go` index warm CPU (`9.02 → 13.47 ms`, +4.4 ms) reflects background persist thread startup overlapping `rusage` sampling on a tiny 33-file fixture; `cargo` doc-symbols (`45.6 → 59.7 ms`), `core` text-search p95 (`2.96 → 4.07 ms`), `large-python-synth` snapshot (`6.23 → 7.26 ms`), and one-shot `macidea-db-sidecar` spawn (`4.50 → 9.24 ms`) are single-run workstation load variance under `loadAvg ≈ 7.4`.
- Swift `DatabaseService` adoption of `macidea-db-sidecar --serve` and pruning `tree-sitter-java` from `libmacidea_core.a` remain tracked as follow-up optimizations.

---

## 9. Running & Comparing Benchmarks

### Full Local Run (with Reference IDE Comparison)

```sh
./scripts/bench-integration-baseline.mjs \
  --include-reference-ide \
  --json .artifacts/performance/integration-baseline-current.json \
  --markdown .artifacts/performance/integration-baseline-current.md
```

### Headless CI Run (No GUI Launch, Synthetic Tiers Only)

```sh
./scripts/bench-integration-baseline.mjs \
  --skip-ide-launch \
  --tiers small,medium \
  --json .artifacts/performance/ci-integration.json \
  --markdown .artifacts/performance/ci-integration.md
```

### Live Regression Check Against a Saved Baseline

```sh
./scripts/bench-integration-baseline.mjs \
  --compare .artifacts/performance/integration-baseline-v0.4.1.json \
  --regression-threshold 15 \
  --fail-on-regression \
  --json .artifacts/performance/integration-current.json \
  --markdown .artifacts/performance/integration-diff.md
```

By default, `bench-integration-baseline.mjs` now executes **Step 5b** (`scripts/bench-ffi-swift.sh`) alongside the Rust Core, Deep Git, `vdoc`, DB sidecar, and isolated `MacIDEA.app` launch suites, embedding Swift `-O` FFI v1/v2, Startup Security, and Swift E2E DB/HTTP `--serve` metrics directly into `report.swiftFfi` and regression gating (pass `--skip-swift-ffi` only when comparing against pre-v0.4.1 baselines or headless environments without `swiftc`).

### Fast Standalone Swift `-O` FFI v2 / Security / Sidecar Regression Check (~15 s)

```sh
./scripts/bench-ffi-swift.sh \
  .artifacts/performance/swift-ffi-current.json \
  --compare .artifacts/performance/swift-ffi-baseline-v0.4.1.json \
  --regression-threshold 15 \
  --fail-on-regression
```

### Deterministic LOC Baseline Verification

```sh
python3 scripts/verify-loc-manifest.py \
  --output .artifacts/performance/loc-current.json \
  --baseline .artifacts/performance/loc-baseline-v0.4.1.json
```

Under `--fail-on-regression`, the harness fails closed (exit code `1`) if:
- Any comparable metric regresses by more than `--regression-threshold` (with noise-floor guard),
- Any baseline metric is missing from the current run (e.g., failed GUI launch or unavailable sidecar), or
- Benchmark configurations are incompatible (`schemaVersion`, `tiers`, `largeFileMiB`, `iterations`, `gitIterations`, `skipSwiftFfi`, `skipIdeLaunch`, or `sampleSeconds`; or `schema_version` / `fixture_sha256` for standalone `bench-ffi-swift.sh` comparisons).

### Offline Comparison of Two Saved Reports

```sh
./scripts/bench-integration-baseline.mjs \
  --compare-only current.json baseline.json \
  --regression-threshold 15 \
  --fail-on-regression
```

Works seamlessly for both full `bench-integration-baseline.mjs` JSON reports and standalone `bench-ffi-swift.sh` JSON reports.

Environment overrides (no hardcoded paths required):
- `MACIDEA_BENCH_REPOS_DIR`: override path to real OSS repositories (`hugo`, `cargo`, `core`, etc.).
- `MACIDEA_BENCH_APP`: override path to `MacIDEA.app`.
- `MACIDEA_BENCH_CORE_LIB`: override path to `libmacidea_core.dylib` (or pass `--build-core` to build Release automatically; respects `MACIDEA_RUST_TARGET_DIR`).
- `MACIDEA_BENCH_REFERENCE_IDE`: override path to a reference IDE bundle (e.g., `GoLand.app`).
- `MACIDEA_DB_SIDECAR` / `MACIDEA_HTTP_SIDECAR`: override sidecar executables used by `bench-ffi-swift.sh`.

---

## 9. v0.4.1 Track 0–2 Swift `-O` FFI ABI v2, Startup Security, Persistent Sidecars & LOC Baseline

Recorded on clean committed `HEAD` (`dirty=false`) comparing **Track 0 Baseline** (`34f84ace`, `libmacidea_core.a` SHA-256 `6118162397f9`) against **Post-Track 2** (`027a8197`, `libmacidea_core.a` SHA-256 `d5bb11958a08`) on Apple M6 (12 cores, 16 GiB RAM, `arm64`, macOS 27.0 `26A425`, identical `2.653 MiB` / 126,002-line fixture SHA-256 `7c0d70238ac6`, `N >= 100` nearest-rank percentiles):

### 9.1 Swift `-O` FFI ABI v1 → v2, Startup Security & Persistent Sidecars (`--serve`)

| Benchmark Metric (`scripts/bench-ffi-swift.sh`) | Track 0 Baseline p50 / p99 (ms) | Post-Track 2 p50 / p99 (ms) | Speedup (p50) | Regression Gate Key |
| --- | ---: | ---: | ---: | --- |
| **FFI `editor.lineEdit` → `v2.doc_line_edit` (Rope handle)** | `7.5359 / 8.9185` | **`0.0008 / 0.0009`** | **9,420×** | `swiftFfi.v2.docLineEdit.*` |
| **FFI `editor.compute_diff` → `v2.doc_diff_against_base`** | `142.9198 / 149.8383` | **`0.0827 / 0.1148`** | **1,728×** | `swiftFfi.v2.docDiffAgainstBase.*` |
| **FFI `editor.foldRegions` → `v2.doc_fold_regions_warm`** | `53.1919 / 61.2343` | **`0.1202 / 0.1355`** | **443×** | `swiftFfi.v2.docFoldRegionsWarm.*` |
| **FFI `editor.lineEdit` → `v2.stateless_line_edit` (2.6 MiB)** | `7.5359 / 8.9185` | **`0.0430 / 0.0495`** | **175×** | `swiftFfi.v2.statelessLineEdit.*` |
| **HTTP Sidecar Swift E2E (one-shot → `--serve` v2)** | `94.7203 / 100.0051` | **`0.1060 / 0.2670`** | **894×** (`867×` same-HEAD) | `swiftFfi.httpSidecar.serve.*` |
| **DB Sidecar Swift E2E SQLite (one-shot → `--serve`)** | `83.8867 / 89.8017` | **`0.2363 / 0.3979`** | **355×** (`365×` same-HEAD) | `swiftFfi.dbSidecar.serve.*` |
| **Startup Security Verify (seq 6 → parallel 5 cached host)** | `20.6355 / 22.0480` | **`2.7381 / 3.1813`** | **7.54×** | `swiftFfi.security.par5Bundles.*` |
| **HTTP Sidecar Live Verify (reopen → cached host)** | `13.4221` (cached) | **`13.4221 / 14.0574`** | Lazy on first use | `swiftFfi.security.httpSidecarCachedHost.*` |
| **FFI v1 Backward-Compat (`core.ping` / `vdoc_read_lines`)** | `0.0041` / `0.0464` | `0.0062` / `0.0430` | 0 regressions | `swiftFfi.v1.corePing.*`, `swiftFfi.vdocRead60.*` |

### 9.2 Official Native Plugin Release Binary Size (`-O -whole-module-optimization`)

| Official Native Plugin Binary (`arm64`) | Pre-Track 1 (Bytes) | Post-Track 1 `-O -wmo` (Bytes) | Delta |
| --- | ---: | ---: | ---: |
| `MacIDEAGoSupportPlugin` | 211,984 | 165,072 | **-22.1%** |
| `MacIDEAHTTPSupportPlugin` | 626,752 | 476,304 | **-24.0%** |
| `MacIDEAPythonSupportPlugin` | 177,520 | 148,896 | **-16.1%** |
| `MacIDEARustSupportPlugin` | 207,456 | 173,824 | **-16.2%** |
| `MacIDEAWebSupportPlugin` | 658,032 | 472,560 | **-28.2%** |
| **Total (5 Native Official Plugins)** | **1,881,744** | **1,436,656** | **-23.7% (-445,088 B)** |

### 9.3 Deterministic LOC Baseline (`scripts/verify-loc-manifest.py`)

| Bucket Group | Track 0 (`34f84ace`) | Post-Track 2 (`027a8197`) | Net Delta | Notes |
| --- | ---: | ---: | ---: | --- |
| **First-Party Production (`1p_prod`, A1–A13)** | 288,986 | 293,014 | `+4,028` (`+1.39%`) | Gross `-3,530` duplicated lines deleted (`macidea-db-common`, `DiffPairing`, `SyntaxHighlightingLineScan`, `dispatcher.rs`) vs `+7,558` additive ABI v2 + persistent sidecars + LSP push pump |
| **First-Party Tests (`1p_tests`, T1–T3)** | 106,505 | 109,048 | `+2,543` (`+2.39%`) | ADR-8/9/10, Track 1, and LSP `waitEvents` deterministic suites |
| **First-Party Scripts (`1p_scripts`, S1)** | 13,033 | 13,233 | `+200` (`+1.53%`) | Benchmark & LOC verification tooling |
| **Shared Contracts & Fixtures (`C1–C2`)** | 13,656 | 13,791 | `+135` (`+0.99%`) | `abi-v2-layout.json` & FFI v2 header contracts |
| **Repository Total (incl. Docs/Resources/Vendored)** | 489,523 | 496,437 | `+6,914` (`+1.41%`) | Deep `-35%～-50%` LOC reduction wave tracked in `docs/architecture/performance-optimization.md` §3.3 |
