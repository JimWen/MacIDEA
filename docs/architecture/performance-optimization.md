# MacIDEA 性能优化、老代码审查闭环与演进方案

> **最后同步**：2026-12-14（新增 v14 Phase 3 验证记录）。2026-12-09（分支 `main`，整合 Waves 1–7、v0.4.0 成熟组件替换，以及 v0.4.1 Track 0→1→2 性能极限突破：插件 `-O -wmo` 与并行实时验签、ADR-8 DB 常驻 `--serve`、ADR-9 HTTP 常驻 `--serve` + 零 TOCTOU PID 验签、ADR-10 增量二进制 FFI ABI v2、结构去重、LSP `lsp.waitEvents` 背压推送泵与 Codex CLI 全阶段审查闭环）
> **核心目标**：保持 **轻量、高性能、原生 macOS 界面（AppKit / `NSTextView` + Rust Core）**，零热路径 O(N²)、零 `@MainActor` 阻塞 I/O、零空闲轮询唤醒、零静默数据丢失。
> **配套规范**：详见 [engineering-principles.md](engineering-principles.md)（Rust/Swift 开发原则与闭环验证门禁）、[integration-benchmark-baseline.md](../performance/integration-benchmark-baseline.md)（可重复集成与 CPU/内存/磁盘基准）、[product-roadmap-and-rust-review.md](product-roadmap-and-rust-review.md)（Waves 1–7 演进闭环）与 [goland-parity-implementation.md](goland-parity-implementation.md)（总架构与功能进度）。

---

## v14 Phase 3 后台窗口与文件打开（2026-12-14）

### 生命周期与窗口资源

模块停止操作返回后，如果资源仍然活跃，原作用域继续持有它。仅隔离中的作用域以 50 ms 至 1 s 的退避间隔复查，注销也会触发复查。最后一个停止操作完成且所有资源失活后只通知一次。超时等待直接移除本次完成回调，底层清理可以继续，避免留下永久等待 `Task.value` 的任务。

项目窗口失焦后保留 800 ms 宽限期。期间切回可取消休眠。到期后只保留该窗口当前的暖编辑器，文档、脏缓冲区和原生撤销栈继续归窗口所有。Markdown 预览在宽限期内尝试捕获长边不超过 1,024 像素的静帧，随后卸载 WebKit 视图。重新聚焦时按文档恢复滚动比例、预览模式和宽度，复用已渲染的 HTML。严重内存压力立即释放后台预览和静帧，直到窗口重新聚焦。

### 打开文件、项目刷新与进程回收

- 工作区读取先校验解析符号链接后的路径边界。常规文件由 `FileStorage` 直接读取，读取前后检查 32 MiB 原始字节上限。解码器负责 UTF-8 校验、BOM 与旧编码转换。随后一次后台遍历检查控制字节、统计换行、计算折行指标、分级并生成 UTF-16 行索引。文本变更后丢弃打开时的缓存。
- TextKit 在写入字符串前设置字体、段落、颜色与连字。大文件与无专用语法的普通文本跳过稀疏语法索引。虚拟文档打开时在后台预读首屏 128 行，视图覆盖原编辑区，保留已挂载的编辑器和 Markdown 预览。
- 工作区树与扁平文件列表共享 URL。Go、Cargo 工具窗口按需探测。内置和官方测试提供方在后台共享一次文件名集合，旧代结果不能覆盖新代。仅支持原协议的插件仍在主线程调用。语言包与语法包按原始字节复用解码结果，继续执行路径、签名和每窗工厂检查。
- Rust 工作区快照核对可见性、路径集合、排除规则和文件戳。不能证明索引新鲜时淘汰对应缓存。LSP 写操作由已有监视器限时，停止请求在等待出站锁前启动计时。Unix 子进程独立建组，先发送 TERM，最多等待 200 ms 后向进程组发送 KILL 并回收子进程。HTTP 常驻进程归 `tool.http-client` 所有，模块休眠、关闭和同窗切项目时关闭旧工作进程。

## v14 Phase 2 多项目内存治理（2026-12-14）

每个项目会话由 AppServices 持有生命周期协调器。焦点窗口刷新活动时间，后台窗口的 Git、Search、Execution、Database 在空闲 5 分钟后可休眠，精确语言服务为 10 分钟。运行中的任务、未保存的修改、编辑事务、数据库操作和 SSH 隧道受租约保护。切项目和关窗先停止协调器，再关闭模块。关闭请求可以升级正在进行的休眠，超时后隔离原实例，等待实例和封存资源全部排空。Database 仍可见时，退出中的视图可以读取已经停止工作的模型。

编辑器和原生撤销栈归各自窗口所有。全局暖池将已保留、已挂载和等待销毁确认的视图一起计费，最多 16 个视图和 24 MiB 原始 UTF-8。每窗非键入撤销快照上限为 100 项和 32 MiB。恢复工作区时仅立即打开选中的文档。轻量模式下无服务器的编辑不保留增量基准文本。切回精确模式后，只有服务器确认已发送完整内容且文档修订、会话及代次仍匹配，才恢复增量跟踪。

Rust 搜索索引按生存位图同时过滤三元组和符号。写锁内压实后，后台线程通过弱引用读取 MACIDX03 快照所需的文件与倒排表，恢复时按文件戳筛选。注释按需提取，打开的缓冲区优先。索引缓存按 256 MiB 全局策略回收，保护焦点工作区和正在查询的槽位。内存警告会收缩后台暖池并清理 Git、差异和非活跃索引缓存。严重压力还会释放后台预览和空闲 Git 历史游标。

13 项门禁和 Rust Core 桥接验证均通过。6 个 Rust crate 通过 663 例。Swift 定向测试通过 274 例，完整套件 235 组执行通过 1,962 例，条件跳过 14 例。独立审查指出，排队发送停止请求后仍需持有语言服务进程。修复后，模块等到事件泵完成停止和销毁才释放登记。延迟终止事件测试、休眠被拒后旧工具句柄失效测试以及 Database 可见时的关窗测试均通过。审查引用的旧暖池上限已按 v14 更新。

2026-12-14 在 `d72dc411` 工作树复测三项审查修复。Database 休眠后切回 Project，用户再次打开 Database 时才激活。失焦或关闭会话时，仅当前持有索引焦点的会话可清除焦点。C、C++、Objective-C 和 Objective-C++ 的九种扩展名共用声明扫描器，索引按提取规则版本失效。冷建和快照恢复均保留完整声明行。定向审查补充了具名结构体别名和 C++ 构造、析构函数的回归测试。Rust Core 通过 611 例，Swift 定向通过 120 例，完整套件通过 1,964 例，条件跳过 14 例。全量审查另报语言服务延迟停止后模块可能持续隔离、超时等待任务可能滞留，尚未处理。日志见 `.artifacts/phase2/p2/`。

五项目实测使用基于 `d72dc411` 的未提交 arm64 Release，预热 5 轮，测量 50 轮。首轮在延迟阶段报告项目窗口已关闭，完整复跑通过全部 9 个进程树采样点。原始数据与分进程明细见本机 `.artifacts/phase2/e2e.json` 和 `.artifacts/phase2/e2e.md`。全阶段 49 项指标中 29 项达标。此处使用 baseline 模式，退出成功仅表示采集完成。

| Phase 2 检查项 | 结果 | 目标 |
| --- | --- | --- |
| 暖池计费、视图数 | 588,915 字节，16 个 | ≤ 24 MiB，≤ 16 个 |
| 索引缓存、被驱逐索引的强引用 | 62,870,411 字节，0 个 | ≤ 256 MiB，0 个 |
| 轻量模式稳态物理占用，5 仓、40 标签、3 预览 | 829.6 MiB（RSS 1,040.7 MiB） | ≤ 650 MiB，未达到 |
| 第 2 至第 5 个项目边际物理占用 | 65.1、46.9、31.3、35.1 MiB | 每仓 ≤ 40 MiB，前两项未达到 |
| 混合负载 → 后台空闲 | 1,145.6 → 827.5 MiB，两个 gopls 和一个数据库 sidecar 全部退出 | 后台 LSP 与数据库进程均为 0 |
| 关闭四个后台项目 | 471.2 MiB，增量回收率 85.4% | ≥ 70% |

空闲阶段使用基准专用的立即到期设置，实际执行模块休眠和资源回收。三份预览保持挂载。稳态宿主占 404.3 MiB，三个 WebContent 进程占 391.8 MiB，GPU 和网络进程合计 33.5 MiB。Phase 0 未提交诊断值为 838.4 MiB，本轮低约 1.0%。缺少匹配的洁净构建基线，无法认证 65% 降幅。仅 WebContent 的占用已经超过按该历史诊断值计算的 293.4 MiB 目标。暖池策略计费不能代替进程树的物理占用。

## v14 Phase 1 实现与实测（2026-12-14）

工作区在加载时解析根目录，通过规范路径索引定位项目树节点。快捷键按单条命令求值，文档按 UTF-16 编辑边界维护行尾计数。每个文件监听器独占串行队列，世代切换会丢弃旧回调。应用激活时仅刷新前台工作区，后台窗口在获得焦点时补刷。Git FFI 在专用 GCD 队列运行。

编辑器与预览共用稳定的视图层级。通用和 YAML 词法索引每 4,096 个 UTF-16 单元记录一次状态，未命中的视口先显示有界临时结果，后台结果经文档身份、版本和长度校验后提交。跨页长行的精确着色可能需要在后台重扫该行。Markdown 资产按世代隔离，每项任务最多有一个待确认的 64 KiB 块。宽窄模式只改变 CSS 布局。Rust 在 Comrak 解析前后、格式化输出和分段清洗之间检查取消；一次正在执行的解析或 Syntect 行高亮需先返回。

13 项静态与构建门禁全部通过。6 个 Rust crate 共通过 659 个定时测试。Swift 完整套件在 235 个测试组中通过 1,945 例，另有 14 例条件跳过。完整运行复现了 Phase 0 记录的终端退出码竞态，修复后真实 shell 的 0、42、127 及信号退出 143 均通过。详细结果见本机 `.artifacts/test-stability/phase1-full-final.json` 和 `.artifacts/phase1/static-final.txt`。

独立 Codex 审查发现外部 Markdown 文档的相邻图片无法加载。修复后，对工作区外打开的文档使用其规范父目录作为资源根，流式请求测试覆盖相邻文件、目录穿越和符号链接。审查同时指出 Comrak 解析内部无法响应取消，v14 ADR-M4 明确将取消检查放在该调用两端。

以下结果来自未提交工作树的签名 arm64 Release（基于 `7eb7728b`），预热 5 轮、测量 50 轮。基线来自同机 Phase 0。报告覆盖全部阶段的目标，此次 45 项中达到 24 项。

| 场景 | Phase 0 p50 / p99（ms） | Phase 1 p50 / p99（ms） |
| --- | ---: | ---: |
| 压缩 Markdown 代码块 | 124.57 / 126.11 | 0.61 / 1.14 |
| 普通文件冷开 | 465.77 / 620.41 | 88.08 / 142.31 |
| Markdown 预览模式切换 | 226.71 / 634.49 | 22.04 / 276.24 |
| Markdown 宽窄切换，100 次操作 | 无样本 | 50.64 / 73.24 |
| 虚拟文件冷开 | 471.76 / 612.28 | 114.34 / 158.64 |
| 分栏编辑器就绪 | 37.95 / 52.90 | 23.31 / 33.07 |

100 次宽窄切换的 Mermaid 重绘和 DOM 块补丁增量均为 0，点击到下一帧仍超过 2 / 8 ms 的 p50 / p99 目标。压缩代码文本逐字保真，HTML 大小为输入的 2.34 倍。五项目稳态占用从 835.7 降至 810.2 MiB，关闭四个项目后的增量内存回收率从 84.04% 降至 78.59%。混合工作负载占用 1,138.4 MiB，此次包含真实 gopls，Phase 0 对照缺少该进程。原始样本、置信区间及分进程占用见本机 `.artifacts/phase1/e2e-final.json` 和 `.artifacts/phase1/e2e-final.md`。早期工作树的首轮采样保存在 `.artifacts/phase1/e2e.json`。

### Phase 1 审查修复后复测

应用激活时立即请求关键项目窗口补查文档指纹。后台窗口在获焦时补查，独立文件窗口也使用这条路径。每轮工作区重扫都重新解析符号链接，并将规范根路径、文件集合和项目树索引随快照一起替换。Swift 完整套件实跑 1,948 例，另有 14 例条件跳过。

同一台机器、同一组五项目夹具，签名 arm64 Release（`7eb7728b` 未提交工作树），预热 5 轮、测量 50 轮。工具栏宽窄按钮和设置页共用一个宽度偏好，已挂载的预览直接订阅该偏好。100 次工具栏操作均测至 WebKit 下一帧，Mermaid 重绘与 DOM 块补丁增量均为 0。

| 指标 | 修复前 | 修复后 | 目标 |
| --- | ---: | ---: | ---: |
| Markdown 宽窄切换 p50 / p99（ms） | 50.64 / 73.24 | 12.35 / 17.64 | ≤ 2 / ≤ 8 |
| 热标签切换 p50 / p99（ms） | 35.30 / 97.96 | 65.63 / 99.98 | ≤ 2 / ≤ 8 |
| 项目切换及 FSEvents 刷新期间主线程最大阻塞（ms） | 59.90 | 54.67 | < 16 |

为核对热标签结果，使用保留的原版和修复版依次执行相同的延迟场景，各预热 5 轮、测量 24 轮。热标签 p50 分别为 65.77 和 65.35 ms，宽窄切换 p50 分别为 49.85 和 13.59 ms。宽度提速在两次测量中均复现，热标签尚无可确认的 p50 改善。主线程探针覆盖窗口切换、事件投递和工作区刷新，无法单独归因到快照应用或某个 SwiftUI 视图。完整结果见 `.artifacts/phase1/e2e-round2.json`，对照样本见同目录的 `round2-matched-original.json` 和 `round2-matched-current.json`。

## 1. 性能基线与已落地优化成果（Done & Verified）

### 1.1 核心实测基线（Apple Silicon / macOS）

| 维度 | 指标 | 实测结果 / 状态 | 来源 / 批次 |
| --- | --- | --- | --- |
| **默认轻量智能模式** | 进程内 Rust Core RSS / LSP 子进程数 | **18.36 MB RSS · 0 个 LSP 子进程**（定义 1.09ms、Hover 0.96ms、签名 0.37ms、2,088 行折叠 0.59ms、补全 2.16ms、跨文件引用 3.35ms） | Release C-ABI 实测 |
| **大文件与标签切换引擎（Phase 0–2）** | 3 级文档模式 + 内存预算 Warm Pool + Rust `memmap2`/`ropey`/`memchr` | **Warm Tab Pool** 升级至 全局 16 个视图 / 24 MiB 原始 UTF-8 预算；`allowsNonContiguousLayout = true` + 局部视口排字；`updateNSView` O(1) `bufferRevision` + `applyLineIndexEdit` O(1) 增量 `softWrapMetrics`；`EditorDocumentTier`（≤2 MiB 标准 / 2–20 MiB 快速原生 / >20 MiB–2 GiB Rust 虚拟化）+ 异步分页 `VirtualizedCodeView`（零绘制线程 FFI） | Waves 1 & 4（`main`） |
| **Rust 核心热路径组件化** | 搜索 / 模糊匹配 / Markdown / 结构化解析 / 空闲线程 | 接入 `roaring` + `rustc-hash` + `rayon` + `nucleo-matcher` + `memchr`、`comrak` + `syntect`/`two-face`、`jsonc-parser` / `saphyr-parser` / `roxmltree` / `toml_edit`、`sqlparser` AST；LSP 维护改 `Condvar`、`macidea-git-host` 改 `libc::poll` 消除 10ms 忙轮询 | Waves 1–3（`main`） |
| **Go / Rust / Python 语法与语义高亮** | 单趟词法 + `gopls` 语义层 | 单趟词法（Go/Rust/Python + JSON/YAML/XML/TOML）+ `gopls` `ui.semanticTokens: true` + `LanguageSyntaxProfileRegistry.revision` O(1) 增量失效 | `main` |
| **AI Agent 流式渲染** | 长回复流式重绘开销 | 原生 SwiftUI 分块 Markdown 渲染（零 `WKWebView`、`Equatable` 块缓存、`isClosed` 缓存门控）+ 40ms 首尾合并流式 delta（结构事件/审批/完成同步冲刷） | Waves 3 & AI Agent |
| **2026-12-07 v0.4.0 全量集成基准与回归闭环** | 5-crate Rust + 全量 Swift + 19 插件 + 集成/资源基准 + Codex CLI 全闭环 | Rust 计时测试 **635/635**（`macidea-core` 586 / `macidea-db-sidecar` 31 / `macidea-db-mcp` 6 / `macidea-git-host` 6 / `macidea-http-sidecar` 6），macOS Swift 全量套件 **1,859/1,860**（221 suites；唯一既有失败为 macOS 27.0 beta `hdiutil` >10s 超时），**19/19** 官方插件（5 原生含 `WebSupport.bundle` + 14 声明式），全部 13 项静态/边界/合约/本地化/构建安全门禁全通过；集成基准较 v0.3.0：`git.status` p50 **-55%～-80%**（小/中仓与 1000 提交深仓），`hugo` 冷索引 **-30.2%** / 热重开 **-32.2%**、`cargo` 热重开 **-25.3%**、`core` 热重开 **-36.8%**，`vdoc_find(CI)` **-43.8%**，实机 `MacIDEA.app [large-hugo-warm]` 启动+稳态 CPU **-24.1%**（`88.47 MiB` 物理内存 vs GoLand `3,215.31 MiB` 约 **1/36**，安装包 `146.66 MiB` vs `3,439.38 MiB` 约 **1/23.5**） | `main`（`8e961209`，2026-12-07） |
| **2026-12-09 v0.4.1 Track 0→2 极限优化与基线回归** | Swift `-O` FFI v2 + 并行实时验签 + DB/HTTP `--serve` + LSP 推送泵 + 确定性 LOC 账本 | 干净 HEAD（`34f84ace` → `027a8197`，`dirty=false`）实测：**FFI v2 有状态行编辑 `9,420×`**（`7.5359 → 0.0008 ms`）、**增量 Diff `1,728×`**（`142.9198 → 0.0827 ms`）、**温折叠 `443×`**（`53.1919 → 0.1202 ms`）、**无状态行编辑 `175×`**（`7.5359 → 0.0430 ms`）；**HTTP Sidecar `--serve` `894×`**（`94.7203 → 0.1060 ms`）；**DB Sidecar `--serve` `355×`**（`83.8867 → 0.2363 ms`）；**插件启动并行实时验签 `7.54×`**（`20.6355 → 2.7381 ms`）；**5 个原生插件体积 `-23.7%`**（`1.88 → 1.44 MB`）；LSP 事件环切换为背压 `lsp.waitEvents`（零 10–50 ms 轮询）；并纳入 `bench-integration-baseline.mjs` 回归门禁 | `main`（`34f84ace..027a8197`，2026-12-09） |

---

## 2. 本轮已落地的审查修复与性能优化（Done — 2026-11-27）

下表对应 `2026-11-26-cc-code-review.md` 中**风险最高 / 收益比最大 / 改动最克制**的第 1 批条目，全部已在本轮源码修复并补充确定性回归测试：

| 审查编号 | 类别 | 位置 | 根因与影响 | 已落地修复 |
| --- | --- | --- | --- | --- |
| **P1-3** | Rust 安全 / 防闪退 | `rust/macidea-core/src/lsp/interface/process.rs` | `macidea-core` 作为静态库无 Rust `main()` 的 SIGPIPE 屏蔽，`gopls`/`rust-analyzer` 崩溃瞬间写入会直接杀掉整个 MacIDEA | macOS `spawn` 后对 `ChildStdin` 设置 `libc::fcntl(fd, F_SETNOSIGPIPE, 1)`，写入失败转为 `EPIPE` 走正常 `transportFailed` 恢复路径 |
| **P2-35** | Rust FFI 安全 | `rust/macidea-core/src/runtime/ffi.rs` | `extern "C"` 边界无 `catch_unwind`，任何 Rust panic 跨越 C ABI 都会直接中止宿主进程 | 所有 FFI 入口包一层 `catch_unwind(AssertUnwindSafe(...))` 返回结构化 `ErrorCode::Unknown` JSON / 安全哨兵 |
| **P1-25** | Rust 性能 / 健壮性 | `rust/macidea-core/src/execution/configuration.rs` | `project_inputs` / `project_manifest_paths` / `main_class_exists` 用 `path.is_dir()` 跟随符号链接（自环或 Bazel `bazel-*` 引发指数扫描），遇到单个不可读目录即整命令失败 | 改用 `entry.file_type()` 禁止目录软链遍历、保留指向常规文件的软链 manifest 哈希、跳过不可读目录；`project_inputs` 流式执行 20,000 项扫描预算并在超限时持久化 `incomplete:entry-budget-exceeded` 哨兵直至重新生成（永不发布残缺指纹）；补充自环软链、软链 manifest 与预算超限回归测试 |
| **P1-20** | Swift 主线程性能 | `macos/Sources/MacIDEAWorkspaceModule/Application/WorkspaceFeatureModel.swift` | 外部批量文件变更（`gofmt -w .`、`cargo fmt`、切分支）在 `@MainActor` 执行 O(n²) 去重与 O(变更数 × 项目文件数) 线性扫描 | `Set<URL>` O(1) 去重，复用 `knownPaths` Set，单趟合并 `fileExists`/`isDirectory` 检查，降为 O(变更数 + 文件数) |
| **P2-15** | Swift 热路径性能 | `macos/Sources/MacIDEA/Services/Language/LanguageServerTextEditApplicator.swift` | 每次 LSP 格式化/重命名都为每条 TextEdit 重建 `Array(text.utf16)` 并从头扫行（O(k·n)） | 新增单次预计算 `UTF16LineIndex` 行首偏移表，每条 edit O(1) 定位，整体降为 O(n + k log k) |
| **P1-24** | Swift 主线程卡顿 | `macos/Sources/MacIDEA/Services/Java/ProjectRuntimeService.swift` | `runConfigurationToolchainCandidates()` 无条件在 `@MainActor` 触发同步 `runtimeLocator.discover()`（`java_home -V` + `java -version`），Go/Rust/Python 项目加载或保存运行配置也会被阻塞 | `runConfigurationToolchainCandidates` 仅读取已缓存的 `javaRuntimes.first`（无显式覆盖时不触发主线程同步发现），`javaHomeURL()` 也优先命中缓存，兼顾遗留 Java 集成测试兼容 |
| **P3-23** | 空闲功耗 / CPU | `macos/Sources/MacIDEA/Services/Monitoring/FrameRateMonitor.swift` + `MacIDEAApp.swift` | `CVDisplayLink` 常驻 60–120Hz 投递且永不停止，App 在后台仍持续唤醒 CPU | `FrameRateMonitor` 新增幂等 `stop()`；在 `MacIDEAApp` 监听 `didResignActiveNotification` 停止、`didBecomeActiveNotification` 恢复 |
| **P1-13 + P2-27** | 常用功能 / 并发 | `macos/Sources/MacIDEAExecutionModule/Services/RunService.swift` | `finishProcess`/`finishModule`/输出回调缺少 `operationID` 守卫，Go/Rust/Python 重启后旧进程退出回调清空新会话引用、端口无法释放、尾部输出串台 | 拆分 `activeOperationID`（生命周期/终止）与 `outputOperationID`（输出缓冲归属，单会话及多模块一致）：Stop 期间保留同步冲刷的尾部输出、配置重扫失败不中断在跑进程回调、重启/清屏/启动失败严格拦截旧会话残留输出与退出码；补充 Combine 事件驱动回归测试 |
| **P1-15** | Git 常用功能 | `macos/Sources/MacIDEAGitModule/Application/GitFeatureModel.swift` | 未打开过 Git Log 或外部切分支后，Commit and Push 读到空的或陈旧的 `currentGitReference` | 提交成功后先 `await refreshGitReferencesForSettings()` 再解析当前分支推送 |
| **P1-5** | Git 数据安全 | `macos/Sources/MacIDEA/Views/Git/GitChangeSelection.swift` | 同路径存在 staged 删除 + untracked 替换时，右键按 `id` 过滤会同时选中两条，Discard 误删磁盘 `.env` | 未选中的右键目标改为按值匹配 `$0 == clicked`；补充单元测试 |
| **P1-17** | IME 体验 | `macos/Sources/MacIDEA/Platform/MacOS/UI/MacShortcutDetector.swift` | `MacReturnKeyMonitor` 未检查 `hasMarkedText()`，中文/日文输入法在查找/替换/Diff 框按回车确认组字会被当作 Find Next | 增加 `MacShortcutInputPolicy.shouldDeferToMarkedText(window.firstResponder)` 让行 |
| **P1-18** | 工作台 UI 刷新 | `macos/Sources/MacIDEA/Views/Workbench/WorkbenchModuleUIComposition.swift` | `git.log` / `execution.run` / `execution.tests` / `debug.session` 缺少 `contentIdentity`，`.equatable()` 可能导致视图停留在 `"Starting module..."` | 全部补齐 `featureIdentity(...)`（并同步补全 `toolWindowTerminal.svg`） |
| **P2-25** | AI 配置导入缺陷 | `macos/Sources/MacIDEA/Models/Settings/AppSettings.swift` | `"macidea.(snapshot.source.rawValue).imported.apiKey"` 缺少插值反斜杠，导入 Claude 会覆盖 Codex provider | 修正为 `"macidea.\(snapshot.source.rawValue).imported.apiKey"` 并补单元测试 |

---

## 3. 已闭环与后续演进优化清单

### 3.1 2026-11-30 / 2026-12-01 已闭环（Waves 1–7 & Codex CLI 多轮全闭环）

- **数据安全与边界红线**：`sqlparser` AST SQL 校验、SQLite/PostgreSQL/MySQL 数据库层只读事务强保证、SQLite/MySQL 恢复路径异常必还原外键检查（失败关闭毒化连接防止回池）、`macidea-db-mcp` 写 `stdin` 前启动超时并按进程组回收、FFI 全入口 `catch_unwind`、`MacURLSessionTransport` 取消安全状态机、`SearchFeatureModel` 替换前 `sourceText` 新鲜度强校验与重复路径安全合并、`MacRawProcessSession` 并发锁与异步终止期间注册表保活、`posix_spawn` 信号掩码重置。
- **大文件与编辑器热路径（Phase 0–2）**：`allowsNonContiguousLayout = true`、移除全部全量 `ensureLayout`、`updateNSView` O(1) `bufferRevision`、`applyLineIndexEdit` O(1) 增量 `softWrapMetrics`、`EditorDocumentTier` 三级模式（含动态变大/缩小重分类与磁盘换 inode 重开句柄）、全局 16 个视图 / 24 MiB 原始 UTF-8 预算 Warm Pool、Rust `memmap2`+`ropey`+`memchr` 句柄 C ABI（支持 20 MiB–2 GiB 文件与 Unicode 忽略大小写流式查找）及 AppKit 异步分页 `VirtualizedCodeView`。
- **成熟 Rust 组件化与空闲降耗**：`roaring` + `rustc-hash` Trigram 索引、`rayon` 并行遍历、`nucleo-matcher` 模糊匹配、`comrak` + `syntect`/`two-face` Markdown 高亮与 Markmap 替换销毁、`jsonc-parser`/`saphyr-parser`/`roxmltree`/`toml_edit` 离线结构化数据引擎（含 JSONL 逐行解析）、LSP 维护线程 `Condvar` 化、`macidea-git-host` `libc::poll` 化。
- **Wave 7 Git / Diff / 输出流 / 壁纸与 DB Sidecar 热路径优化**：
  - **Git 智能刷新与批量暂存**：`GitFeatureModel` 分离普通工作区变更与元数据/引用变更（普通保存跳过全量 5,000 条 Git Log 重载，commit/checkout/fetch/push/branch/tag 显式刷新），多文件 stage/unstage 按仓库分组为单次 `--pathspec-from-file=-` 批量调用。
  - **Diff 行配对去 O(R·C·L²)**：Rust `git/mod.rs` 与 Swift `DiffPairing` / `LocalHistoryDiffPairing` 统一预计算全行精确计数有序 Bigram（保留完整长行敏感度，零 512 字符截断）+ 双指针 O(U1+U2) 合并 + 缓存相似度矩阵。
  - **ANSI 增量流式 `OutputTextView` 与壁纸缓存**：ANSI 输出行尾回归默认 SGR 样式时走 O(delta) 增量追加（含行尾样式继承守卫与 `sourceHadANSI` 保持），单批渲染对 `fileExists` 记忆化；`WorkbenchBackgroundImageCache` 跨窗口共享 `ImageIO` 2560px 缩放位图 + 硬件 SHA-256 防碰撞键。
  - **`macidea-db-sidecar` 提速与 `--serve` 常驻模式**：纯 `DirectPool` SQL 方法免开冗余 `AnyPool`；SSH 隧道启动前预绑定端口防劫持 + TCP 就绪探测 + 探测后子进程存活复检；新增 `--serve` 常驻 NDJSON 模式（LRU 8 池上限、单请求超时/立即取消、有界 64 待处理队列、`execute`/`importSql`/`restoreSql`/`schemaChange`/`transaction` 会话隔离与驱逐、SQLite `(dev, ino)` 文件替换自动失效）。
- **大工程文件内存回收与点击打开延迟优化闭环**：
  - **编辑器关闭立即回收 TextKit 1 与 WebView**：`CodeEditorView.dismantleNSView` 完整执行 `Coordinator.teardown(container:)` + `CodeTextView.teardown()` + `LineNumberGutterView.teardown()`（取消 13 个任务、移除观察者/事件监听器、清理 3 个 Overlay 与 3 个浮层控制器、清空 `string` 并解除 `textContainer`/`NSLayoutManager`/`NSTextStorage` 图连接，使 `EditorDocument`/`Coordinator`/`NSTextStorage`/`NSLayoutManager`/`NSTextContainer`/gutter/container 在关闭瞬间全部释放，且不向 `EditorViewportStore` 回写僵尸条目）；`MarkdownPreviewWebView.dismantleNSView` 解除 `WKUserContentController` 脚本处理器循环引用。
  - **全链路按文件缓存驱逐与有界上限**：关闭标签即刻清理 `GitFeatureModel` 按 URL 行变更/Blame 缓存（`activeBlameRequests` 防在途回写、无界字典零残留）、`commitPathsByHash` 256 上限、结构化诊断、`editorChrome.documentSymbols`、`languageEditContexts`、单文件会话 `WorkspaceTextEditUndoController` 状态与 `levelsOfUndo = 100`（关闭标签立即清空 `TransitionPayload` 全文字符串但保留失效错误语义）、`ProjectWindowManager` 关闭末窗口释放 `mostRecentSessions` 且通过 `dormantFallbackSessions` 防止复活已关闭窗口 ID；Rust `INDEX_CACHE` 增加 4 工作区 LRU 上限与规范化路径失效、`SearchFeatureModel` 串行化不可取消 `indexMaintenanceTask` 并在 `shutdownWork()` 等待完成、LSP `close_document` 立即下发 `$/cancelRequest` 并以 `requestCancelled` 结束在途请求、Local History 节流表 64 上限逐条驱逐最旧项。
  - **语法高亮降内存与提速**：`YAMLSyntaxHighlightingAdapter` 将每行 8 趟 `NSRegularExpression` + `NSString`→`String` 桥接重写为单趟 UTF-16 词法扫描；YAML/TOML/Generic 语法适配器统一驻留状态 token 并按连续同态行合并 `NSTextStorage` 属性段（常规行由 N 段降至 1 段，同时保持 EOF 增量编辑 `< 10` 行扫描契约）。
  - **大工程文件树与点击打开延迟优化**：`ProjectSidebarView` 通过 O(1) `rootNodeVersion` 缓存 `ProjectTreeVisibleRow.flatten` 扁平化可见行并直接驱动 `LazyVStack`、`FileNodeRow` 按标量属性实现 `Equatable` 并跳过已知源码后缀的冗余可执行 `stat()`；`MacDocumentObservation` 将 `FSEventStream` 生命周期与符号链接/指纹检查迁离 `@MainActor` 至串行后台队列，同目录增删打开文件原地更新路由表免重启流，并在无锁区调用 `FSEventStreamStop` 消除关闭 AB-BA 死锁；`DocumentFeatureModel.loadFile` 合并元数据探测/读取/文档分级为单次后台跳切；`CodeEditorView` 将 `DocumentRunnableDiscovery` 迁离主线程、无改动文件跳过 Git 行 diff 广播、仅在调试上下文存在时解析符号链接。

- **v0.4.0 成熟组件替换、Rust 核心提速与可重复集成/资源基准（2026-12-07，`f489c2dd` / `3676697f` / `5a74c7dc` / `8e961209`）**：
  - **成熟组件替换 P0**：Rust 核心 `diff_engine.rs` 切换为成熟库 `imara-diff`（Histogram/Myers 行级 Diff）+ `similar`（词级内联差异），`git.diff` p50 在中大型仓库提速 **22%–59%**；Database 结果网格切换为原生 AppKit 复用式 `NSTableView`（`MacIDEADataTableView`）替换自绘 SwiftUI 网格，并统一走 `MacIDEAContextMenuPresenter`；移除废弃的 `highlight.min.js`，`macidea-http-sidecar` 采用 `uuid` v4。
  - **分层 `.gitignore` + 零拷贝流式异步持久化搜索索引**：集成 `ignore::gitignore` 支持多级 `.gitignore` 与 `.git/info/exclude` 继承（含增量更新校验与空规则剪枝）；索引快照以 `0o600` 原子写入宿主机缓存目录（仓库磁盘增量恒为 `0 B`），并通过借用视图流式 `bincode` + `flate2(Compression::fast)` + 有界后台线程写入 + `d_type` 优先目录遍历 + `RoaringBitmap::try_push` + `1024` 文件分批，彻底消除冷索引内存/耗时回退（`hugo` 冷索引 `125.68 → 87.75 ms`、热重开 `85.21 ms`；`cargo` 热重开 `103.51 ms`；`MacIDEA.app [large-hugo-warm]` 启动+稳态 CPU `-24.1%`）。
  - **单进程 `git.status` 与 SIMD `vdoc` 查找**：`git.status` 合并为单次 `git status --porcelain=v2 -z --branch --untracked-files=all` 子进程调用（小中仓与 1000 提交仓 p50 降幅 **55%–80%**）；`macidea_vdoc_find` 忽略大小写纯 ASCII 查询改用 `memchr::memchr2` SIMD 双字节扫描，24 MiB 大文件查找提速 **43.8%**（`5.80 → 3.26 ms`）。
  - **全仓 Codex CLI 安全与生命周期加固（`3107122c`）**：`files.rs` 原子临时文件写入、`ModuleRuntime` 代次守卫防陈旧激活竞态、DB sidecar/MCP 进程组与超时加固、HTTP 响应体与并发上限保护。
  - **可重复集成与系统资源回归基准（`scripts/bench-integration-baseline.mjs`）**：覆盖小/中/大 Go/Rust/Python/TS 真实与确定性仓库 + 1,000 提交深仓 + 24 MiB 虚拟大文件 + DB sidecar + 隔离 `MacIDEA.app` 冷/热启动与 GoLand 2026.2.3 只读对照，通过 `proc_pid_rusage` 采集延迟、CPU、`ri_phys_footprint`/RSS 与磁盘占用（详见 [integration-benchmark-baseline.md](../performance/integration-benchmark-baseline.md)）。

- **v0.4.1 Track 0 → Track 1 → Track 2 性能极限突破与 Codex CLI 逐阶段审查闭环（2026-12-09，`34f84ace..027a8197`）**：
  - **Track 0（测量与门禁底座，`34f84ace`）**：建立 `scripts/bench-ffi-swift.sh` + `scripts/bench-ffi-swift-driver.swift`（Swift `-O` 静态链接 `libmacidea_core.a`，`N ≥ 100` 真实 `p50/p95/p99` + SHA-256 指纹）与确定性分桶代码量校验脚本 `scripts/verify-loc-manifest.py`；并在本轮完整接入 `scripts/bench-integration-baseline.mjs` 回归比较引擎（支持整体基线和 `--compare-only` 独立对比）。
  - **Track 1（零风险构建与启动/热路径优化，`e4226536`）**：官方原生插件 Release 编译启用 `-O -whole-module-optimization`（5 个插件总 Mach-O 体积 `1,881,744 → 1,436,656 B`，**-23.7%**）；启动验签改为缓存宿主 `SecStaticCode` + 并发实时校验 5 个 bundle + sidecar 延迟至首次启动校验（**`20.6355 → 2.7381 ms`，`7.54×`**，零签名结果持久化缓存）；`refreshCodeVision` 支持任务取消防回写；`appmodel.relay` 在微任务内合并高频重绘通知。
  - **Track 2 / ADR-8（数据库常驻 `--serve` + `macidea-db-common`，`074e7bc0`）**：抽取共享 crate `rust/macidea-db-common/`（去重 `-608` 行）；新增可复用 `MacPersistentNDJSONSession` 并将 `DatabaseSidecarService` 接入 `--serve` 常驻 NDJSON 通道（支持请求取消、崩溃退避与关闭竞态串行化），Swift 端到端 SQLite 查询 **`83.8867 → 0.2363 ms`（`355×`）**。
  - **Track 2 / ADR-9（HTTP 常驻 `--serve` v2 + 零 TOCTOU PID 验签，`5d8c5d7c`）**：`macidea-http-sidecar` 支持 v2 `--serve` 常驻多路复用 worker（单连接并发请求、精确按 `operationID` 取消、空闲超时自动回收）；`MacPluginSidecarService` 启动后立即对存活子进程 PID 执行 `SecCodeCopyGuestWithAttributes` + `proc_pidpath` 校验，消除路径替换 TOCTOU 窗口，Swift 端到端请求 **`94.7203 → 0.1060 ms`（`894×` vs Track 0 / `867×` 同 HEAD）**。
  - **Track 2 / ADR-10（增量二进制 FFI ABI v2 + 版本化 Rope 句柄，`5c6486ec`）**：新增 `rust/macidea-core/include/macidea_core_v2.h`、`shared/fixtures/ffi/abi-v2-layout.json`、`doc_handle.rs`、`ffi_v2.rs` 与 `RustCoreV2Bridge.swift`（严格向后兼容 v1 JSON ABI，带 `abi_major == 2` + 能力位掩码门控、单句柄 20 MiB / 全局 256 MiB 上限与 `deinit` RAII 释放）；`RustCoreBridge.editorLineEdit` 已默认走 v2 无状态二进制路径（**`175×`**）；有状态 Rope 句柄实现 **`v2.doc_line_edit` `9,420×`**、**`v2.doc_diff_against_base` `1,728×`**、**`v2.doc_fold_regions_warm` `443×`**。
  - **Track 2 结构去重与 LSP 背压推送泵（`5f43bbaf` / `027a8197`）**：拆分 `rust/macidea-core/src/runtime/dispatcher.rs`（`DispatchContext` 覆盖 123 命令分支）、统一 `MacIDEACoreContracts/Diff/DiffPairing.swift` 与共享 `SyntaxHighlightingLineScan`（净减 `-1,753` 行）；`LanguageServerRuntimeSession` 从 10–50 ms `lsp.pollEvents` 轮询切换为单在途批次、需求驱动的背压 `lsp.waitEvents`（`Condvar` 唤醒，支持 `cancelOperationID` 有界停止与非取消错误显式透传，实机 `gopls` 集成测试 `0.374s` 全通过且零残留子进程）。

### 3.2 Codex CLI 逐阶段独立审查结果汇总（Track 1 → Track 2）

每个阶段提交前均独立执行 `codex review --uncommitted -c model="codex-auto-review"`，并反复迭代至 **0 P0 / 0 P1** 才合入 `main`：

| 阶段 / 提交 | Codex CLI 审查发现与关键拦截项 | 落地修复与终审状态 |
| --- | --- | --- |
| **Track 1（`e4226536`）** | 核查启动验签安全性与 `refreshCodeVision` 取消竞态 | 保持零签名缓存、保留 sidecar 路径穿越/软链校验、补齐并发扫描与取消单测 → **0 P0 / 0 P1** |
| **ADR-8（`074e7bc0`）** | 拦截 `shutdown()` 与 `startPersistentDatabaseSession()` 并发启动竞态；确认毒化/取消连接回收 | 增加 `draining`/`terminated` 终态门控与 `shutdownRacingSessionStartup` 确定性测试 → **0 P0 / 0 P1** |
| **ADR-9（`5d8c5d7c`）** | 拦截 HTTP sidecar 启动路径 TOCTOU 与在途 `Task.cancel()` 丢失边界 | 切换为 spawn 后实时 PID `SecCodeCopyGuestWithAttributes` 验签 + 取消令牌跨提交传递 + 真实回环阻塞取消单测 → **0 P0 / 0 P1** |
| **ADR-10（`5c6486ec`）** | R1 检出 2 个 `[P1]` + 1 个 `[P2]`：Swift 递归 `withUnsafeBufferPointer` 栈风险、缺少 ABI 主版本/能力位校验、文档句柄总内存缺上限 | 改为扁平连续 `[UInt8]` 缓冲、补齐 `abi_major == 2` + 能力位门控、施加 `20 MiB / 256 MiB` 严格内存预算并优化增量 Diff（`42.89 → 0.0827 ms`）与无状态行编辑（`2.04 → 0.0430 ms`） → **R2 0 P0 / 0 P1** |
| **结构去重（`5f43bbaf`）** | 核查 123 分支 `DispatchContext` 路由与 Diff/高亮共享抽象，修复 12 处未使用重导出告警 | 仅测试可见符号加 `#[cfg(test)]`，全 6 crate 零 warning → **Codex 无可操作缺陷** |
| **LSP `waitEvents`（`027a8197`）** | R1 检出 `[P1]` 无界 `AsyncStream.makeStream()` 缓冲风险；R2 检出 `[P2]` 非取消等待错误被折叠为 `.sessionEnded` | 改为需求驱动单在途 `withTaskCancellationHandler` + `withCheckedContinuation` 独立原生等待队列，显式透传 `.failed(LanguageServerRuntimeFailure)` 并补突发背压与失败透传单测 → **0 P0 / 0 P1** |

> **代码量账本（实事求是，Track 0 `34f84ace` → `027a8197`）**：
> 第一方生产代码从 `288,986` 行变为 `293,014` 行（**净 `+4,028` 行 / `+1.39%`**，由 **删除 `-3,530` 行重复代码** 与 **新增 `+7,558` 行增量 FFI v2 + 常驻 sidecar + LSP 推送泵** 抵消构成）；测试代码 `+2,543` 行（`106,505 → 109,048`）。本轮优先交付了百倍至九千倍级热路径性能与架构底座，深度 `-35%～-50%` 代码库减重列入下一阶段独立波次推进（见 §3.3）。

### 3.3 后续演进清单（Todo）

| 优先级 | 方向 | 目标与说明 |
| --- | --- | --- |
| **P1** | **将 `RustCoreV2DocumentHandle` 有状态句柄接入编辑器与 Diff 视图** | 当前 `editorLineEdit` 已默认走无状态 FFI v2（`175×`）；下一步由 `EditorDocument` 持有 `RustCoreV2DocumentHandle` 并在 `CodeEditorView` / `DiffReviewView` / 折叠刷新链路直接调用有状态 v2 接口，在真实 UI 编辑与 Diff 中释放端到端 `443×–9,420×` 收益 |
| **P1** | **代码库深度减重与巨型文件收敛（目标 1P 生产代码 -35%～-50%）** | 在保持 100% 功能与测试通过前提下，按波次治理体量最大的核心文件：`CodeEditorView.swift`（10,935 行）、`macidea-db-sidecar/main.rs`（6,446 行）、`GitFeatureModel.swift`（3,863 行）、`RustCoreBridge.swift`（3,771 行）等；待上层全部迁移至 FFI v2 后有序下线冗余 JSON v1 桥接胶水，并通过 `scripts/verify-loc-manifest.py` 逐波次实证验收 |
| **P2** | **主二进制体积裁剪** | 移除不再面向 Java 生态打包的 `tree-sitter-java` 与未用 `syntect` 语法转储，进一步压低 `Contents/MacOS/MacIDEA` 体积 |
| **P3** | **超大型双栏 Diff 视图 AppKit 虚拟化与测试环境跟进** | 按需为超大型双栏 Diff 引入 AppKit 虚拟化列表；并在 macOS 27.0 beta 稳定后复验 `StableRollbackTests` 的 `hdiutil` 夹具耗时 |

---

## 4. 暂缓与显式不做（保持轻量边界）

- **暂缓引入多 Worker Tree-sitter / 替换 `NSTextView`（Monaco）**：当前单趟词法状态机 + LSP `semanticTokens/full` + 内存预算 Warm Tab Pool + Rust `memmap2`/`ropey` 虚拟化视图足以在极低内存下兼顾日常编码与百兆/GB 级大文件浏览。
- **已落地并保持按需/默认关闭控制的内联 AI 能力（v0.4.0）**：编辑器内联 `⌘K` 流式编辑、`@file`/`@symbol`/`@git` 上下文芯片、可选 Ghost Text（默认关闭防打扰）及本机回环 IDE MCP Server / 外部 MCP 客户端均已按需集成（`edfc3737`），不增加空载常驻内存与子进程。
- **保留现有 `MacRuntimeLocator` 标准路径探测**：仅探测通用 `GOROOT`/`GOPATH` 与 `.venv`/系统路径，并优先尊重用户进程/Shell 环境。
