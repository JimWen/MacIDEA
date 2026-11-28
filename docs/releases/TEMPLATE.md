<!--
复用方式：复制为 v<version>.md，替换 {version}、{previous_version} 和正文占位符，再删除本注释。
以“新功能 → 改进 → 修复”为固定分类顺序；删除没有内容的分类，中英文保持一致。
每条只写一个用户可感知的变化、一个短句、一行 Markdown，不嵌套列表。
建议中文约 40 字以内、英文约 20 词以内；不列内部类名、实现机制、测试数量或原始提交列表。
保留双语下载、升级、可信来源 Gatekeeper 提示和版本对比；链接与兼容性必须逐版核实。
发布标题使用 MacIDEA v<version>。
-->

## 中文

{一句话概括本次更新对用户的帮助。}

### 下载

- [项目主页](https://github.com/JimWen/MacIDEA)
- [macOS Apple Silicon (arm64)](https://github.com/JimWen/MacIDEA/releases/download/v{version}/MacIDEA-{version}-arm64.dmg)
- [macOS Intel (x86_64)](https://github.com/JimWen/MacIDEA/releases/download/v{version}/MacIDEA-{version}-x86_64.dmg)
- [全部下载文件](https://github.com/JimWen/MacIDEA/releases/tag/v{version})

### 重点更新

本次更新内容如下。

#### ✨ 新功能

- {一句短句描述用户可感知的变化。}

#### ⚡ 改进

- {一句短句描述用户可感知的变化。}

#### 🛠 修复

- {一句短句描述用户可感知的变化。}

### 升级说明

- macOS：打开对应架构的 DMG，将 MacIDEA.app 拖入“应用程序”。
- Homebrew：新版配方更新后，运行 `brew update && brew upgrade --cask macidea`。

### 兼容性与已知问题

- 需要 macOS 13 (Ventura) 或更高版本，提供 Apple Silicon (`arm64`) 与 Intel (`x86_64`) 两个架构包。

如果 macOS 提示无法打开 MacIDEA.app，请在“应用程序”中按住 Control 点按应用并选择“打开”；如果仍被阻止，可在终端执行 `xattr -dr com.apple.quarantine /Applications/MacIDEA.app`。仅对可信来源的应用使用。

[查看完整变更](https://github.com/JimWen/MacIDEA/compare/v{previous_version}...v{version})

---

## English

{Short user-facing release summary.}

### Downloads

- [Project homepage](https://github.com/JimWen/MacIDEA)
- [macOS Apple Silicon (arm64)](https://github.com/JimWen/MacIDEA/releases/download/v{version}/MacIDEA-{version}-arm64.dmg)
- [macOS Intel (x86_64)](https://github.com/JimWen/MacIDEA/releases/download/v{version}/MacIDEA-{version}-x86_64.dmg)
- [All downloads](https://github.com/JimWen/MacIDEA/releases/tag/v{version})

### Highlights

Changes are grouped below.

#### ✨ New features

- {One short sentence describing a user-visible change.}

#### ⚡ Improvements

- {One short sentence describing a user-visible change.}

#### 🛠 Fixes

- {One short sentence describing a user-visible change.}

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
