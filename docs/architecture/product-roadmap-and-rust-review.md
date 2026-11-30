# MacIDEA 功能演进规划、成熟 Rust 组件化与性能/稳定性执行记录

> **文档状态**：Waves 1–7 已全部落地并完成全量门禁与 Codex CLI 复审闭环（2026-12-01，`main`）
> **核心定位**：轻量、高性能、原生 macOS（AppKit / `NSTextView` + Rust Core）开源 IDE，融合 GoLand/JetBrains 工程体验与原生 AI Agent 协作，**拒绝 Electron/Monaco 臃肿栈与无关生态包袱**。
> **显式暂缓边界**：按用户决策，**Cursor/Zed AI 扩展能力（`⌘K` 内联流式编辑、`@symbol/@git` 上下文芯片、Ghost Text/NES、MCP Client）本轮显式暂缓实现**。

---

## 1. 总览与整体改造进度（Waves 1–7 验收闭环）

本次改造覆盖 Rust Core、DB Sidecar/MCP、HTTP Client 插件、Swift/AppKit 编辑器与工作台、插件宿主、Markdown/结构化文件、大文件虚拟化引擎、GoLand 快捷键/弹窗、插件化国际化架构，以及 Wave 7 Git/Diff/输出流/DB Sidecar 热路径深度优化；经多轮 **Codex CLI（`codex-auto-review`）独立审查闭环（Waves 1–6：18/18 项；Wave 7：3 轮共 9/9 项，1 P1 + 8 P2）**，最终实测验收基线：**Rust 5-crate 计时测试 600/600（100%）、macOS Swift 计时测试 1,772/1,773（211 suites，唯一既有失败为 macOS 27.0 beta `hdiutil` >10s 超时）、12/12 静态/边界/合约/本地化/插件门禁全绿、官方插件 18/18（4 原生 Bundle + 14 声明式包）全通过**。

| 优先级 | 批次 / 主题 | 核心目标与落地范围 | 状态（2026-12-01） |
| --- | --- | --- | --- |
| **P0** | **Wave 1 · 安全与崩溃红线修复** | FFI `catch_unwind` 全覆盖、`sqlparser` AST 只读/危险 SQL 校验 + SQLite/MySQL 连接池外键恢复防毒化、`macidea-db-mcp` 写 stdin 前置超时与进程组回收、`MacURLSessionTransport` 取消安全、`SearchFeatureModel` 新鲜度校验与路径去重、`MacRawProcessSession` 并发锁与异步终止期间注册表保活、`posix_spawn` 信号掩码重置 | **Done & Verified** |
| **P0/P1** | **Wave 1 · 大文件与编辑器 Phase 0 止血** | 开启 `allowsNonContiguousLayout`、移除全量 `ensureLayout` 改局部排字、`updateNSView` O(1) `bufferRevision` 跳过全量对比、`applyLineIndexEdit` O(1) 增量 `softWrapMetrics`、`drawFoldIndicators` 可见区二分 + `hiddenLines` 缓存、Blame 按钮复用、`JavaInitialImportFold` `.java` 守卫、`MacDocumentObservation` 元数据前置比对 | **Done & Verified** |
| **P1** | **Wave 2 · 成熟 Rust 核心库升级与热路径重构** | 接入 **`sqlparser`、`memchr`、`rustc-hash`、`roaring`、`rayon`、`nucleo-matcher`、`syntect`+`two-face`、`jsonc-parser`、`saphyr-parser`、`roxmltree`、`toml_edit`、`memmap2`、`ropey`**；新增纯 Rust 离线结构化引擎 `editor/structured_data.rs`；LSP 维护线程改 `Condvar` 事件驱动；`macidea-git-host` 改 `libc::poll` 替代 10ms 轮询 | **Done & Verified** |
| **P1/P2** | **Wave 3 · Markdown 美化 + JSON/YAML/XML/TOML 增强** | Markdown 接入 `comrak`（CJK 强调 + 任务列表 + `sourcepos`）+ `syntect`/`two-face` 语义高亮、增量块级 DOM diff + Mermaid SVG 缓存 + Markmap 替换实例销毁、可拖拽分栏与精确同步、AI Agent 原生 Markdown 缓存优化；JSON/JSONC/JSONL/YAML/XML/TOML 单遍词法、对象/数组/块折叠与语义摘要、GoLand 折叠/选区/配对跳转快捷键、`⌘⌥L` 离线格式化、XML 自动闭合 `</tag>`、右键结构化子菜单（路径复制/美化/压缩/排序/格式转换输出目标扩展名新文件） | **Done & Verified** |
| **P2** | **Wave 4 · GoLand `1.png` 快捷弹窗 + 大文件 Phase 1–2 引擎** | 空编辑器 6 项 GoLand 入口与快捷键全面对齐（`⌘O` / `⇧⌘O` / `⌘E` / ``⌃` `` / `⇧ ⇧` / 拖拽打开 + `⌘F12` File Structure）；`EditorDocumentTier` 三级模式（标准 / 2–20 MiB 快速原生 / >20 MiB–2 GiB 虚拟化）+ 动态变大/变小重分类 + 磁盘换 inode 重开句柄；内存预算 Warm Pool（16 标签 / 128 MiB）；Rust `memmap2`+`ropey`+`memchr` 句柄 C ABI（含 Unicode 忽略大小写流式查找）+ AppKit 异步分页 `VirtualizedCodeView`（零绘制线程 FFI） | **Done & Verified** |
| **P2** | **Wave 5 · 默认英文 + 插件化语言包（i18n）** | 宿主仅打包 `en.lproj`（`CFBundleLocalizations = ["en"]`，彻底根除中文 macOS 混合语言泄漏）；简体中文迁出为官方零代码声明式语言包 `dev.macidea.plugin.langpack-zh-hans`（2,396 条，侧表解码不破坏冻结 v1 `PluginManifest` ABI）；统一 `MacIDEALocalizationRuntime` / `L10n` / `MacIDEALocalizationBundle` 零重启热切换；支持任意第三方语言包 locale 持久化；新增 `scripts/verify-localization-usage.sh` 门禁 | **Done & Verified** |
| **P2** | **Wave 7 · Git/Diff/输出流/DB Sidecar 热路径优化与原版图标保留** | 保留原版 v0.1.0 应用图标（`AppIcon.icns` / `AppIcon.png`）；Git 智能刷新（工作区普通保存跳过 5,000 条 Git Log 重载，提交/切分支/fetch/push 精确刷新）+ 多文件单次 `--pathspec-from-file` 批量 stage/unstage；Rust/Swift 三处 Diff 行配对改全行精确计数 Bigram 预计算 + 缓存矩阵消除 O(R·C·L²)；`OutputTextView` ANSI 增量流式追加（含行尾样式继承守卫）+ 批次 `fileExists` 记忆化；跨窗口硬件 SHA-256 缩放壁纸缓存；`macidea-db-sidecar` 直接 SQL 单连接池 + SSH 端口预绑定校验与 TCP 就绪探测 + `--serve` 常驻 NDJSON 连接池模式（单请求超时/立即取消/有界 64 队列/会话隔离/SQLite `(dev, ino)` 失效） | **Done & Verified** |
| **P2/P3** | **Cursor / Zed AI 扩展能力（`⌘K`、`@` 芯片、Ghost Text、MCP Client）** | 编辑器内联 AI 流式 Diff 编辑、上下文芯片、幽灵补全、MCP Client | **Deferred（按用户要求本轮暂缓）** |

> 注：**Part 1**（DBX 致谢、Project 右键与文件级 Git/Blame、顶栏菜单、底部/右侧可拖拽停靠工具窗口）与 **Part 2**（插件宿主通用化、13 个独立声明式语言包拆分、Postman 级 Rust `HTTPSupport.bundle` + `macidea-http-sidecar` 插件）均已先期落地并通过全部验证。

---

## 2. 竞品横向对标（Cursor / Zed / OpenIDEA / GoLand）

| 维度 | Cursor | Zed | OpenIDEA (`l0ng-ai/openidea`) | MacIDEA 现状与补齐策略 |
| --- | --- | --- | --- | --- |
| **技术栈与开销** | Electron + VS Code（高内存） | 全 Rust + GPUI（极速、120fps） | Rust + Tauri v2（~170MB 内存） | **原生 AppKit + Rust Core**；优势是原生 macOS 质感与低静态占用，需通过大文件虚拟化与热路径 Rust 化追平 Zed 流畅度 |
| **AI 编程协作** | Tab 自动补全（NES）、`⌘K` 内联编辑、Composer/Agent、`@` 丰富上下文、语义索引、MCP | Inline Assist、Agent Panel、ACP、Edit Prediction | 侧栏 AI 集成、内置工具链 | MacIDEA 已有原生右侧 AI Agent（ACP/Codex/Claude/Direct HTTP/Plan/Worktree/Checkpoint）；**高优补齐**：`⌘K` 内联流式编辑（复用 `WorkspaceTextEditCoordinator` 事务与共享 Undo）、`@symbol/@git/@problems/@terminal` 上下文芯片、MCP Client、可选 Ghost Text/NES |
| **编辑器核心能力** | 多光标、Minimap、折叠、丰富扩展 | Rope + Tree-sitter + 多光标 + 巨文件流畅 | 轻量原生/Web 混合编辑 | **高优补齐**：大文件分级与虚拟化引擎、完整代码折叠快捷键与语义摘要、多光标编辑、可选 Minimap、超长单行防护 |
| **工程与语言深度** | 依赖 LSP 插件生态 | Tree-sitter + LSP + 协作 | 内置 Git/Terminal/DB/HTTP/Debug | MacIDEA 已有 Go/Rust/Python 原生插件 + Git Graph + DB Sidecar + DAP +（正在落地的）HTTP Client；**高优补齐**：Call/Type Hierarchy、Bookmarks、Recent Files (`⌘E`)、File Structure 弹窗 (`⌘F12`)、结构化文件增强 |
| **扩展生态** | VSIX 庞大生态 | WASM + 声明式语言扩展 | 轻插件 | 通过 Part 2 插件宿主通用化（`MacIDEAPluginUIContracts` + `sidecar.v1`/`storage.v1`/`secrets.v1` + 声明式语言/国际化包）沉淀标准扩展能力 |

---

## 3. 代码 Review：缺陷清单与成熟 Rust 组件升级方案

### 3.1 P0 必改缺陷（安全 / 崩溃 / 挂起 / 数据一致性）

| # | 位置 | 问题描述 | 修复方案 |
| --- | --- | --- | --- |
| **1** | `rust/macidea-core/src/runtime/ffi.rs:163-168` | `macidea_core_git_askpass` 缺少 `std::panic::catch_unwind`，若 panic 跨 `extern "C"` 边界触发未定义行为（UB） | 包裹 `catch_unwind`，失败返回结构化错误码 |
| **2** | `rust/macidea-db-sidecar/src/main.rs:335-343, 2915-2986, 3322-3332` & `rust/macidea-db-mcp/src/main.rs:128, 387-491, 541` | 3 份手写 SQL 词法器可被注释/`$$`/多语句绕过；`query` 未在数据库层强制只读事务；`restore_sql_bytes` 在事务外 `DROP DATABASE`；MCP 进程 `wait_with_output()` 无超时上限 | 引入成熟 crate **`sqlparser`** 做权威 AST 校验；只读查询强制 DB `READ ONLY` 事务；备份恢复事务化；MCP 子进程增加有界超时与输出上限 |
| **3** | `macos/Sources/MacIDEA/.../MacURLSessionTransport.swift:120-160` | `MacPlainHTTPConnection` 在任务预取消时可能泄漏 `CheckedContinuation` 导致永久挂起；240 行手写 O(N·M) HTTP/1.1 解析器 + 逐字节 `URLSession.bytes` 循环 | HTTP 能力统一下沉 Rust **`reqwest`** 或改用 `URLSessionDataDelegate` + 取消安全状态机 |
| **4** | `macos/Sources/MacIDEASearchModule/.../SearchFeatureModel.swift:307-315` & `AppModel+SearchModule.swift:273` | 批量替换 Apply 跳过 `sourceText` 新鲜度校验；重复标准化路径调用 `Dictionary(uniqueKeysWithValues:)` 可直接崩溃 | 恢复新鲜度校验，改用 `Dictionary(..., uniquingKeysWith:)` 确定性合并 |
| **5** | `MacRawProcessSession.swift:5-105` & `MacManagedProcess.swift:271` | `@unchecked Sendable` 未加锁并发读写；`posix_spawn` 缺少 `POSIX_SPAWN_SETSIGMASK`/`POSIX_SPAWN_SETSIGDEF` | 加锁或迁移 actor 隔离；补齐信号掩码重置，避免子进程继承宿主信号屏蔽 |

### 3.2 P1 成熟 Rust 库替换与热路径重构清单

| 领域 | 当前手写实现与瓶颈 | 推荐成熟 Rust Crate（许可） | 核心收益 |
| --- | --- | --- | --- |
| **FFI 传输层** | 单次 `file.read`/LSP 同步经 JSON 转义 + `CString` + Swift `String` + `Data` + `JSONDecoder` 产生 **8–11 次全量拷贝**（`RustCoreBridge.swift:3469-3493`, `ffi.rs:113`） | 长度前缀字节缓冲区 C ABI + `serde_json::value::RawValue` + Swift `Data(bytesNoCopy:)` | 大响应内存峰值与延迟降低 70%–85% |
| **工作区遍历、搜索与模糊匹配** | 4 处串行递归遍历未遵循 `.gitignore`；`files.rs:170` 在 `snapshot()` 清空索引；Trigram 索引使用 SipHash + 全量 `Vec`（`search_index.rs`） | **`ignore`** + **`globset`** + **`rayon`** + **`grep-searcher`** + **`memchr`** + **`rustc-hash`** + **`roaring`** + **`nucleo-matcher`**（MIT/Apache-2.0，ripgrep/Helix 同款） | 遵循 `.gitignore`、多核 SIMD 检索提速 10×–30×、Search Everywhere 模糊匹配更准更快 |
| **语法解析与符号提取** | 5 套手写词法/正则符号提取器（Go raw-string 在 `symbols.rs:163` 有 bug），而 `tree-sitter = "0.25"` 已链接却仅服务于已剔除的旧 Java 模块（**4,150 行旧 Java/JDTLS 代码仍在编译！**） | 清理旧 Java 死代码；接入 **`tree-sitter-{go,rust,python,typescript,json,yaml,toml-ng,xml}`** | 统一精准符号、折叠、结构大纲与智能选区，消除手写解析 bug |
| **Diff 计算与行配对** | 3 处 O(R·C·L²) 行相似度配对（`git/mod.rs:6128`, `DiffPairing.swift:22`, `LocalHistoryDiffModels.swift:30`）；`DiffSplitPaneView.swift:162` 使用全量 eager `VStack` | Rust **`imara-diff`**（Histogram/Myers，gitoxide 同款）+ **`similar`** + SwiftUI `LazyVStack`/虚拟化渲染 | 消除大 Diff 卡顿与 3 份重复逻辑 |
| **Git 只读查询与监听** | 高频状态/blame/commit 读取全走子进程；`macidea-git-host/src/lib.rs:141` 10ms 睡眠轮询；`MacDirectoryWatcher.swift:141` 普通保存触发全量 Git 刷新 | 只读路径逐步引入 **`gix` (`gitoxide`)**；轮询改 `libc::poll`/`Condvar`；拆分 `gitMetadataDirty` 与普通文件保存事件 | 显著降低进程派生风暴与保存抖动 |
| **LSP 运行时** | 每个 LSP 会话起 2 条 10ms 轮询线程（空闲 600 wakeups/s）；每次 hover/同步深拷贝 `state.client` 全部打开文档（`engine.rs:1031-3358`）；`identifier_at` 全文件扫描（`lightweight/symbols.rs:1401`） | `Condvar` 事件驱动 + `bytes::BytesMut` + 原地 `&mut` 增量同步 + 行局部 `identifier_at` | 空闲 CPU 趋近 0%，大文件 LSP 响应消除卡顿 |
| **DB Sidecar** | 每次查询冷启动子进程 + 双连接池（`DirectPool`+`AnyPool`）+ 180ms 盲睡等待 SSH 隧道（`main.rs:321, 1765`） | 常驻 NDJSON 守护进程 + 连接复用 + TCP 就绪探测 + `sqlparser` | 连续 SQL 查询延迟从 ~250ms 降至 `<10ms` |
| **构建配置** | `rust/Cargo.toml:9` 全局 `opt-level = "s"` 抑制搜索/Diff/词法循环向量化；`macidea-db-mcp/Cargo.toml:9` 存在未用 `serde` | 热点 crate（`macidea-core` 搜索/diff/lexer）启用 `opt-level = 3` 或按模块调优 | 免费获得 SIMD 吞吐提升 |

---

## 4. Markdown 渲染美化与 JSON/YAML/XML/TOML 增强方案

### 4.1 Markdown 编辑器预览 & AI Agent 原生 Markdown 升级

**现状诊断（代码实证）**：
1. **Markdown 预览**（`rust/macidea-core/src/project/markdown.rs` + `macos/Resources/MarkdownPreview/`）：
   - 底层已使用成熟 Rust crate **`comrak = "0.54.0"` + `ammonia = "4.1.4"`**（选型正确，无需更换）。
   - **难看与体验差的根因**：
     - `preview.css:213-222` 在暗色主题下硬编码亮色 `.hljs-*` 颜色，导致代码块对比度崩坏；
     - 内置 `highlight.min.js` 为 2022 年旧版 v11.5.1（仅 32 种语言），且缺代码块语言头与一键 Copy 按钮；
     - `render.tasklist_classes = false` 导致任务列表同时渲染圆点 `•` 与禁用复选框；
     - `cjk_friendly_emphasis = false` 导致中文粗体/斜体边界解析异常；
     - 每次按键通过 `content.innerHTML` 整页重建 DOM，导致 Mermaid 图表与 KaTeX 公式频繁闪烁；
     - `EditorAreaView.swift:1288` 使用硬写 `HStack` 而非可拖拽 `SourcePreviewSplitView`；滚动同步用像素比例而非 `data-sourcepos`；未读取 `AppColorTheme` 与 `JetBrainsMono` 字体。
2. **AI Agent 侧栏原生 Markdown**（`Views/AIAgent/AIAgentMarkdownView.swift`）：
   - 流式输出忽略 `isClosed` 状态，每个 token 均冲刷 `AIAgentCodeHighlightCache`（128 槽 `NSCache`）；
   - 缺少 GFM Callout 卡片（`[!NOTE]`/`[!WARNING]`）、嵌套列表/引用与 `diff` 高亮；行内代码与链接同色；标题层级与行距偏挤。

**升级方案**：
- **Rust 端（零 JS 依赖代码高亮）**：
  - `comrak` 开启 `extension.cjk_friendly_emphasis = true`、`extension.tasklist_classes = true`、`extension.superscript`、`extension.subscript`、`parse.smart = true`、`render.sourcepos = true`；
  - 集成 **`syntect` (`default-fancy`) + `two-face`**（bat/delta 同款完整语法集，涵盖 Go/Rust/Python/TS/YAML/TOML/SQL/Diff/Dockerfile），实现 `comrak::adapters::SyntaxHighlighterAdapter` 输出语义化 CSS class（彻底移除过时的 `highlight.min.js`），并给代码块包裹语言标签 + 一键复制按钮。
- **WebView 预览层**：
  - 注入来自 `AppColorTheme` + `JetBrainsMono` 的完整亮/暗 CSS 变量；
  - 块级 DOM diff 更新 + Mermaid SVG 内容哈希缓存（编辑无关段落零闪烁）；
  - 基于 `data-sourcepos` 的双向精确行号滚动同步；
  - 切换为可拖拽 `SourcePreviewSplitView`（复用 `MacIDEASplitPaneView`）。
- **AI Agent 原生视图**：
  - 仅在 `isClosed == true` 时写入代码高亮缓存并记忆已提交前缀块；
  - 增强排版比例、GFM Callout 卡片、可折叠长代码块、`JetBrainsMono` 字体与可点击 `file:line` 跳转链接。

### 4.2 JSON / YAML / XML / TOML 展现、折叠与 GoLand 级操作对齐

**现状痛点（代码实证）**：
- **词法缺陷**：`JSONSyntaxHighlightingAdapter` 使用 4 遍正则（字符串内 `"k":` 误高亮）；`YAMLSyntaxHighlightingAdapter` 每行 7 遍正则（数字键/k8s 键/Unicode 键与 `- |` 块标量异常）；`TOMLSyntaxHighlightingAdapter` 跳过多行数组内所有行并错染 `[...]`；`format-mappings.json` 遗漏 `.jsonc`/`.json5`/`.jsonl`/`.svg`/`.plist`/`.xsd`/`.pom`。
- **折叠严重缺失**：`fold_regions.rs:162-175` 中 YAML/XML/TOML/JSON5 折叠为 **0**；JSON 仅折叠 `{}`，**数组 `[]` 无法折叠**；全局无折叠快捷键；折叠占位符硬编码 `"..."`（无 `{ 6 keys }` / `[ 18 items ]` 摘要）。
- **操作与导航缺失**：`⌘⌥L` 对 JSON/XML/TOML 及轻量模式 YAML 无效；无内置语法诊断；Structure (`⌘7`) 与面包屑为空；缺 XML 自动闭合标签 `</tag>`、匹配标签/括号跳转、Copy JSONPath/YAML Path/XPath/TOML Key、压缩/美化、按 Key 排序、格式互转。

**升级方案（成熟 Rust 解析器驱动）**：
- **Rust Core 新增 `structured_data` 模块**（纯 Rust，离线零 LSP、毫秒级响应）：
  - JSON/JSONC：**`jsonc-parser`** + **`serde_json`**（可选 `jsonschema` 做 Schema 校验）
  - YAML：**`saphyr-parser`**（`yaml-rust2` 继任，带精确行列 span）
  - XML：**`roxmltree`** + **`quick-xml`**
  - TOML：**`toml_edit`**（保留注释与顺序的无损编辑/格式化）或 **`taplo`**
- **统一提供的 IDE 能力**：
  1. **完整折叠与摘要**：支持 JSON `{}`/`[]`、YAML 映射/序列/多行块标量、XML 嵌套标签/CDATA/注释、TOML `[table]`/`[[array]]`/多行数组，折叠占位符显示 `{ 6 keys }` / `[ 18 items ]` / `<div ... 12 lines>`。
  2. **对齐 GoLand 折叠与结构快捷键**：
     - `⌘-` / `⌘+`：折叠 / 展开当前块
     - `⌘⇧-` / `⌘⇧+`：折叠 / 展开全部
     - `⌘⌥-` / `⌘⌥+`：递归折叠 / 递归展开
     - `⌘.`：折叠当前选区
     - `⌥↑` / `⌥↓`：按 AST 节点扩展 / 收缩选区（Extend/Shrink Selection）
     - `⌃⇧M`：跳转到匹配括号 / XML 匹配标签
     - `⌘⌥L`：内置离线格式化（无需 LSP）
     - `⌘F12`：File Structure 快捷弹窗 + 面包屑层级路径
  3. **高频结构化右键/命令动作**：
     - `Copy JSONPath / YAML Path / XPath / TOML Key`（如 `$.server.routes[2].timeout`）
     - `Prettify / Minify JSON`、`Sort Object Keys`、`Convert JSON ↔ YAML ↔ TOML`
     - XML 输入 `>` 时自动补全 `</tag>` 与同步重命名配对标签
     - 离线语法错误实时红线诊断（直接写入 `editorDiagnosticsStore` 与 Problems 面板）。

---

## 5. 大文件打开、滚动与标签切换性能优化方案（对标 Zed）

### 5.1 关键根因（10 项代码实证）

1. **硬性 32 MiB 上限且报错误导**：`files.rs:35`、`WorkspaceTextFilePolicy.swift:4`、`MacWorkspaceFileOperations.swift:22` 硬编码 32 MiB；超限时 `RustCoreBridge.swift:3390` 吞掉错误，导致 50MB/100MB 文件误报 `"This file cannot be displayed as text"`。
2. **单次打开 30MB 文件产生 8–11 次全量拷贝（~250–350MB 峰值）**：经 `file.read` JSON 转义跨越 FFI 后，`MacDocumentObservation.swift:63,102` 在 `openDocuments.append` 与每次切回应用时立刻**重读全部已打开文件**并在 `@MainActor` 分配 3× 全量 `Data`。
3. **`allowsNonContiguousLayout` 未开启 + 5 处全量 `ensureLayout`**：`CodeTextView.init`（`CodeEditorView.swift:6052`）使用默认连续布局；按回车（`3564`）、光标到 EOF（`133`）、折叠更新（`4291`）、CodeVision（`7478`）、Debug Inline（`7658`）与 InlayHints（`EditorLanguageOverlays.swift:35`）均触发 0..EOF 全量排字。
4. **Warm Tab Pool 排除所有 `> 512 KiB` 文件**：`EditorAreaView.swift:64,1333,1352` 导致在两个 1MB/10MB 文件间切换时每次销毁并重建整个 `NSTextView`/`NSTextStorage`/`TextLineIndex`/高亮缓存。
5. **每次 `updateNSView` 执行全量 O(N) 文本字节对比**：`CodeEditorView.swift:696,1105` 因观察 `EditorChromeModel`，**每次方向键移动光标、鼠标悬停标签**都在 `@MainActor` 桥接整份 `NSTextView.string` 做 `utf8.elementsEqual`。
6. **`drawFoldIndicators` 每帧 O(F²) 且第 1 帧强迫排字到 EOF**：`CodeEditorView.swift:6764-6781` 遍历全文所有折叠区并嵌套 `contains`，对每个折叠区查询 `lineFragmentRect`；`hiddenLines`（`4460,6624`）每帧重建；`drawIndentGuides` 每帧扫视口外 ±200 行；Blame 逐行创建 `NSButton`（5 万行 = 5 万子视图）。
7. **5MB 单行压缩 JSON/JS 彻底卡死**：`MacIDEATextViewportLayout.swift:8` 仅按行数（`≤ 50,000`）判断软换行，单行 5MB 保持软换行开启 + `SyntaxHighlighter.targetRange` 展开整行运行 4 遍回溯正则。
8. **`JavaInitialImportFold` 对所有文件类型在主线程跑全量正则**：`CodeEditorView.swift:994` 先执行正则，直到 `2344` 才判断 `.java`。
9. **每次击键分配整份 30MB `String` + 3× 全文对比**：`EditorDocument.applyLiveEditorEdit`（`EditorDocument.swift:167-182`）每次按键拷贝 `storedText` 并多次与 `savedText` 全量比对；回车重建 `TextLineIndex` 调 3,000 万次 Obj-C `character(at:)`。
10. **LSP `didChange`、`⌘/`/`⌘D` 与 Local History 均经 JSON FFI 发送全量 30MB 文本**（`RustCoreBridge.swift:3115`、`CodeEditorView.swift:1610`、`ProjectHistoryFeatureModel.swift:117`）。

### 5.2 三阶段升级路线

#### Phase 0：止血优化（1–2 天，立见 10×–50× 收益，零架构风险）
- 开启 `layoutManager.allowsNonContiguousLayout = true`，关闭未禁用昂贵 `NSTextView` 默认项（`isGrammarCheckingEnabled`、`isAutomaticDataDetectionEnabled`、`isAutomaticLinkDetectionEnabled`、`smartInsertDeleteEnabled` 等），初始属性加 `.ligature: 0`；全部 5 处 `ensureLayout(for: textContainer)` 改为局部可见区/范围排字。
- `updateNSView` 改用 O(1) `document.bufferRevision` 替代全量 `utf8.elementsEqual`。
- `drawFoldIndicators` / 折叠绘制改为二分定位可见行范围、`hiddenLines` 仅在折叠变更时缓存、runnable/implementation 按行建哈希索引、Blame 复用 ~60 个可见行按钮池。
- `JavaInitialImportFold` 加 `.java` 前置守卫；`MacDocumentObservation` 先比对 `mtime/size/inode` 再按需后台读取；`LocalHistoryService` 在跨越 FFI 前先判断 `≤ 2 MiB`。
- 软换行禁用条件扩展为 `lineCount > 50_000 || utf8ByteCount > 4 MiB || maxLineLength > 4_096`；括号匹配与符号高亮回溯扫描加上限（±64K / 4K）。

#### Phase 1：分级大文件模式 + AppKit 脱离式 Warm Pool + 零拷贝加载（1–2 周）
- **三级文件策略（`EditorDocumentTier`）**：
  - **Tier 0（≤ 2MB、≤ 5 万行、单行 ≤ 4KB）**：全功能 IDE（LSP、语义高亮、折叠、Runnables、Git 行差异、Local History）。
  - **Tier 1（2MB–20MB 或超行数/超长行）**：快速原生模式 — 自动暂停 LSP/折叠/符号/Runnables/Local History/软换行，顶部展示轻量提示条（可按需手动开启），词法高亮按水平可见列 `visibleCols ± 256` 裁剪（彻底解决 5MB 单行压缩 JSON）。
  - **Tier 2（> 20MB 至 2GB+）**：自动进入 Phase 2 虚拟化巨文件引擎。
- **AppKit 托管 `EditorSurfacePool`**：用单一 `NSViewRepresentable` 宿主维护脱离式 `EditorContainerView` 池（按内存预算，如最多 16 个标签或 128MB，支持缓存 2 个 Tier-1 大文件与无限个 Tier-2 虚拟标签），切页变为 O(1) `removeFromSuperview` + `addSubview`（**`< 8ms`**），后台标签不再受 SwiftUI `updateNSView` 扰动。
- **消除大缓冲 JSON FFI 与全量拷贝**：文件读取改走原始字节 C ABI / `MacFileStorage` + Rust SIMD 文本校验；LSP 增量 `didChange` 省略全文且后台派发；`editor.lineEdit` 仅传受影响行窗口；Undo/Redo 改为 `replaceCharacters` 增量应用；JSON/YAML/TOML 词法改单遍扫描且将多行状态检查点移出 `NSTextStorage` 属性（每 256 行稀疏检查点）；`TextLineIndex` 升级为 256 行分块索引 + `CFStringGetCharactersPtr`。

#### Phase 2：Rust `memmap2` + `ropey` + `memchr` 虚拟化巨文件引擎（2–4 周）
- 引入 3 个零臃肿、工业级 Rust crate（Zed/Helix/ripgrep 同款）：
  - **`memchr = "2"`**：Apple Silicon NEON SIMD 换行索引（10–25 GB/s，200MB 索引仅 ~15ms）与流式查找；
  - **`memmap2 = "0.9"`**：只读零拷贝页映射（含本地普通文件校验与 `pread` 降级防 `SIGBUS`）+ 每 64 行稀疏偏移表；
  - **`ropey = "1.6"`**：按需进入编辑态时切换 B-tree Rope 增量编辑与 CoW 快照（可选 `encoding_rs` 仅转码可见视口）。
- 新增无 JSON 序列化句柄 C ABI（`macidea_vdoc_open` / `read_lines` / `edit` / `find_async` / `close`）与 CoreText 直接绘制的 `VirtualizedCodeView: NSView`，恒定 ~4–15MB 内存支持 **200MB–2GB 文件 `<30ms` 秒开与 120fps 滚动**。

### 5.3 目标性能基准矩阵（Apple Silicon Release）

| 场景 | 当前实测/代码行为 | Phase 0 目标 | Phase 1 目标 | Phase 2 目标 |
| --- | --- | --- | --- | --- |
| 1 MB Go/SQL/XML 打开 | ~80–150ms | `< 25ms` | `< 12ms` | `< 10ms` |
| 10 MB 文件（10 万行）打开 | ~600ms–2s+，峰值 ~100MB | `< 120ms` | `< 40ms` | `< 25ms` |
| 50 MB / 200 MB 日志打开 | **失败**（32 MiB 硬上限） | — | 可选只读 | **`< 15ms` / `< 30ms`**，RSS `< 15MB` |
| 5 MB 单行压缩 JSON | 多秒至分钟级卡死 | `< 150ms` | `< 30ms` | `< 10ms`，120fps 水平滚动 |
| 两个 10 MB 标签切换 | 销毁重建（500ms–1.5s） | `< 120ms` | **`< 8ms`** | **`< 4ms`** |
| 10 MB / 200 MB 快速滚动 | `< 15fps` | 60fps (10MB) | 120fps (20MB) | **120fps 锁定 (200MB+)** |
| 10 MB 文件击键延迟 | 50–300ms | `< 16ms` | `< 4ms` p99 | `< 2ms` p99 |

---

## 6. 默认英文 + 插件化语言包（i18n）架构方案

### 6.1 现状问题（代码实证）
1. **中文 macOS 下的"混合语言泄漏"缺陷**：虽然 `AppSettings.language` 默认 `.english`，但 `MacIDEA.app/Contents/Resources/` 直接打包了 `zh-Hans.lproj`，导致系统认为宿主支持中文。结果在默认英文模式下：
   - 顶栏全部菜单（`MacIDEAProjectCommands` 位于 `WindowGroup` `.environment(\.locale)` 之外）显示为中文；
   - **153 处未传 `locale:` 的 `String(localized:)`**、**3 处 `NSLocalizedString`** 及 AppKit `NSAlert`/`NSOpenPanel` 跟随 macOS 系统语言显示中文。
2. **字符串表漂移与碎片化**：
   - `en.lproj`（1,222 键）与 `zh-Hans.lproj`（2,199 键）存在 **977 键漂移**（41/59 命令标题、43/59 副标题缺英文项），同时 `en.lproj` 含 7 条非恒等英文重映射（如 `"Drop Commit…"` → `"Remove Commit from History…"`），仍需保留；
   - 存在 **6 套重复的 `.lproj` 手动加载器**、**172 处 `usesChinese ? "中" : "En"` 硬编码分支**（阻断日/韩/德/法等第三语言）、**12 处纯中文硬编码提示**（英文模式也弹中文），以及 AI Agent（49/80 键）、Database（233/312 键）、PluginManagementView 与官方插件大量未译文案。
3. **打包脚本隐患**：`scripts/package-app.sh:109-125` 的 universal 打包循环对 `OfficialPlugins` 无条件执行 `plutil -extract entrypoint.bundlePath` 与 `lipo`，新增任意 `declarative` 官方插件时必须先按 `entrypoint.kind == "declarative"` 分流。

### 6.2 架构设计（参考 IntelliJ IDEA / OpenIDEA Language Packs）
1. **纯净英文宿主包**：
   - 宿主 `MacIDEA.app/Contents/Resources/` **仅打包 `en.lproj`**，`Info.plist` 声明 `CFBundleDevelopmentRegion = en` 且 `CFBundleLocalizations = ["en"]`，从 OS 根源消除混合语言泄漏。
2. **零代码声明式语言包插件**：
   - 将简体中文迁出为官方声明式插件 `Plugins/mac/Official/ChineseSimplifiedLanguagePack/`（ID: `dev.macidea.plugin.langpack-zh-hans`，`entrypoint.kind = "declarative"`，`modules: []`），翻译目录使用可跨 Swift/Rust 校验的 UTF-8 `Resources/messages.json`（兼容 `.strings`）并支持按插件 ID 覆盖 `pluginStringsPaths`（无需修改 Go/Rust/Python/HTTP 等插件代码即可翻译其菜单与描述）。
   - `PluginManifest`（Swift & `rust/macidea-core/src/plugins/mod.rs`）新增可选 `languagePack`（语言包元数据）与 `localizationPaths`（普通插件自带多语言），不触碰冻结的 v1 `.bundle` ABI；Swift 侧命名使用 `LocalizationPackDeclaration` / `MacIDEALocalizationCenter`，避开已有的编程语言 `LanguagePackRegistry`。
   - `Plugins` 面板新增 **Language Packs** 分组，支持一键启用/安装/卸载/热切换，停用当前激活语言包时自动回退英文。
   - **Settings → Appearance → Language** 动态列出 `English (Default)` + 已启用语言包，并附 `"Get more languages in Plugins…"` 入口；首次启动若系统语言匹配已内置/可用语言包（如 `zh-Hans`），弹出一次非侵入式提示条供一键切换或保持英文。
3. **统一 `MacIDEALocalizationCenter` + `L10n`（零重启即时全量热切换）**：
   - 在 `MacIDEACoreContracts` 提供无 SwiftUI/AppKit 依赖的锁保护不可变快照运行时 `MacIDEALocalizationRuntime` / `L10n.t(_:domain:)` / `L10n.format(...)`（6 级确定性回退链：语言包插件覆盖 → 插件自带翻译 → 语言包核心表 → 宿主 `en.lproj` → 插件英文表 → 原始 Key）。
   - 在 `MacIDEAApp.init()` 根级创建单例 `MacIDEALocalizationCenter`（跨多窗口共享），通过 `revision: UInt64` 驱动 `WindowGroup`、`Settings` 窗口与 `MenuPresentationCoordinator`（菜单栏）同步热刷新，消除 153 处裸 `String(localized:)` 与 172 处 `usesChinese` 硬编码，并新增 CI 门禁脚本 `scripts/verify-localization-usage.sh`。

---

## 7. GoLand 空编辑器快捷键与弹窗能力对齐（`1.png` — 已落地验证）

对照用户提供的 GoLand 空编辑器快捷入口图（`1.png`），6 项高频入口及浮动大纲弹窗已全部在 `EditorAreaView`、`AppModel+QuickPopups`、`RecentFilesPopoverView`、`QuickSwitchSchemeView`、`FileStructurePopoverView` 与 `MacIDEACommandCatalog` 中对齐落地并通过 `Wave4QuickPopupsAndVirtualDocTests` 回归验证：

| # | GoLand 入口（`1.png`） | 快捷键 | MacIDEA 已落地实现与交互能力 |
| --- | --- | --- | --- |
| **1** | **Go to Type / 转到类型** | `⌘O`（`open-project` 同步调整为 `⌥⌘O` 防冲突） | 复用原生 Search Everywhere 预设 `.types`（Classes/Types）过滤模式，焦点安全交接 |
| **2** | **Go to File / 转到文件** | `⇧⌘O` | 复用原生 Search Everywhere 预设 `.files` 过滤模式，支持 `nucleo-matcher` 模糊排序 |
| **3** | **Recent Files / 最近的文件** | `⌘E` | `RecentFilesPopoverView` 双栏弹窗（左侧 Tool Windows 快捷跳转 + 右侧 MRU 最近打开文件列表，支持键盘上下/过滤/回车直达） |
| **4** | **Switch View or Keymap / 切换视图或按键映射** | ``⌃` `` | `QuickSwitchSchemeView` 快捷切换面板：Color Theme / Appearance / UI Language（含已启用语言包热切）/ Keymap Settings / Soft Wrap / Intelligence Mode |
| **5** | **Search Everywhere / 随处搜索** | `⇧ ⇧` | 双击 Shift 打开全类别 Search Everywhere（All / Types / Files / Symbols / Actions / Git） |
| **6** | **Drop files here to open / 将文件拖放到此处以打开** | 拖放交互 | 空编辑器卡片与拖拽区支持直接 `.onDrop` 拖入本地文件或文件夹打开 |
| **+** | **File Structure Popup / 文件结构弹窗** | `⌘F12` | `FileStructurePopoverView` 浮动大纲弹窗，同时支持结构化文件（JSON/JSONC/JSONL/YAML/XML/TOML）离线大纲与 LSP 文档符号，切文件自动清空旧状态并按 `bufferRevision` 刷新 |

---

## 8. 后续演进队列（保留项）

1. **Cursor / Zed AI 扩展（按用户指示暂缓）**：`⌘K` 内联流式 Diff 编辑、`@symbol/@git/@terminal/@problems` 上下文芯片、Ghost Text / NES 与 MCP Client，待用户明确重启后再推进。
2. **第二梯队 Web 语言栈与 Rust 深水区**：TypeScript/JS 原生插件包、Swift 客户端接入 `macidea-db-sidecar --serve` 常驻通道、可选 `imara-diff` 替换剩余 Diff 引擎、长度前缀字节 FFI 传输优化与历史遗留 Java 适配代码清理。
