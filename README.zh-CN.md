<div align="center">
  <img src="./macos/Resources/AppIcon.png" width="112" alt="MacIDEA 应用图标">

  <h1>MacIDEA</h1>

  <p><strong>面向 AI Agent 协作的 macOS 原生轻量高性能 IDE（Go / Rust / Python / Web 全栈插件）</strong></p>

  <p>
    <a href="./README.md"><strong>English</strong></a> ·
    <a href="#为什么做-macidea">初衷</a> ·
    <a href="#核心目标">核心目标</a> ·
    <a href="#能力与实测基线">能力与实测</a> ·
    <a href="#演进路线图">路线图</a> ·
    <a href="#下载与安装">下载安装</a> ·
    <a href="#架构概览">架构图</a> ·
    <a href="#源码构建与验证">源码构建</a> ·
    <a href="#起源与致谢">起源与致谢</a>
  </p>

  <p>
    <a href="https://github.com/JimWen/MacIDEA/releases/latest"><img src="https://img.shields.io/github/v/release/JimWen/MacIDEA?style=flat&label=release&logo=github&logoColor=white" alt="最新版本"></a>
    <img src="https://img.shields.io/badge/macOS-13%2B-111827?style=flat&logo=apple&logoColor=white" alt="macOS 13+">
    <img src="https://img.shields.io/badge/架构-Apple%20Silicon%20%7C%20Intel-0f172a?style=flat" alt="Apple Silicon 与 Intel">
    <img src="https://img.shields.io/badge/基础内存-~300--400%20MB-159957?style=flat" alt="基础内存约 300 到 400 MB">
    <a href="./LICENSE"><img src="https://img.shields.io/badge/license-Apache%202.0-2563eb?style=flat" alt="Apache License 2.0"></a>
    <a href="https://github.com/JimWen/MacIDEA/issues"><img src="https://img.shields.io/badge/反馈-仅开放%20Issue-0ea5e9?style=flat&logo=github" alt="通过 Issue 反馈"></a>
  </p>
</div>

## 为什么做 MacIDEA

在 AI 编程与 Agent 协作时代，越来越多代码由 AI 生成与迭代，但开发者每天依然离不开一个真正顺手、可信赖的原生 IDE——用来**快速阅读大仓代码、精准符号跳转、一键运行与断点调试、逐行审查 Git Diff、操作终端与数据库**，同时为 **AI Agent 提供安全可控的本地宿主闭环**（事务级多文件修改与撤销、Git Worktree 隔离、一键检查点回滚、交互式工具审批）。

只为了这些核心闭环，却不得不常驻占用 2 GB 以上内存的重型 JVM IDE 或 Electron 壳子，在现代 Mac 上越来越不划算。**MacIDEA** 的初衷正是打造一款**启动轻快、低内存常驻、纯正 macOS 原生手感（Swift 6 + SwiftUI/AppKit + 原生 `NSTextView`）+ Rust 确定性核心 + 一等公民 AI Agent 工作台**的现代开源 IDE。

## 核心目标

1. **轻量高性能的 macOS 纯原生体验**：
   - 坚持原生 **AppKit / `NSTextView`** 编辑器，内置 **Warm Tab Pool（顶部标签热池）**、视口有界单趟词法高亮、零热路径 O(N²)；应用切入后台自动暂停 60–120Hz 帧率采集降低功耗。
   - **默认零子进程轻量智能模式**（Rust Core 进程内符号/Trigram/折叠/Hover/签名引擎，约 18 MB RSS、0 个 LSP 子进程），需要深度语义分析时一键升级至 **Precision LSP**。
   - 打开常规项目基础内存约 **300–400 MB**，终端、语言服务器、调试器与数据库组件全部按需启停。
2. **原生 AI Agent 协作工作台（`⌘⇧L`）**：
   - 内置对标 **T3 Code** 的右侧可拖拽 AI Agent 模块，默认支持 **Antigravity CLI（`agy acp`，ACP v1 双向 JSON-RPC 2.0 实时权限审批）**，同时支持 **Codex CLI**、**Claude Code CLI** 与 **Direct HTTP Streaming**（含多模态图片附件）。
   - 纯原生 SwiftUI 分块流式 Markdown 渲染（零 `WKWebView`）、模型与推理强度去重选择、Plan 模式提案执行、独立 **Git Worktree 隔离**、通用 Git Tree + 脏缓冲**检查点一键回滚**、内联 Diff 审查 / 单文件 Discard / AI Commit & Push，以及编辑器右键联动。
3. **Go / Rust / Python 一等公民支持 + 模块化插件生态**：
   - 以独立签名的官方原生 Bundle（**`GoSupport.bundle`**、**`RustSupport.bundle`**、**`PythonSupport.bundle`**）交付，围绕 **GoLand / RustRover / PyCharm** 对齐项目环境与 External Libraries 浏览、单趟 + 语义高亮、非阻塞现代补全弹窗、内联重命名（`⇧F6`）、Refactor This（`⌃T`）、行级运行/单测/基准测试 Gutter 及应用与单测断点调试（`dlv` / `lldb-dap` / `debugpy`）。
   - 内置**声明式 JSON 零代码语言插件**（`syntax.json`），无需编译原生代码即可快速扩展新语言高亮与文件类型。
   - **第二梯队规划**：Web 技术栈（**TypeScript / JavaScript / HTML / CSS**）。
4. **完整本地研发闭环**：
   - 焦点安全的双击 Shift / `⌘⇧O` Search Everywhere、带排除项与共享 Undo/Redo 的事务级跨文件替换、Rust 后端流式 Git 历史图谱与双栏 Diff/Blame/Stash/Worktree、Metal 加速原生终端（SwiftTerm）、本地快照历史，以及多数据库 SQL 工作台（`SQLite` / `PostgreSQL` / `MySQL` / `SQL Server` / `MongoDB` / `Redis` / `Nacos`）+ MCP 工具服务。

## 能力与实测基线

### 已交付核心能力

| 能力域 | MacIDEA 已落地核心能力 |
| --- | --- |
| **原生编辑器、Markdown 与大文件** | 原生 `NSTextView` + 内存预算 Warm Tab Pool（全局 16 个视图 / 24 MiB 原始 UTF-8）、三级大文件引擎（标准 / 2–20 MiB 快速原生 / >20 MiB–2 GiB Rust `memmap2`+`ropey`+`memchr` 虚拟化视图）、UTF-16 代理对与 IME 组字安全、单趟词法 + LSP `semanticTokens`、对齐 JetBrains 的 TOML/JSON/JSONC/SQL/INI/HTML 折叠（装订线箭头 + `Ctrl+Shift+-/+` / `⌘⇧-/+`）、`comrak` + `syntect`/`two-face` 可拖拽 Markdown 预览，以及 Web/HTML/JS/TS 智能编辑（受插件门控的 HTML 悬浮浏览器栏与本机实时热重载、Emmet-lite、标签配对重命名、装订线拾色器） |
| **AI Agent 与内联 AI** | 按需模块 `MacIDEAAIAgentModule`（`⌘⇧L`，默认 AI 优先右侧停靠），支持 Antigravity CLI ACP / Codex / Claude Code / Direct HTTP、原生流式 Markdown、Plan 提案、Worktree 隔离、检查点回滚、内联 Diff 审查与 AI Commit；新增内联 `⌘K` 流式编辑、`@file`/`@symbol`/`@git` 上下文芯片、可选 Ghost Text（默认关闭）与本机回环 IDE MCP Server / 外部 MCP 客户端 |
| **官方插件生态（19 个官方包）** | 5 个独立签名原生包（`GoSupport` / `RustSupport` / `PythonSupport` / Postman 级 `HTTPSupport` + `macidea-http-sidecar` / `WebSupport` 支持 TypeScript/JavaScript/Node.js/HTML/CSS）+ 14 个零代码声明式包（13 个拆分后的独立语言语法包 + 简体中文语言包 `dev.macidea.plugin.langpack-zh-hans` 零重启热切换；宿主纯英文默认） |
| **GoLand 级主题、终端与导航布局** | GoLand 解耦 UI Theme 与 Editor Color Scheme（支持 `.icls`/`.theme.json` 导入）、本机 iTerm2 终端对齐、Compact Mode / File Colors / Scratch Files / TODO 工具窗、默认轻量模式 + 按需 Precision LSP、对齐 GoLand 空编辑器 6 项入口与弹窗（`⌘O`/`⇧⌘O`/`⌘E`/``⌃` ``/`⇧ ⇧`/`⌘F12`）、非阻塞补全弹窗、内联重命名（`⇧F6`）、`Refactor This`（`⌃T`）及可拖拽停靠工具窗口 |
| **运行与断点调试** | `.macidea/` 自动识别项目运行配置、main/单测/基准测试行级运行 Gutter、Go/Rust/Python/Node 多语言断点调试（`dlv` / `lldb-dap` / `debugpy` / Node Inspector）及子进程组完整回收 |
| **搜索、Git、终端与数据库** | 分层 `.gitignore` + 零拷贝异步磁盘持久化 Rust `roaring`/Trigram/`nucleo-matcher` 索引、安全事务替换、单进程 `git.status` + `imara-diff`/`similar` Diff 引擎 + 50,000 提交后端流式 Git 历史过滤与分支图、SwiftTerm 原生终端与同步焦点交接、多数据库工作台（原生 AppKit 复用式 `NSTableView` 数据表格 + `sqlparser` AST 只读强校验）+ `macidea-db-mcp` |

### 实测性能基线

> 桌面端对照数据来自 Apple Silicon macOS 实机与 GoLand / RustRover / PyCharm 的同场景对比；详细口径与持续优化方案见 [goland-parity-implementation.md](./docs/architecture/goland-parity-implementation.md) 与 [performance-optimization.md](./docs/architecture/performance-optimization.md)。

| 指标 | 实测场景 | MacIDEA 实测 | 参照对比 |
| --- | --- | --- | --- |
| **轻量 Rust Core 模式** | 进程内符号/悬浮/折叠/补全 | **18.36 MB RSS · 0 个 LSP 子进程**（定义 1.09 ms · Hover 0.96 ms · 折叠 0.59 ms · 补全 2.16 ms） | 默认零外部服务 |
| **常规项目基础内存** | 打开普通项目常驻 RSS | 约 **300–400 MB** | 重型 IDE 通常 1.5–2+ GB |
| **大仓主进程内存** | Hugo（2,619 文件 + Git 日志，120s 中位数） | **349.9 MiB** | GoLand 主进程 1,815.8 MiB（约 1/5） |
| **Git 日志热打开** | Hugo（1,037 commits，`⌘9`） | **773–807 ms** | GoLand 1,867–2,100 ms（**快 2.3×–2.6×**） |
| **Search Everywhere（Core）** | Release Core 热查中位数（×5） | Hugo **11.1 ms** · Cargo **9.6 ms** · Django **111.3 ms** · Vue **2.6 ms** | Trigram + 多语言符号索引 |
| **三语言 Run 首次输出** | 最小程序（`21 × 2` → `42`） | Go **665 ms** · Rust **501 ms** · Python **58 ms** | 原生直启 |
| **SQLite 查询延迟** | `macidea-db-sidecar` 表达式聚合查询 | **22–35 ms** | GoLand SQLite JDBC 85–500 ms |

## 演进路线图

- [x] **v0.1.0 首个公开版**：原生 macOS 工作台、Warm Tab Pool、默认轻量智能 + 按需 Precision LSP、Go / Rust / Python 独立原生插件包、T3 Code 风格 AI Agent 侧边栏、Git / 终端 / 数据库工作台，以及 macOS GitHub CI + 双架构 Tag 自动 Release 流水线。
- [x] **v0.2.0 — 原生性能、HTTP Client、百兆大文件与插件化多语言**：新增 Postman 级 Rust `HTTPSupport.bundle` 插件、13 个拆分独立声明式语法包、`comrak`+`syntect` 可拖拽 Markdown 预览与 JSON/JSONL/YAML/XML/TOML 离线引擎、GoLand 空编辑器 6 项快捷键/弹窗（`⌘O`/`⇧⌘O`/`⌘E`/``⌃` ``/`⇧ ⇧`/`⌘F12`）与 6 区可拖拽停靠工具窗、三级 `memmap2`+`ropey` 大文件虚拟化引擎（20 MiB–2 GiB）、纯英文宿主 + 零代码简体中文语言包（`dev.macidea.plugin.langpack-zh-hans`）、带发布时间的独立关于 MacIDEA 窗口、`sqlparser` AST 与数据库只读安全加固、Git 智能历史刷新与批量暂存以及 `macidea-db-sidecar --serve` 常驻连接池模式。
- [x] **v0.3.0 — 大工程内存即时回收与点击打开提速**：关闭标签即时释放编辑器 TextKit 1 与 Markdown `WKWebView`、全链路驱逐 Git/Blame/诊断/符号/Undo 逐文件缓存、Rust 搜索索引 LRU 上限与 LSP 关窗立即取消、YAML 单趟词法与多语言状态属性段合并、项目树扁平化 `LazyVStack` 虚拟滚动、后台增量文件监听及单跳文件加载。
- [x] **v0.4.0 — GoLand 主题、iTerm2 与右侧停靠、成熟组件替换、Web 全栈插件与内联 AI**：GoLand 解耦 UI 主题与编辑器配色方案（支持 `.icls`/`.theme.json` 导入）、本机 iTerm2 终端对齐与 AI 优先右侧停靠布局、Compact Mode / File Colors / Scratch Files / TODO 工具窗、`imara-diff`+`similar` Diff 引擎与 AppKit 原生复用式 `NSTableView` 数据表格、分层 `.gitignore` + 零拷贝异步磁盘持久化搜索索引、单进程 `git.status`、SIMD `memchr2` 虚拟大文件查找、独立签名 `WebSupport.bundle`（19/19 官方插件）、受插件门控的 HTML 悬浮浏览器栏与实时热重载预览 + Web/JS/TS 智能编辑、JetBrains 风格 TOML/JSON/SQL/INI/HTML 折叠（`Ctrl+Shift+-/+`）、内联 `⌘K` 流式编辑 + `@symbol`/`@git` 上下文芯片 + 可选 Ghost Text + 回环 IDE MCP Server，以及可重复集成与 CPU/内存/磁盘对照回归基准（[integration-benchmark-baseline.md](./docs/performance/integration-benchmark-baseline.md)）。
- [x] **v0.4.1 — GoLand 设置对齐、单文件体验统一与 Track 0–2 底层极速突破**：GoLand 风格默认折叠设置树（外观与行为、编辑器常规/代码编辑/字体/配色/代码样式/文件编码与保存归一化）、右键单文件 Markdown/HTML/SVG 分栏预览与窗口标签统一、HTML 悬浮浏览器栏打磨、大 JSON 折叠提速、官方插件 Release `-O -wmo`（体积 `-23.7%`）与并行实时验签（`7.5×`）、数据库常驻 `--serve`（`355×`）与 HTTP 常驻 `--serve` v2 + 零 TOCTOU PID 验签（`894×`）、增量二进制 FFI ABI v2 与版本化 Rope 句柄（`175×–9,420×`）、背压 `lsp.waitEvents` 推送泵，以及接入 `bench-integration-baseline.mjs` 的 Swift `-O` FFI/Sidecar 回归基线。
- [x] **v0.5.0 — 多大型项目内存治理、极速文件打开与 GoLand 风格 Markdown 宽/窄预览**：新增对齐 GoLand 的 Markdown 预览宽版（默认）/窄版一键切换且切换零重绘，大幅加速大仓文件打开、预览模式切换与极端长行文档渲染，引入多项目后台预览休眠、闲置模块/暖标签回收与压缩搜索索引快照，显著压低多开大型仓库时的稳态与混合负载内存，并全面加固语言服务、终端与后台工具的回收稳定性。
- [ ] **后续规划 · 标签切换广播解耦与深度减重**：解耦当前文档切换与工作台级视图刷新、裁剪主二进制中未使用的语法转储，并持续推进代码库模块化减重。
- [ ] **明确不做**：Windows 端构建、内置 JDK / JDTLS / Maven / Spring / MyBatis 框架集成，以及将原生 `NSTextView` 替换为 Monaco/Electron。

## 下载与安装

- **GitHub Releases（macOS 13+）**：前往 [GitHub Releases](https://github.com/JimWen/MacIDEA/releases/latest) 下载 Apple Silicon（`MacIDEA-<version>-arm64.dmg`）或 Intel（`MacIDEA-<version>-x86_64.dmg`）安装包。
- **Homebrew Cask 安装**：

```bash
brew tap jimwen/macidea https://github.com/JimWen/MacIDEA.git
brew install --cask jimwen/macidea/macidea
brew upgrade --cask macidea
```

### 如果 macOS 提示“无法打开 MacIDEA.app”

早期公开版本使用临时签名（ad-hoc signing），尚未经过 Apple 公证。确认来自 [GitHub Releases](https://github.com/JimWen/MacIDEA/releases/latest) 后，可任选以下方式打开：

1. 在“应用程序”中按住 Control 键点按 `MacIDEA.app`，选择“打开”。
2. 若仍被拦截，可在终端执行（仅对可信来源使用）：

```bash
xattr -dr com.apple.quarantine /Applications/MacIDEA.app
```

## 架构概览

```mermaid
flowchart TB
    subgraph UI["macOS 原生工作台层 (SwiftUI / AppKit)"]
        Editor["原生 NSTextView + VirtualizedCodeView · Warm Pool · 单趟词法高亮 · 折叠"]
        Panels["可拖拽停靠工具窗 · Project · Structure · Search · Git/Diff · Run/Debug · SwiftTerm · Go/Cargo · HTTP · Database"]
        AgentUI["右侧 AI Agent 工作台 · 原生流式 Markdown · Plan · Worktree · Diff 审查"]
    end

    subgraph Kernel["Swift 6 模块化应用内核"]
        AppModel["AppModel + Services + WorkspaceTextEditCoordinator (租约/新鲜度/共享 Undo)"]
        Modules["按需模块 · Workspace · LanguageIntelligence · Execution · Debug · Git · Search · LocalHistory · Terminal · Database · AIAgent · AIAssistance"]
        Plugins["官方插件 (18) · 4 个原生 Bundle (Go / Rust / Python / HTTP) + 14 个声明式包 (13 语言语法 + 简体中文语言包)"]
    end

    subgraph Platform["macOS 平台适配层 (Platform/MacOS)"]
        Adapters["MacServiceContainer · ManagedProcessRegistry · 工具链自动发现 · 0o600 原子密钥存储"]
    end

    subgraph Rust["Rust 确定性核心与独立 Helper"]
        Core["macidea-core (静态库 · JSON + 句柄 C ABI) · 轻量 LSP · memmap2/ropey · 结构化数据 · comrak+syntect · Roaring/Nucleo 搜索 · Git 图谱"]
        Helpers["独立子进程 · macidea-git-host · macidea-db-sidecar · macidea-db-mcp · macidea-http-sidecar"]
    end

    UI --> AppModel
    AppModel --> Modules
    Modules --> Plugins
    AppModel --> Adapters
    Adapters -->|"JSON C ABI"| Core
    Adapters -->|"JSON-RPC / stdio / TCP"| Helpers
```

完整架构、插件、性能与契约文档见 [文档导航](./docs/README.md)。

## 源码构建与验证

环境要求：macOS 13+、Swift 6.2+（Xcode 或 Command Line Tools）、Rust stable 工具链（`aarch64-apple-darwin` / `x86_64-apple-darwin`）与 Node.js 20+（校验脚本）。

```bash
# 本地开发预览（自动编译 Rust Core 并启动 MacIDEA）
./scripts/preview.sh

# 构建 Release 应用包（arm64 / x86_64 / universal）
MACIDEA_ARCH=arm64 ./scripts/package-app.sh
open dist/MacIDEA-arm64.app

# 运行核心验证门禁
./scripts/test-macos.sh
./scripts/verify-core.sh
./scripts/verify-service-boundaries.sh
./scripts/verify-module-boundaries.sh
./scripts/verify-shared-contracts.sh
./scripts/verify-localization-usage.sh
./scripts/verify-official-plugins.sh
./scripts/verify-rust-core.sh
```

## 反馈与协作方式

欢迎通过 **[GitHub Issues](https://github.com/JimWen/MacIDEA/issues)** 提交 Bug 报告与功能建议。本项目当前处于快速迭代期，**暂不接受外部 Pull Request**，详见 [CONTRIBUTING.md](./CONTRIBUTING.md)。

## 起源与致谢

MacIDEA 是一款独立演进的开源项目，最初基于 **[Lithe-IDEA](https://github.com/1lck/Lithe-IDEA)**（Apache License 2.0）衍生开发。诚挚感谢原作者 [@1lck](https://github.com/1lck) 以及所有上游社区贡献者在 Swift + Rust macOS IDE 底座上奠定的扎实基础。

同时感谢以下优秀开源项目：
- [DBX](https://github.com/t8y2/dbx)（Apache License 2.0，数据库模块参考、连接导出格式兼容及数据库品牌图标来源）
- [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm)（MIT License）
- [Sparkle](https://github.com/sparkle-project/Sparkle)（MIT License）
- [JetBrains IntelliJ Platform Icons](https://github.com/JetBrains/intellij-community)（Apache License 2.0）
- [Tree-sitter](https://tree-sitter.github.io/tree-sitter/)（MIT License）

完整溯源与第三方许可声明见 [NOTICE](./NOTICE)。

## 开源协议

MacIDEA 采用 [Apache License 2.0](./LICENSE) 开源许可。

*免责声明：MacIDEA 是独立开源项目，与 Apple Inc. 及 JetBrains s.r.o. 均无任何隶属、赞助或背书关系。*
