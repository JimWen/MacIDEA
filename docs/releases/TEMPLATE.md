<!--
复用方式：复制为 v<version>.md，替换 {version}、{previous_version} 和正文占位符，再删除本注释。
固定结构：先在“本版本目标 / Release Goal”交代本次发布的核心目标与要解决的问题，再在“重点更新 / Highlights”下按“功能新增 → 功能增强 → 问题修复”固定顺序分类说明（仅当某分类确实为空时省略，且中英文分类保持完全一致）。
每条只写一个用户可感知的变化、一个短句、一行 Markdown，不嵌套列表。
建议中文约 40 字以内、英文约 20 词以内；不列内部类名、实现机制、测试数量或原始提交列表。
保留双语下载、升级、可信来源 Gatekeeper 提示和版本对比；链接与兼容性必须逐版核实。
发布标题使用 MacIDEA v<version>；同步更新 macos/Resources/Info.plist 中的 CFBundleShortVersionString、CFBundleVersion 与 MacIDEAReleaseDate。
-->

## 中文

{一句话概括 MacIDEA v{version} 正式发布与核心定位。}

### 本版本目标

{用 1–2 句清晰交代本版本的核心目标、重点聚焦方向以及面向用户解决的关键问题。}

### 下载

- [项目主页](https://github.com/JimWen/MacIDEA)
- [macOS Apple Silicon (arm64)](https://github.com/JimWen/MacIDEA/releases/download/v{version}/MacIDEA-{version}-arm64.dmg)
- [macOS Intel (x86_64)](https://github.com/JimWen/MacIDEA/releases/download/v{version}/MacIDEA-{version}-x86_64.dmg)
- [全部下载文件](https://github.com/JimWen/MacIDEA/releases/tag/v{version})

### 重点更新

围绕上述版本目标，本次更新按功能新增、功能增强与问题修复分项说明：

#### ✨ 功能新增

- {一句短句描述用户可感知的新增功能。}

#### ⚡ 功能增强

- {一句短句描述用户可感知的功能或性能增强。}

#### 🛠 问题修复

- {一句短句描述用户可感知的缺陷修复。}

### 升级说明

- macOS：打开对应架构的 DMG，将 MacIDEA.app 拖入“应用程序”。
- Homebrew：新版配方更新后，运行 `brew update && brew upgrade --cask macidea`。

### 兼容性与已知问题

- 需要 macOS 13 (Ventura) 或更高版本，提供 Apple Silicon (`arm64`) 与 Intel (`x86_64`) 两个架构包。

如果 macOS 提示无法打开 MacIDEA.app，请在“应用程序”中按住 Control 点按应用并选择“打开”；如果仍被阻止，可在终端执行 `xattr -dr com.apple.quarantine /Applications/MacIDEA.app`。仅对可信来源的应用使用。

[查看完整变更](https://github.com/JimWen/MacIDEA/compare/v{previous_version}...v{version})

---

## English

{Short user-facing summary of MacIDEA v{version}.}

### Release Goal

{Clearly state the primary objectives of this release and the user problems it targets in 1–2 sentences.}

### Downloads

- [Project homepage](https://github.com/JimWen/MacIDEA)
- [macOS Apple Silicon (arm64)](https://github.com/JimWen/MacIDEA/releases/download/v{version}/MacIDEA-{version}-arm64.dmg)
- [macOS Intel (x86_64)](https://github.com/JimWen/MacIDEA/releases/download/v{version}/MacIDEA-{version}-x86_64.dmg)
- [All downloads](https://github.com/JimWen/MacIDEA/releases/tag/v{version})

### Highlights

Grouped by new features, enhancements, and bug fixes around the release goal above:

#### ✨ New Features

- {One short sentence describing a user-visible new feature.}

#### ⚡ Enhancements

- {One short sentence describing a user-visible enhancement or performance improvement.}

#### 🛠 Bug Fixes

- {One short sentence describing a user-visible bug fix.}

### Upgrade instructions

- macOS: open the DMG for your architecture and drag MacIDEA.app to Applications.
- Homebrew: run `brew update && brew upgrade --cask macidea` after the cask update is available.

### Compatibility and known issues

- Requires macOS 13 (Ventura) or later, with separate Apple Silicon (`arm64`) and Intel (`x86_64`) disk images.

If macOS says it cannot open MacIDEA.app, Control-click it in Applications and choose Open. If it is still blocked, run `xattr -dr com.apple.quarantine /Applications/MacIDEA.app` in Terminal. Use this only for an app from a source you trust.

[Full changelog](https://github.com/JimWen/MacIDEA/compare/v{previous_version}...v{version})

### 🙌 感谢贡献者

{Verified GitHub contributor links.}

### 🙌 Contributors

{Verified GitHub contributor links.}
