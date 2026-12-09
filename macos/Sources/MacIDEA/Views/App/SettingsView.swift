import Combine
import SwiftUI
import MacIDEACoreContracts
import MacIDEAGitModule
import MacIDEAModuleAPI

@MainActor
final class SettingsViewState: ObservableObject {
    @Published var selection: SettingsCategory
    @Published var searchQuery = ""
    /// All top-level settings groups start collapsed by default (GoLand-aligned compact tree).
    @Published var expandedGroups: Set<SettingsCategory.SectionGroup> = []
    /// All expandable parent categories (e.g. `Editor › General`) start collapsed by default.
    @Published var expandedParents: Set<SettingsCategory> = []
    @Published var hiddenDirectoriesDraft = ""
    @Published var hiddenFilePatternsDraft = ""
    @Published var aiAPIKeyDraft = ""
    @Published var isFormatPickerPresented = false
    @Published var detectedTerminalShells: [String] = []
    @Published var colorSchemeImportFeedback: String?
    @Published var colorSchemeImportIsError = false

    init(initialCategory: SettingsCategory) {
        selection = initialCategory
    }

    func collapseAll() {
        expandedGroups.removeAll()
        expandedParents.removeAll()
    }
}

extension SettingsCategory {
    /// Bilingual (English + Simplified Chinese) search keywords for every settings page
    /// so users can locate any option regardless of active interface language.
    var searchTerms: [String] {
        switch self {
        case .general:
            [
                "General", "Appearance", "Appearance & Behavior", "Theme", "Color theme", "UI Theme",
                "Islands Dark", "Islands Light", "Darcula", "IntelliJ Light", "High Contrast",
                "Sync with OS", "Appearance mode", "Compact Mode", "Workspace layout", "UI Options",
                "File tree row height", "Tool window bars", "Status bar", "Memory indicator",
                "Workbench background", "Background image", "Opacity",
                "Language", "Language & Region", "Interface language", "Language packs",
                "外观", "外观与行为", "外观和行为", "通用", "主题", "跟随系统", "紧凑模式", "工作区布局",
                "界面选项", "文件树行高", "工作台背景", "背景图片", "透明度", "语言", "语言和区域", "界面语言", "语言包"
            ]
        case .menusAndToolbars:
            [
                "Menus and Toolbars", "Appearance & Behavior", "Main Toolbar", "Toolbar", "Menu",
                "Git Branch switcher", "Run controls", "Debug controls", "Search Everywhere button",
                "Tool window bars", "Breadcrumbs", "Status Bar", "Status Bar Widgets", "Memory indicator",
                "FPS", "Frame rate", "Restore Toolbar Defaults",
                "菜单和工具栏", "菜单与工具栏", "主工具栏", "工具栏", "导航栏", "面包屑",
                "工具窗口栏", "状态栏", "状态栏组件", "内存指示器", "帧率", "恢复工具栏默认设置"
            ]
        case .systemSettings:
            [
                "System Settings", "Appearance & Behavior", "Projects", "Open projects in",
                "Files", "Auto-save", "Save changed files automatically", "Hidden paths",
                "Hidden directories", "File patterns", "Logs", "Log directory",
                "系统设置", "外观与行为", "项目", "打开项目", "文件", "自动保存",
                "隐藏路径", "隐藏目录", "文件模式", "日志", "日志目录"
            ]
        case .fileColors:
            [
                "File Colors", "Appearance & Behavior", "Scope colors", "Scope Highlighting",
                "Color rules", "Project tree colors", "Tab colors",
                "文件颜色", "外观与行为", "作用域颜色", "颜色规则", "标签颜色"
            ]
        case .notifications:
            [
                "Notifications", "Appearance & Behavior", "Balloon", "Toast", "Popup",
                "Do Not Disturb", "Severity", "Duration",
                "通知", "外观与行为", "气泡通知", "弹窗", "勿扰模式", "严重级别", "显示时长"
            ]
        case .keymap:
            [
                "Keymap", "Keyboard shortcuts", "Shortcuts", "Hotkeys", "Actions", "Bindings",
                "快捷键", "键盘快捷键", "按键映射", "操作"
            ]
        case .editor:
            [
                "Editor", "General", "Soft wrap", "Soft-wrap", "On Save", "Trailing spaces",
                "Final newline", "Line break", "Web", "HTML", "Browser popup", "Live reload",
                "编辑器", "常规", "通用", "软换行", "自动换行", "保存时", "尾随空格", "末尾换行",
                "网页", "浏览器浮层", "实时重载"
            ]
        case .editorAppearance:
            [
                "Editor", "General", "Appearance", "Line numbers", "Gutter icons", "Indent guides",
                "Current line", "Highlight current line", "Hard wrap", "Right margin", "Visual guides",
                "Whitespaces", "Show whitespaces", "Color swatches", "Code Vision",
                "编辑器", "常规", "外观", "行号", "边栏图标", "装订线图标", "缩进参考线", "缩进引导线",
                "当前行高亮", "右边界", "硬换行参考线", "空白字符", "空格点", "色块", "代码视窗"
            ]
        case .editorCodeFolding:
            [
                "Editor", "General", "Code Folding", "Folding", "Fold", "Collapse", "Expand",
                "Folding outline", "Fold by default", "Imports", "Comments", "Method bodies",
                "编辑器", "常规", "代码折叠", "折叠", "收缩", "展开", "折叠大纲", "默认折叠", "导入", "注释", "方法体"
            ]
        case .editorCodeCompletion:
            [
                "Editor", "General", "Code Completion", "Completion", "Autocomplete", "Suggestions",
                "Auto-popup", "Match case", "Case sensitivity", "Parameter info", "Signature help",
                "Quick documentation", "Hover", "Inline AI", "Ghost Text",
                "编辑器", "常规", "代码补全", "自动补全", "补全建议", "自动弹出", "区分大小写", "大小写匹配",
                "参数信息", "悬停文档", "快速文档", "内联 AI", "幽灵补全"
            ]
        case .editorTabs:
            [
                "Editor", "General", "Editor Tabs", "Tabs", "Single row", "Multiple rows",
                "Wrap into rows", "Tab layout", "File colors in tabs",
                "编辑器", "常规", "编辑器标签页", "标签页", "标签栏", "单行", "多行换行"
            ]
        case .editorInlayHints:
            [
                "Editor", "General", "Inlay Hints", "Hints", "Parameter names", "Type hints",
                "Code Vision", "Usages", "Git author",
                "编辑器", "常规", "内嵌提示", "提示", "参数名", "类型提示", "代码视窗", "引用数", "Git 作者"
            ]
        case .editorCodeEditing:
            [
                "Editor", "Code Editing", "Smart Keys", "Auto-close", "Brackets", "Quotes",
                "Auto-rename", "HTML tags", "JSX tags", "Smart Enter", "Smart indent",
                "Quick Documentation", "Format on save",
                "编辑器", "代码编辑", "智能按键", "自动闭合", "括号", "引号", "标签同步重命名",
                "智能换行", "智能缩进", "快速文档", "保存时格式化"
            ]
        case .editorFont:
            [
                "Editor", "Font", "Typography", "Font family", "JetBrains Mono", "Size", "Font size",
                "Line height", "Line spacing", "Ligatures", "Enable ligatures",
                "编辑器", "字体", "排版", "字族", "字号", "字体大小", "行高", "行距", "连字", "启用连字"
            ]
        case .colorScheme:
            [
                "Color Scheme", "Editor Color Scheme", "Editor", "Syntax", "Highlighting",
                "Import", "icls", "theme.json", "JetBrains", "Preview", "Dark scheme", "Light scheme",
                "配色方案", "配色", "编辑器配色方案", "语法高亮", "导入", "预览", "深色方案", "浅色方案"
            ]
        case .editorCodeStyle:
            [
                "Editor", "Code Style", "Tabs and Indents", "Use tab character", "Tab size", "Tab width",
                "Indent", "Spaces", "Hard wrap", "Right margin", "Formatting", "Format on save",
                "编辑器", "代码样式", "制表符和缩进", "使用制表符", "制表符宽度", "缩进", "空格",
                "硬换行", "右边界", "格式化", "保存时格式化"
            ]
        case .editorFileEncodings:
            [
                "Editor", "File Encodings", "Encoding", "Global Encoding", "UTF-8", "UTF-16",
                "BOM", "GB18030", "ISO-8859-1", "Line separator", "LF", "CRLF", "Line endings",
                "编辑器", "文件编码", "编码", "全局编码", "行分隔符", "换行符", "编码格式"
            ]
        case .editorFileTypes:
            [
                "Editor", "File Types", "Recognized File Types", "File associations", "File patterns",
                "Extensions", "Ignored Files and Folders",
                "编辑器", "文件类型", "已识别的文件类型", "文件关联", "扩展名", "忽略的文件和文件夹"
            ]
        case .plugins:
            [
                "Plugins", "Extensions", "Marketplace", "Installed", "Language Packs",
                "Install from Disk", "Enable", "Disable",
                "插件", "扩展", "已安装", "语言包", "从磁盘安装"
            ]
        case .git:
            [
                "Git", "Version Control", "VCS", "Git executable", "Credentials", "Credential helper",
                "Save local changes", "Stash", "Shelve", "Fetch", "Tags", "Submodules", "Prune",
                "Pull", "Push", "Rebase", "Commit identity", "Committer name", "Committer email",
                "Configuration scope", "user.name", "user.email",
                "版本控制", "凭据", "凭据助手", "保存本地更改", "本地更改保存方式",
                "拉取", "获取", "标签", "子模块", "清理", "推送", "变基",
                "提交身份", "提交者姓名", "提交者邮箱", "配置范围"
            ]
        case .actionsOnSave:
            [
                "Actions on Save", "Tools", "Reformat code", "Format on save", "Trailing spaces",
                "Final newline", "Autosave",
                "保存时的操作", "保存操作", "工具", "保存时格式化", "移除尾随空格", "末尾换行", "自动保存"
            ]
        case .terminal:
            [
                "Terminal", "Tools", "iTerm2", "Powerline", "Nerd Font", "Bright bold",
                "Shell", "Default shell", "zsh", "bash", "Terminal font", "Font family",
                "Font size", "Line height", "Fallback fonts", "History", "Scrollback",
                "Cursor", "Option as Meta", "Input and scrolling", "Scroll sensitivity",
                "Selection and links", "Copy on selection", "Detect links", "Arguments",
                "Working directory", "Environment variables", "Virtual environment", "venv",
                "终端", "工具", "终端字体", "字体", "字号", "行高", "回退字体",
                "历史", "回滚行数", "光标", "输入与滚动", "选择与链接", "选中复制",
                "链接检测", "参数", "工作目录", "环境变量", "虚拟环境"
            ]
        case .ai:
            [
                "AI Agent", "AI Agent & MCP", "AI & Commit", "Tools", "Agent Harness",
                "Antigravity", "agy", "Codex", "Claude", "Worktree", "Permission",
                "Supervised", "Plan", "Full Auto", "Reasoning effort", "Inline AI",
                "Ghost Text", "MCP", "MCP Server", "External MCP", "Bearer token", "Loopback",
                "AI 智能体", "AI 智能体与 MCP", "工具", "权限模式", "工作树", "推理强度",
                "内联 AI", "幽灵补全", "行内补全", "MCP 服务", "外部 MCP"
            ]
        case .aiProviders:
            [
                "AI Providers & Commit", "AI provider", "AI & Commit", "Tools", "Profile",
                "Provider name", "API protocol", "API URL", "Endpoint", "Model", "API key",
                "Token", "Proxy", "Commit", "Commit message", "Commit message generation",
                "Conventional commits", "Pull request", "PR description", "Markdown template",
                "AI 服务商与提交", "AI 服务商", "服务商", "配置档案", "接口协议", "API 地址",
                "模型", "API 密钥", "代理", "提交", "提交信息", "提交信息生成",
                "拉取请求", "PR 描述", "模板"
            ]
        case .lsp:
            [
                "LSP", "Language server", "Language Support", "Languages & Frameworks",
                "Lightweight", "Precision LSP", "Code Intelligence",
                "语言支持", "语言与框架", "语言服务器", "轻量模式", "精确 LSP", "代码智能"
            ]
        case .go:
            [
                "Go", "Golang", "Languages & Frameworks", "GOROOT", "GOPATH", "GOMODCACHE",
                "GOPROXY", "GOPRIVATE", "Proxy", "go.mod", "SDK", "gopls", "Toolchain", "External Libraries",
                "语言与框架", "Go 工具链", "外部库", "代理"
            ]
        case .rust:
            [
                "Rust", "Languages & Frameworks", "Cargo", "rustc", "rustup", "CARGO_HOME",
                "RUSTUP_TOOLCHAIN", "RUSTFLAGS", "sysroot", "rust-src", "Cargo.toml",
                "rust-analyzer", "Toolchain", "External Libraries",
                "语言与框架", "Rust 工具链", "标准库", "外部库"
            ]
        case .python:
            [
                "Python", "Languages & Frameworks", "Interpreter", "Virtual environment", "venv",
                "site-packages", "PYTHONPATH", "pyproject.toml", "requirements.txt",
                "basedpyright", "Language server", "External Libraries",
                "语言与框架", "Python 解释器", "虚拟环境", "外部库"
            ]
        case .updates:
            [
                "Updates", "Updates & Diagnostics", "Application version", "Update status",
                "Check for Updates", "Rollback", "GitHub Releases",
                "更新", "更新与诊断", "应用版本", "更新状态", "检查更新", "回滚"
            ]
        case .diagnostics:
            [
                "Diagnostics", "Updates & Diagnostics", "Diagnostic bundle", "Diagnostics bundle",
                "Export logs", "Bug report",
                "诊断", "更新与诊断", "诊断包", "导出日志", "问题报告"
            ]
        }
    }

    static func matchingCategories(
        for query: String,
        among available: [SettingsCategory],
        localeID: String = MacIDEALocalizationRuntime.shared.activeLocaleID
    ) -> [SettingsCategory] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return available }

        return available.filter { category in
            category.searchTerms.contains { term in
                if term.localizedCaseInsensitiveContains(trimmed) {
                    return true
                }
                let localized = MacIDEALocalizationRuntime.shared.translate(term, locale: localeID)
                return localized != term && localized.localizedCaseInsensitiveContains(trimmed)
            }
        }
    }
}

struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var accessibilityReduceMotion
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var updateChecker: UpdateChecker
    @ObservedObject var settings: AppSettings
    @ObservedObject var viewState: SettingsViewState
    @ObservedObject private var localizationCenter = MacIDEALocalizationCenter.shared
    let initialCategory: SettingsCategory
    private let onDismiss: (() -> Void)?

    init(
        settings: AppSettings,
        viewState: SettingsViewState,
        initialCategory: SettingsCategory = .general,
        onDismiss: (() -> Void)? = nil
    ) {
        self.settings = settings
        self.viewState = viewState
        self.initialCategory = initialCategory
        self.onDismiss = onDismiss
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                categories
                Rectangle().fill(MacIDEATheme.divider).frame(width: 1)
                content
            }
            Rectangle().fill(MacIDEATheme.divider).frame(height: 1)
            footer
        }
        .frame(minWidth: 860, minHeight: 580)
        .background {
            MacIDEATheme.settingsSurface
                .ignoresSafeArea()
        }
        .onAppear {
            syncVisibilityDrafts()
            model.refreshAIConfigurations()
            syncAIProviderDraft()
        }
        .onChange(of: settings.hiddenDirectoryNames) { _ in syncVisibilityDrafts() }
        .onChange(of: settings.hiddenFilePatterns) { _ in syncVisibilityDrafts() }
        .onChange(of: settings.commitMessageAI.activeProviderID) { _ in syncAIProviderDraft() }
        .onChange(of: initialCategory) { category in
            viewState.searchQuery = ""
            viewState.selection = category
        }
        .onChange(of: viewState.searchQuery) { _ in
            guard !filteredCategories.contains(viewState.selection),
                  let firstMatch = filteredCategories.first else { return }
            viewState.selection = firstMatch
        }
        .onChange(of: model.availableSettingsCategories) { categories in
            if !categories.contains(viewState.selection) { viewState.selection = .general }
        }
        .environment(\.locale, settings.language.locale)
    }

    // MARK: - Left Collapsible Navigation Tree (Default All Collapsed)

    private var trimmedSearchQuery: String {
        viewState.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func isGroupExpanded(_ group: SettingsCategory.SectionGroup) -> Bool {
        !trimmedSearchQuery.isEmpty || viewState.expandedGroups.contains(group)
    }

    private func toggleGroup(_ group: SettingsCategory.SectionGroup) {
        if viewState.expandedGroups.contains(group) {
            viewState.expandedGroups.remove(group)
        } else {
            viewState.expandedGroups.insert(group)
        }
    }

    private func isParentExpanded(_ parent: SettingsCategory) -> Bool {
        !trimmedSearchQuery.isEmpty || viewState.expandedParents.contains(parent)
    }

    private func toggleParent(_ parent: SettingsCategory) {
        if viewState.expandedParents.contains(parent) {
            viewState.expandedParents.remove(parent)
        } else {
            viewState.expandedParents.insert(parent)
        }
    }

    private func navigate(to category: SettingsCategory) {
        viewState.searchQuery = ""
        if category.sectionGroup.isCollapsibleGroup {
            viewState.expandedGroups.insert(category.sectionGroup)
        }
        if let parent = category.parentCategory {
            viewState.expandedParents.insert(parent)
        }
        viewState.selection = category
    }

    private func directRows(for group: SettingsCategory.SectionGroup, matching items: [SettingsCategory]) -> [SettingsCategory] {
        let matchingSet = Set(items)
        return model.availableSettingsCategories.filter { candidate in
            guard candidate.sectionGroup == group, candidate.parentCategory == nil else { return false }
            if matchingSet.contains(candidate) {
                return true
            }
            return candidate.childCategories.contains(where: { matchingSet.contains($0) })
        }
    }

    private var categories: some View {
        let matchingSet = Set(filteredCategories)
        return VStack(spacing: 0) {
            MacIDEASettingsSearchField("Search settings", text: $viewState.searchQuery)
                .padding(.horizontal, 10)
                .frame(height: MacIDEASettingsLayout.pageHeaderHeight)

            Rectangle().fill(MacIDEATheme.divider).frame(height: 1)

            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(SettingsCategory.SectionGroup.allCases) { group in
                        let items = filteredCategories.filter { $0.sectionGroup == group }
                        if !items.isEmpty {
                            if !group.isCollapsibleGroup {
                                ForEach(items) { category in
                                    categoryRow(category, depth: 0, showsProjectBadge: false)
                                }
                            } else {
                                if group == .updatesAndDiagnostics {
                                    Rectangle()
                                        .fill(MacIDEATheme.divider)
                                        .frame(height: 1)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 6)
                                }
                                groupHeaderButton(group)
                                if isGroupExpanded(group) {
                                    let topLevelItems = directRows(for: group, matching: items)
                                    ForEach(topLevelItems) { category in
                                        let visibleChildren = category.childCategories.filter { matchingSet.contains($0) }
                                        if !category.childCategories.isEmpty {
                                            parentCategoryRow(
                                                category,
                                                hasVisibleChildren: !visibleChildren.isEmpty
                                            )
                                            if !visibleChildren.isEmpty && isParentExpanded(category) {
                                                ForEach(visibleChildren) { child in
                                                    categoryRow(
                                                        child,
                                                        depth: 2,
                                                        showsProjectBadge: false
                                                    )
                                                }
                                            }
                                        } else {
                                            categoryRow(
                                                category,
                                                depth: 1,
                                                showsProjectBadge: category.languageProviderID != nil
                                            )
                                        }
                                    }
                                }
                            }
                        }
                    }

                    if filteredCategories.isEmpty {
                        VStack(spacing: 8) {
                            Image(systemName: "magnifyingglass")
                                .font(.system(size: 18, weight: .light))
                            Text("No settings found")
                                .font(.system(size: 12))
                        }
                        .foregroundStyle(MacIDEATheme.tertiaryText)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 28)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 8)
            }
            .macideaScrollViewChrome(alwaysShowVertical: true, usesCompactScrollers: true)
        }
        .frame(width: 248)
        .frame(maxHeight: .infinity)
        .background(MacIDEATheme.settingsSurface)
    }

    private func groupHeaderButton(_ group: SettingsCategory.SectionGroup) -> some View {
        let expanded = isGroupExpanded(group)
        let containsSelection = viewState.selection.sectionGroup == group
        return Button {
            toggleGroup(group)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(MacIDEATheme.tertiaryText)
                    .rotationEffect(.degrees(expanded ? 90 : 0))
                    .frame(width: 12)
                Text(LocalizedStringKey(group.rawValue))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(containsSelection ? MacIDEATheme.primaryText : MacIDEATheme.secondaryText)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if containsSelection && !expanded {
                    Circle()
                        .fill(MacIDEATheme.accent)
                        .frame(width: 5, height: 5)
                }
            }
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: 26)
            .macideaRowHover(cornerRadius: MacIDEATheme.Metrics.cornerRadius)
            .contentShape(Rectangle())
        }
        .buttonStyle(MacIDEATreeRowButtonStyle())
        .macideaPointer()
    }

    private func parentCategoryRow(
        _ category: SettingsCategory,
        hasVisibleChildren: Bool
    ) -> some View {
        let isSelected = viewState.selection == category
        let expanded = isParentExpanded(category)
        let containsSelectedChild = viewState.selection.parentCategory == category
        return HStack(spacing: 2) {
            Button {
                toggleParent(category)
            } label: {
                Image(systemName: "chevron.right")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(isSelected ? Color.white.opacity(0.85) : MacIDEATheme.tertiaryText)
                    .rotationEffect(.degrees(expanded ? 90 : 0))
                    .frame(width: 16, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .macideaPointer()
            .opacity(hasVisibleChildren ? 1 : 0)
            .disabled(!hasVisibleChildren)

            Button {
                viewState.selection = category
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: category.icon)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(isSelected ? Color.white : MacIDEATheme.secondaryText)
                        .frame(width: 16)
                    Text(LocalizedStringKey(category.displayTitle))
                        .font(.system(size: 12.5, weight: (isSelected || containsSelectedChild) ? .medium : .regular))
                        .foregroundStyle(isSelected ? Color.white : MacIDEATheme.primaryText)
                        .lineLimit(1)
                    Spacer(minLength: 6)
                    if containsSelectedChild && !expanded {
                        Circle()
                            .fill(MacIDEATheme.accent)
                            .frame(width: 5, height: 5)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: MacIDEATheme.Metrics.treeRowHeight)
                .contentShape(Rectangle())
            }
            .buttonStyle(MacIDEATreeRowButtonStyle())
            .macideaPointer()
        }
        .padding(.leading, 14)
        .padding(.trailing, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: MacIDEATheme.Metrics.treeRowHeight)
        .macideaRowHover(
            isActive: isSelected,
            cornerRadius: MacIDEATheme.Metrics.cornerRadius,
            activeBackground: MacIDEATheme.settingsSelection
        )
    }

    private func categoryRow(
        _ category: SettingsCategory,
        depth: Int,
        showsProjectBadge: Bool
    ) -> some View {
        let isSelected = viewState.selection == category
        let leadingPadding: CGFloat = switch depth {
        case 0: 10
        case 1: 26
        default: 42
        }
        return Button {
            viewState.selection = category
        } label: {
            HStack(spacing: 8) {
                Image(systemName: category.icon)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(isSelected ? Color.white : MacIDEATheme.secondaryText)
                    .frame(width: 16)
                Text(LocalizedStringKey(category.displayTitle))
                    .font(.system(size: 12.5, weight: isSelected ? .medium : .regular))
                    .foregroundStyle(isSelected ? Color.white : MacIDEATheme.primaryText)
                    .lineLimit(1)
                Spacer(minLength: 8)
                if showsProjectBadge {
                    Circle()
                        .fill(isSelected ? Color.white.opacity(0.85) : MacIDEATheme.accent)
                        .frame(width: 6, height: 6)
                }
            }
            .padding(.leading, leadingPadding)
            .padding(.trailing, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: MacIDEATheme.Metrics.treeRowHeight)
            .macideaRowHover(
                isActive: isSelected,
                cornerRadius: MacIDEATheme.Metrics.cornerRadius,
                activeBackground: MacIDEATheme.settingsSelection
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(MacIDEATreeRowButtonStyle())
        .macideaPointer()
    }

    private var filteredCategories: [SettingsCategory] {
        SettingsCategory.matchingCategories(
            for: viewState.searchQuery,
            among: model.availableSettingsCategories,
            localeID: settings.selectedLanguageID
        )
    }

    // MARK: - Detail Content Router

    @ViewBuilder
    private var content: some View {
        if filteredCategories.isEmpty {
            VStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 28, weight: .light))
                Text("No settings found")
                    .font(.system(size: 15, weight: .medium))
                Text("Try a different search term.")
                    .font(MacIDEATheme.smallFont)
            }
            .foregroundStyle(MacIDEATheme.secondaryText)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            switch viewState.selection {
            case .general:
                appearanceSettingsPage
            case .menusAndToolbars:
                MenusAndToolbarsSettingsPageView(
                    settings: settings,
                    onNavigate: { navigate(to: $0) }
                )
            case .systemSettings:
                systemSettingsPage
            case .fileColors:
                FileColorsSettingsPageView(settings: settings)
            case .notifications:
                NotificationsSettingsPageView(settings: settings)
            case .keymap:
                KeyboardShortcutSettingsView(
                    feature: model.keyboardShortcutFeature,
                    language: settings.language
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .editor:
                EditorGeneralSettingsPageView(
                    settings: settings,
                    onNavigate: { navigate(to: $0) }
                )
            case .editorAppearance:
                EditorAppearanceSettingsPageView(settings: settings)
            case .editorCodeFolding:
                EditorCodeFoldingSettingsPageView(settings: settings)
            case .editorCodeCompletion:
                EditorCodeCompletionSettingsPageView(
                    settings: settings,
                    onNavigate: { navigate(to: $0) }
                )
            case .editorTabs:
                EditorTabsSettingsPageView(settings: settings)
            case .editorInlayHints:
                EditorInlayHintsSettingsPageView(settings: settings)
            case .editorCodeEditing:
                EditorCodeEditingSettingsPageView(settings: settings)
            case .editorFont:
                EditorFontSettingsPageView(settings: settings)
            case .colorScheme:
                colorSchemeSettingsPage
            case .editorCodeStyle:
                EditorCodeStyleSettingsPageView(settings: settings)
            case .editorFileEncodings:
                EditorFileEncodingsSettingsPageView(settings: settings)
            case .editorFileTypes:
                EditorFileTypesSettingsPageView(
                    settings: settings,
                    onNavigate: { navigate(to: $0) }
                )
            case .plugins:
                PluginManagementView(embeddedInSettings: true)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .git:
                gitSettingsPage
            case .actionsOnSave:
                ActionsOnSaveSettingsPageView(settings: settings)
            case .terminal:
                terminalSettingsPage
            case .ai:
                aiAgentSettingsPage
            case .aiProviders:
                aiProvidersSettingsPage
            case .lsp:
                LSPControlCenterView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .go, .rust, .python:
                ProjectLanguageSettingsView(category: viewState.selection) {
                    closeSettings()
                    model.showRunConfigurationEditor()
                }
                .id(viewState.selection)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .updates:
                updatesSettingsPage
            case .diagnostics:
                diagnosticsSettingsPage
            }
        }
    }

    // MARK: - Appearance & Behavior › Appearance

    private var appearanceSettingsPage: some View {
        MacIDEASettingsPageContainer(
            title: "Appearance",
            parentTitle: "Appearance & Behavior"
        ) {
            MacIDEASettingsSection(
                "Theme",
                subtitle: "Choose an IDE UI theme independently from your Editor Color Scheme, or sync a light/dark pair with macOS."
            ) {
                let uiThemeSelection = Binding<AppColorTheme>(
                    get: { settings.colorTheme },
                    set: { settings.selectUITheme($0) }
                )

                MacIDEASettingsFormRow("UI Theme") {
                    MacIDEASettingsSelect(
                        selection: uiThemeSelection,
                        options: AppColorTheme.allCases,
                        width: 220,
                        accessibilityLabel: "UI Theme",
                        title: \AppColorTheme.title
                    )
                }

                uiThemeSwatchGrid

                MacIDEASettingsCheckbox(
                    isOn: $settings.syncThemeWithOS,
                    title: "Sync theme with OS"
                )

                if settings.syncThemeWithOS {
                    MacIDEASettingsFormRow("Preferred light theme") {
                        MacIDEASettingsSelect(
                            selection: $settings.preferredLightUITheme,
                            options: AppColorTheme.lightCapableThemes,
                            width: 220,
                            accessibilityLabel: "Preferred light theme",
                            title: \AppColorTheme.title
                        )
                    }
                    MacIDEASettingsFormRow("Preferred dark theme") {
                        MacIDEASettingsSelect(
                            selection: $settings.preferredDarkUITheme,
                            options: AppColorTheme.darkCapableThemes,
                            width: 220,
                            accessibilityLabel: "Preferred dark theme",
                            title: \AppColorTheme.title
                        )
                    }
                } else {
                    MacIDEASettingsFormRow("Appearance mode") {
                        MacIDEASettingsSegmentedControl(
                            selection: $settings.themePreference,
                            options: AppThemePreference.allCases,
                            width: 260,
                            title: \AppThemePreference.title
                        )
                    }
                }
            }

            MacIDEASettingsSection("UI Options") {
                MacIDEASettingsCheckbox(
                    isOn: $settings.compactModeEnabled,
                    title: "Compact mode (tighter toolbars, tabs, and tree rows)"
                )

                let layoutSelection = Binding<WorkbenchLayoutPreset>(
                    get: { settings.workbenchLayoutPreset },
                    set: { model.applyWorkbenchLayoutPreset($0) }
                )

                MacIDEASettingsFormRow("Workspace layout") {
                    MacIDEASettingsSelect(
                        selection: layoutSelection,
                        options: WorkbenchLayoutPreset.allCases,
                        width: 260,
                        accessibilityLabel: "Workspace layout",
                        title: \WorkbenchLayoutPreset.title
                    )
                }

                MacIDEASettingsFormRow("File tree row height") {
                    MacIDEASettingsStepper(
                        value: $settings.projectTreeRowHeight,
                        in: 20...32,
                        step: 1,
                        width: 136,
                        accessibilityLabel: "File tree row height",
                        title: { "\(Int($0)) pt" }
                    )
                }

                MacIDEASettingsCheckbox(
                    isOn: $settings.workbenchChromeVisibility.showToolWindowBars,
                    title: "Show tool window bars (left and right rails)"
                )
                MacIDEASettingsCheckbox(
                    isOn: $settings.workbenchChromeVisibility.showStatusBar,
                    title: "Show Status Bar"
                )
                MacIDEASettingsCheckbox(
                    isOn: $settings.workbenchChromeVisibility.showStatusBarMemoryIndicator,
                    title: "Show memory indicator in Status Bar"
                )
                MacIDEASettingsCheckbox(
                    isOn: $settings.workbenchChromeVisibility.showStatusBarFPSIndicator,
                    title: "Show frame rate (FPS) indicator in Status Bar"
                )

                HStack(spacing: 10) {
                    Button("Customize Menus and Toolbars…") {
                        navigate(to: .menusAndToolbars)
                    }
                    .buttonStyle(.link)
                    .font(MacIDEATheme.smallFont)
                    .macideaPointer()

                    Button("Configure File Colors…") {
                        navigate(to: .fileColors)
                    }
                    .buttonStyle(.link)
                    .font(MacIDEATheme.smallFont)
                    .macideaPointer()

                    Spacer(minLength: 0)
                }
            }

            MacIDEASettingsSection(
                "Workbench background",
                subtitle: "Shown across the entire workbench, including toolbars, project tree, editor, tabs, terminals, and status bar."
            ) {
                MacIDEASettingsFormRow("Background image") {
                    HStack(spacing: 10) {
                        Text(model.workbenchBackgroundFeature.displayName ?? MacIDEASettingsLocalization.localizedString("No background image selected"))
                            .font(.system(size: 12.5))
                            .foregroundStyle(
                                model.workbenchBackgroundFeature.displayName != nil
                                    ? MacIDEATheme.primaryText
                                    : MacIDEATheme.secondaryText
                            )
                            .lineLimit(1)
                            .truncationMode(.middle)

                        Spacer(minLength: 8)

                        Button("Choose Image…") {
                            model.workbenchBackgroundFeature.chooseCustomImage()
                        }
                        .buttonStyle(MacIDEASecondaryButtonStyle())

                        if settings.hasConfiguredWorkbenchBackground {
                            Button("Remove") {
                                model.workbenchBackgroundFeature.clear()
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(MacIDEATheme.accent)
                            .macideaPointer()
                        }
                    }
                }

                if let error = model.workbenchBackgroundFeature.imageError {
                    HStack(spacing: 8) {
                        Label {
                            Text(LocalizedStringKey(error))
                        } icon: {
                            Image(systemName: "exclamationmark.triangle.fill")
                        }
                        .font(MacIDEATheme.smallFont)
                        .foregroundStyle(MacIDEATheme.warning)
                        .fixedSize(horizontal: false, vertical: true)

                        Spacer(minLength: 8)

                        Button("Retry") {
                            model.workbenchBackgroundFeature.retry()
                        }
                        .buttonStyle(.link)
                        .font(MacIDEATheme.smallFont)
                        .macideaPointer()
                    }
                }

                if settings.hasConfiguredWorkbenchBackground {
                    MacIDEASettingsFormRow("Opacity") {
                        HStack(spacing: 10) {
                            Slider(value: $settings.workbenchBackgroundOpacity, in: 0.05...1.0, step: 0.01)
                                .frame(width: 200)
                            Text(verbatim: "\(Int((settings.workbenchBackgroundOpacity * 100).rounded()))%")
                                .font(.system(size: 12, design: .monospaced))
                                .foregroundStyle(MacIDEATheme.secondaryText)
                                .monospacedDigit()
                                .frame(width: 40, alignment: .trailing)
                        }
                    }
                }
            }

            MacIDEASettingsSection("Language & Region") {
                let packs = localizationCenter.availableLanguages
                let effectiveSelection = Binding<String>(
                    get: {
                        if packs.contains(where: { $0.locale == settings.selectedLanguageID }) {
                            return settings.selectedLanguageID
                        }
                        return AvailableLanguagePack.builtInEnglish.locale
                    },
                    set: { newValue in
                        settings.selectedLanguageID = newValue
                    }
                )

                MacIDEASettingsFormRow(
                    "Interface language",
                    helpText: "The interface language changes immediately. English is the default."
                ) {
                    HStack(spacing: 10) {
                        MacIDEASettingsSelect(
                            selection: effectiveSelection,
                            options: packs.map(\.locale),
                            width: 240,
                            accessibilityLabel: "Language",
                            title: { locale in
                                packs.first(where: { $0.locale == locale })?.displayName ?? locale
                            }
                        )
                        Button("Manage Language Packs…") {
                            navigate(to: .plugins)
                        }
                        .buttonStyle(.link)
                        .font(MacIDEATheme.smallFont)
                        .macideaPointer()
                    }
                }

                if packs.count <= 1 {
                    Text("No language pack plugins enabled. Install or enable a language pack in Plugins to switch UI language.")
                        .font(MacIDEATheme.smallFont)
                        .foregroundStyle(MacIDEATheme.tertiaryText)
                        .padding(.leading, MacIDEASettingsLayout.formControlLeadingOffset)
                }
            }
        }
    }

    // MARK: - Appearance & Behavior › System Settings

    private var systemSettingsPage: some View {
        MacIDEASettingsPageContainer(
            title: "System Settings",
            parentTitle: "Appearance & Behavior"
        ) {
            MacIDEASettingsSection("Projects") {
                MacIDEASettingsFormRow(
                    "Open projects in",
                    helpText: "New projects open as tabs by default. Drag a project tab out to create a separate window, or use Window → Merge All Project Windows to combine them again."
                ) {
                    MacIDEASettingsSelect(
                        selection: $settings.projectOpenBehavior,
                        options: ProjectOpenBehavior.allCases,
                        width: 240,
                        accessibilityLabel: "Open projects in",
                        title: \ProjectOpenBehavior.title
                    )
                }
            }

            MacIDEASettingsSection("Files") {
                MacIDEASettingsCheckbox(
                    isOn: $settings.autoSave,
                    title: "Save changed files automatically"
                )
                if settings.autoSave {
                    MacIDEASettingsFormRow("Save after") {
                        MacIDEASettingsSelect(
                            selection: $settings.autoSaveDelay,
                            options: [0.5, 1.5, 3.0],
                            width: 160,
                            accessibilityLabel: "Save after",
                            title: autoSaveDelayTitle
                        )
                    }
                }
            }

            MacIDEASettingsSection(
                "Hidden paths",
                subtitle: "One entry per line. Directory names hide matching folders; file entries support * and ?."
            ) {
                MacIDEASettingsFormRow("Directories") {
                    TextEditor(text: $viewState.hiddenDirectoriesDraft)
                        .font(.system(size: 12, design: .monospaced))
                        .frame(height: 66)
                        .padding(5)
                        .macideaRoundedControlBackground(MacIDEATheme.inputBackground)
                        .overlay {
                            RoundedRectangle(cornerRadius: MacIDEATheme.Metrics.controlCornerRadius)
                                .stroke(MacIDEATheme.inputBorder, lineWidth: 1)
                        }
                }

                MacIDEASettingsFormRow("File patterns") {
                    TextEditor(text: $viewState.hiddenFilePatternsDraft)
                        .font(.system(size: 12, design: .monospaced))
                        .frame(height: 52)
                        .padding(5)
                        .macideaRoundedControlBackground(MacIDEATheme.inputBackground)
                        .overlay {
                            RoundedRectangle(cornerRadius: MacIDEATheme.Metrics.controlCornerRadius)
                                .stroke(MacIDEATheme.inputBorder, lineWidth: 1)
                        }
                }

                HStack {
                    Spacer()
                    Button("Apply") { applyVisibilityDrafts() }
                        .buttonStyle(MacIDEAPrimaryButtonStyle(
                            backgroundColor: MacIDEATheme.settingsPrimaryAction,
                            restingOpacity: 1
                        ))
                }
            }

            MacIDEASettingsSection("Logs") {
                MacIDEASettingsFormRow("Log directory") {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            Text(verbatim: settings.logDirectory.path)
                                .font(.system(size: 12, design: .monospaced))
                                .foregroundStyle(MacIDEATheme.primaryText)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .textSelection(.enabled)
                                .help(settings.logDirectory.path)
                                .padding(.horizontal, 9)
                                .frame(maxWidth: .infinity, minHeight: 30, maxHeight: 30, alignment: .leading)
                                .macideaRoundedControlBackground(MacIDEATheme.inputBackground)
                                .overlay {
                                    RoundedRectangle(cornerRadius: MacIDEATheme.Metrics.controlCornerRadius)
                                        .stroke(MacIDEATheme.inputBorder, lineWidth: 1)
                                }

                            Button {
                                guard let directory = model.platformUI.chooseDirectory(
                                    title: "Choose Log Directory",
                                    prompt: "Choose"
                                ) else { return }
                                settings.setCustomLogDirectory(directory)
                            } label: {
                                Image(systemName: "folder")
                            }
                            .macideaIconButton()
                            .help("Choose Directory")

                            if settings.customLogDirectory != nil {
                                Button("Restore Default") {
                                    settings.setCustomLogDirectory(nil)
                                }
                                .buttonStyle(MacIDEASecondaryButtonStyle())
                            }
                        }

                        HStack(spacing: 6) {
                            Text("Default directory")
                                .foregroundStyle(MacIDEATheme.secondaryText)
                            Text(verbatim: settings.defaultLogDirectory.path)
                                .foregroundStyle(MacIDEATheme.tertiaryText)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .textSelection(.enabled)
                                .help(settings.defaultLogDirectory.path)
                        }
                        .font(MacIDEATheme.smallFont)
                    }
                }
            }
        }
    }

    // MARK: - Editor › Color Scheme

    private var colorSchemeSettingsPage: some View {
        let options = settings.availableEditorColorSchemeOptions
        let optionIDs = options.map(\.id)
        let titleByID = Dictionary(uniqueKeysWithValues: options.map { ($0.id, $0.title) })
        let activeScheme = settings.resolvedEditorColorScheme(isDark: colorScheme == .dark)
        let isSelectedImported = !activeScheme.isBuiltIn && settings.editorColorSchemeID == activeScheme.id

        return MacIDEASettingsPageContainer(
            title: "Color Scheme",
            breadcrumbTrail: SettingsCategory.colorScheme.breadcrumbTrail
        ) {
            MacIDEASettingsSection(
                "Editor color scheme",
                subtitle: "Pair any Editor Color Scheme with any UI Theme, or choose Follow UI Theme to match automatically."
            ) {
                MacIDEASettingsFormRow("Scheme") {
                    HStack(spacing: 10) {
                        MacIDEASettingsSelect(
                            selection: $settings.editorColorSchemeID,
                            options: optionIDs,
                            width: 260,
                            accessibilityLabel: "Editor color scheme",
                            title: { titleByID[$0] ?? $0 }
                        )

                        Text(LocalizedStringKey(activeScheme.isDark ? "Dark scheme" : "Light scheme"))
                            .font(.system(size: 11.5))
                            .foregroundStyle(MacIDEATheme.secondaryText)
                    }
                }

                MacIDEASettingsFormRow("JetBrains import") {
                    HStack(spacing: 10) {
                        Button("Import .icls / .theme.json…") {
                            importJetBrainsColorScheme()
                        }
                        .buttonStyle(MacIDEASecondaryButtonStyle())

                        if isSelectedImported {
                            Button("Remove") {
                                settings.removeImportedEditorColorScheme(id: activeScheme.id)
                                viewState.colorSchemeImportFeedback = nil
                            }
                            .buttonStyle(.plain)
                            .font(.system(size: 12))
                            .foregroundStyle(MacIDEATheme.error)
                            .macideaPointer()
                        }
                    }
                }

                if let feedback = viewState.colorSchemeImportFeedback {
                    Text(verbatim: feedback)
                        .font(MacIDEATheme.smallFont)
                        .foregroundStyle(viewState.colorSchemeImportIsError ? MacIDEATheme.error : MacIDEATheme.success)
                        .padding(.leading, MacIDEASettingsLayout.formControlLeadingOffset)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            MacIDEASettingsSection("Preview") {
                EditorColorSchemePreviewCard(
                    scheme: activeScheme,
                    fontFamily: settings.editorFontFamily,
                    fontSize: CGFloat(settings.editorFontSize),
                    lineHeightMultiple: settings.editorLineHeightMultiple,
                    enableLigatures: settings.editorFontLigatures
                )
                .id("\(settings.themeRevision)-\(settings.editorFontSize)-\(settings.editorLineHeightMultiple)-\(settings.editorFontLigatures)-\(settings.editorFontFamily ?? "")-\(colorScheme == .dark)")

                HStack {
                    Button("Customize Editor Font & Ligatures…") {
                        navigate(to: .editorFont)
                    }
                    .buttonStyle(.link)
                    .font(MacIDEATheme.smallFont)
                    .macideaPointer()
                    Spacer()
                }
            }
        }
    }

    // MARK: - Version Control › Git

    private var gitSettingsPage: some View {
        MacIDEASettingsPageContainer(
            title: "Git",
            parentTitle: "Version Control"
        ) {
            GitExecutionSettingsView(settings: settings)
            GitIdentitySettingsView()
        }
    }

    // MARK: - Tools › Terminal

    private var terminalSettingsPage: some View {
        MacIDEASettingsPageContainer(
            title: "Terminal",
            parentTitle: "Tools"
        ) {
            TerminalSettingsView(
                settings: settings,
                displayDiagnostics: model.terminalFeature?.displayDiagnostics ?? [],
                retryDisplay: model.retryTerminalDisplayConfiguration,
                onOpenAppearance: { navigate(to: .general) }
            )
        }
    }

    // MARK: - Tools › AI Agent & MCP

    private var aiAgentSettingsPage: some View {
        MacIDEASettingsPageContainer(
            title: "AI Agent & MCP",
            parentTitle: "Tools"
        ) {
            AIAgentSettingsSectionView(
                settings: settings,
                onOpenAIProviders: { navigate(to: .aiProviders) }
            )
        }
    }

    // MARK: - Tools › AI Providers & Commit

    private var aiProvidersSettingsPage: some View {
        MacIDEASettingsPageContainer(
            title: "AI Providers & Commit",
            parentTitle: "Tools"
        ) {
            MacIDEASettingsSection("AI provider") {
                if settings.commitMessageAI.providers.isEmpty {
                    HStack(spacing: 10) {
                        Text("No AI provider is configured yet.")
                            .foregroundStyle(MacIDEATheme.secondaryText)
                        Spacer(minLength: 8)
                        Button("Add Provider") {
                            settings.addCommitMessageProvider()
                            syncAIProviderDraft()
                        }
                        .buttonStyle(MacIDEASecondaryButtonStyle())
                    }
                } else {
                    MacIDEASettingsFormRow("Profile") {
                        HStack(spacing: 8) {
                            MacIDEASettingsSelect(
                                selection: Binding(
                                    get: { settings.commitMessageAI.activeProviderID ?? settings.commitMessageAI.providers[0].id },
                                    set: { settings.selectCommitMessageProvider($0) }
                                ),
                                options: settings.commitMessageAI.providers.map(\.id),
                                width: 240,
                                accessibilityLabel: "Profile",
                                title: providerTitle
                            )

                            Button("Add Provider") {
                                settings.addCommitMessageProvider()
                                syncAIProviderDraft()
                            }
                            .buttonStyle(MacIDEASecondaryButtonStyle())

                            Button("Remove") {
                                settings.removeActiveCommitMessageProvider()
                                syncAIProviderDraft()
                            }
                            .buttonStyle(MacIDEASecondaryButtonStyle())
                            .disabled(settings.activeCommitMessageProvider == nil)
                        }
                    }
                }

                if settings.activeCommitMessageProvider != nil {
                    MacIDEASettingsFormRow("Provider name") {
                        TextField("Provider name", text: activeProviderTextBinding(\.name))
                            .macideaSettingsTextField()
                            .disabled(model.activeCommitMessageCredentialIsConfigurationManaged)
                    }

                    MacIDEASettingsFormRow("API protocol") {
                        MacIDEASettingsSelect(
                            selection: activeProviderProtocolBinding(),
                            options: CommitMessageAPIProtocol.allCases,
                            width: 240,
                            accessibilityLabel: "API protocol",
                            title: \CommitMessageAPIProtocol.title
                        )
                        .disabled(model.activeCommitMessageCredentialIsConfigurationManaged)
                    }

                    MacIDEASettingsFormRow("API URL") {
                        VStack(alignment: .leading, spacing: 6) {
                            TextField("API URL", text: activeProviderTextBinding(\.endpoint))
                                .macideaSettingsTextField()
                                .disabled(model.activeCommitMessageCredentialIsConfigurationManaged)

                            if settings.activeCommitMessageProvider?.usesInsecureHTTP == true {
                                MacIDEASettingsCheckbox(
                                    isOn: activeProviderBoolBinding(\.allowsInsecureHTTP),
                                    title: "Allow insecure HTTP"
                                )
                                .disabled(model.activeCommitMessageCredentialIsConfigurationManaged)

                                Label(
                                    settings.activeCommitMessageProvider?.allowsInsecureHTTP == true
                                        ? "HTTP sends the API credential without encryption. Use only a trusted endpoint."
                                        : "HTTP is blocked until you explicitly allow it for this provider.",
                                    systemImage: "exclamationmark.triangle"
                                )
                                .font(MacIDEATheme.smallFont)
                                .foregroundStyle(MacIDEATheme.warning)
                            }
                        }
                    }

                    MacIDEASettingsFormRow("Model") {
                        TextField("Model", text: activeProviderTextBinding(\.model))
                            .macideaSettingsTextField()
                            .disabled(model.activeCommitMessageCredentialIsConfigurationManaged)
                    }

                    MacIDEASettingsFormRow(
                        "API key",
                        helpText: model.activeCommitMessageCredentialIsConfigurationManaged
                            ? model.activeCommitMessageConfigurationSourceDescription.map { LocalizedStringKey($0) }
                            : LocalizedStringKey("API keys are stored in MacIDEA's local application data and are never written to MacIDEA settings.")
                    ) {
                        HStack(spacing: 8) {
                            SecureField("API key or token", text: $viewState.aiAPIKeyDraft)
                                .macideaSettingsTextField()
                                .disabled(model.activeCommitMessageCredentialIsConfigurationManaged)
                            Button("Save Key") {
                                model.saveActiveCommitMessageAPIKey(viewState.aiAPIKeyDraft)
                            }
                            .buttonStyle(MacIDEASecondaryButtonStyle())
                            .disabled(model.activeCommitMessageCredentialIsConfigurationManaged)
                        }
                    }

                    MacIDEASettingsCheckbox(
                        isOn: activeProviderBoolBinding(\.requiresAPIKey),
                        title: "Provider requires an API key"
                    )
                    .disabled(model.activeCommitMessageCredentialIsConfigurationManaged)
                }

                if !model.detectedAIConfigurations.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(model.detectedAIConfigurations) { configuration in
                            HStack(alignment: .top, spacing: 8) {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(MacIDEATheme.success)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(LocalizedStringKey(configuration.source.detectedTitle))
                                        .font(.system(size: 12, weight: .medium))
                                    Text(verbatim: "\(configuration.model) · \(configuration.endpoint)")
                                        .font(.system(size: 10.5, design: .monospaced))
                                        .foregroundStyle(MacIDEATheme.secondaryText)
                                        .lineLimit(2)
                                    Text(LocalizedStringKey(
                                        configuration.hasCredential
                                            ? configuration.source.credentialAvailableTitle
                                            : configuration.source.noCredentialTitle
                                    ))
                                    .font(MacIDEATheme.smallFont)
                                    .foregroundStyle(MacIDEATheme.secondaryText)
                                }
                                Spacer(minLength: 8)
                                Button(LocalizedStringKey(configuration.source.importTitle)) {
                                    if model.importAIConfiguration(configuration) {
                                        syncAIProviderDraft()
                                    }
                                }
                                .buttonStyle(MacIDEAPrimaryButtonStyle(
                                    backgroundColor: MacIDEATheme.settingsPrimaryAction,
                                    restingOpacity: 1
                                ))
                            }
                            .padding(10)
                            .macideaRoundedControlBackground(MacIDEATheme.inputBackground)
                            .overlay {
                                RoundedRectangle(cornerRadius: MacIDEATheme.Metrics.controlCornerRadius)
                                    .stroke(MacIDEATheme.divider, lineWidth: 1)
                            }
                        }

                        HStack {
                            Spacer()
                            Button {
                                reloadAIConfigurations()
                            } label: {
                                Label("Reload AI configurations", systemImage: "arrow.clockwise")
                            }
                            .buttonStyle(MacIDEASecondaryButtonStyle())
                        }
                    }
                } else {
                    HStack(spacing: 10) {
                        Text("MacIDEA looks for Codex and Claude configuration files on this Mac.")
                            .font(MacIDEATheme.smallFont)
                            .foregroundStyle(MacIDEATheme.secondaryText)
                        Spacer(minLength: 8)
                        Button {
                            reloadAIConfigurations()
                        } label: {
                            Label("Reload AI configurations", systemImage: "arrow.clockwise")
                        }
                        .buttonStyle(MacIDEASecondaryButtonStyle())
                    }
                }
            }

            MacIDEASettingsSection(
                "Commit message generation",
                subtitle: "Low effort and a small output limit are recommended for fast commit-message generation."
            ) {
                MacIDEASettingsFormRow("Reasoning effort") {
                    MacIDEASettingsSelect(
                        selection: $settings.commitMessageAI.reasoningEffort,
                        options: CommitMessageReasoningEffort.allCases,
                        width: 240,
                        accessibilityLabel: "Reasoning effort",
                        title: \CommitMessageReasoningEffort.title
                    )
                }

                MacIDEASettingsFormRow("Output language") {
                    MacIDEASettingsSelect(
                        selection: $settings.commitMessageAI.language,
                        options: CommitMessageLanguage.allCases,
                        width: 240,
                        accessibilityLabel: "Output language",
                        title: \CommitMessageLanguage.title
                    )
                }

                formatPicker

                MacIDEASettingsCheckbox(
                    isOn: $settings.commitMessageAI.includeBody,
                    title: "Include a short body when useful"
                )

                MacIDEASettingsFormRow("Subject maximum length") {
                    MacIDEASettingsStepper(
                        value: $settings.commitMessageAI.subjectMaximumLength,
                        in: 40...120,
                        step: 4,
                        width: 146,
                        accessibilityLabel: "Subject maximum length",
                        title: { "\($0) chars" }
                    )
                }

                MacIDEASettingsFormRow("Diff character limit") {
                    MacIDEASettingsStepper(
                        value: $settings.commitMessageAI.maximumDiffCharacters,
                        in: 8_000...120_000,
                        step: 4_000,
                        width: 146,
                        accessibilityLabel: "Diff character limit",
                        title: { "\($0)" }
                    )
                }

                if settings.commitMessageAI.format == .custom {
                    MacIDEASettingsFormRow("Custom instructions") {
                        TextEditor(text: $settings.commitMessageAI.customInstructions)
                            .font(.system(size: 12, design: .monospaced))
                            .frame(height: 92)
                            .padding(5)
                            .macideaRoundedControlBackground(MacIDEATheme.inputBackground)
                            .overlay {
                                RoundedRectangle(cornerRadius: MacIDEATheme.Metrics.controlCornerRadius)
                                    .stroke(MacIDEATheme.inputBorder, lineWidth: 1)
                            }
                    }
                }
            }

            MacIDEASettingsSection(
                "Pull request description generation",
                subtitle: "Pull request generation uses the selected provider, language, reasoning effort, and diff limit above."
            ) {
                MacIDEASettingsFormRow("Description format") {
                    MacIDEASettingsSelect(
                        selection: $settings.commitMessageAI.pullRequestFormat,
                        options: PullRequestDescriptionFormat.allCases,
                        width: 240,
                        accessibilityLabel: "Description format",
                        title: \PullRequestDescriptionFormat.title
                    )
                }

                if settings.commitMessageAI.pullRequestFormat == .custom {
                    MacIDEASettingsFormRow(
                        "Markdown template",
                        helpText: "Supported placeholders: {summary}, {changes}, {testing}, {risks}."
                    ) {
                        VStack(alignment: .leading, spacing: 8) {
                            TextEditor(text: $settings.commitMessageAI.pullRequestCustomTemplate)
                                .font(.system(size: 12, design: .monospaced))
                                .frame(height: 150)
                                .padding(5)
                                .macideaRoundedControlBackground(MacIDEATheme.inputBackground)
                                .overlay {
                                    RoundedRectangle(cornerRadius: MacIDEATheme.Metrics.controlCornerRadius)
                                        .stroke(MacIDEATheme.inputBorder, lineWidth: 1)
                                }

                            Button("Restore Default Template") {
                                settings.commitMessageAI.pullRequestCustomTemplate =
                                    CommitMessageAISettings.defaultPullRequestTemplate
                            }
                            .buttonStyle(MacIDEASecondaryButtonStyle())
                        }
                    }
                }

                Label(
                    "The selected branch diff is sent to the active AI provider when you generate.",
                    systemImage: "lock.shield"
                )
                .font(MacIDEATheme.smallFont)
                .foregroundStyle(MacIDEATheme.secondaryText)
            }
        }
    }

    // MARK: - Updates & Diagnostics

    private var updatesSettingsPage: some View {
        MacIDEASettingsPageContainer(
            title: "Updates",
            parentTitle: "Updates & Diagnostics"
        ) {
            MacIDEASettingsSection("Application version") {
                MacIDEASettingsFormRow(
                    "Current version",
                    helpText: "MacIDEA checks GitHub Releases for published updates."
                ) {
                    Text(verbatim: updateChecker.versionDescription)
                        .foregroundStyle(MacIDEATheme.primaryText)
                        .monospacedDigit()
                }
            }

            MacIDEASettingsSection("Update status") {
                updateStatusDescription
                StableRollbackControl()

                HStack(spacing: 10) {
                    Button {
                        Task { await updateChecker.checkForUpdates(manual: true) }
                    } label: {
                        Label(
                            updateChecker.isChecking ? "Checking for updates…" : "Check for Updates",
                            systemImage: "arrow.clockwise"
                        )
                    }
                    .buttonStyle(MacIDEAPrimaryButtonStyle(
                        backgroundColor: MacIDEATheme.settingsPrimaryAction,
                        restingOpacity: 1
                    ))
                    .disabled(updateChecker.isBusy)

                    if case .waitingForTermination = updateChecker.status {
                        Button {
                            Task { await updateChecker.retryInstallation() }
                        } label: {
                            Label("Continue Installation", systemImage: "arrow.clockwise")
                        }
                        .buttonStyle(MacIDEASecondaryButtonStyle())
                    }
                    if case .available(let version, _) = updateChecker.status {
                        Button {
                            Task { await updateChecker.installAvailableUpdate() }
                        } label: {
                            if updateChecker.isPreview {
                                Label("Install Preview", systemImage: "arrow.down.circle.fill")
                            } else {
                                Label("Update \(version)", systemImage: "arrow.down.circle.fill")
                            }
                        }
                        .buttonStyle(MacIDEASecondaryButtonStyle())
                        .disabled(updateChecker.isBusy)
                    }
                }
            }
        }
    }

    private var diagnosticsSettingsPage: some View {
        MacIDEASettingsPageContainer(
            title: "Diagnostics",
            parentTitle: "Updates & Diagnostics"
        ) {
            MacIDEASettingsSection(
                "Diagnostic bundle",
                subtitle: "Package the redacted application log with an environment and performance snapshot into a zip you can attach to a bug report. Credentials, tokens, and home-directory paths are removed automatically, and you can review the file list before anything is written."
            ) {
                Button {
                    model.diagnosticsFeature.presentExport()
                } label: {
                    Label("Export Diagnostics Bundle…", systemImage: "stethoscope")
                }
                .buttonStyle(MacIDEAPrimaryButtonStyle(
                    backgroundColor: MacIDEATheme.settingsPrimaryAction,
                    restingOpacity: 1
                ))
            }
        }
        .sheet(isPresented: Binding(
            get: { model.diagnosticsFeature.isPresented },
            set: { if !$0 { model.diagnosticsFeature.dismiss() } }
        )) {
            DiagnosticsExportSheet(feature: model.diagnosticsFeature)
        }
    }

    // MARK: - Subcomponents & Helpers

    private func autoSaveDelayTitle(_ delay: Double) -> String {
        switch delay {
        case 0.5: "0.5 seconds"
        case 1.5: "1.5 seconds"
        default: "3 seconds"
        }
    }

    private var uiThemeSwatchGrid: some View {
        let columns = [GridItem(.adaptive(minimum: 118), spacing: 8)]
        return LazyVGrid(columns: columns, alignment: .leading, spacing: 8) {
            ForEach(AppColorTheme.allCases) { theme in
                let isSelected = !settings.syncThemeWithOS && settings.colorTheme == theme
                let previewDark = theme.preferredPolarity.map { $0 == .dark } ?? (colorScheme == .dark)
                let frameColor = Color(nsColor: MacIDEATheme.nsColor(.window, theme: theme, isDark: previewDark))
                let canvasColor = Color(nsColor: MacIDEATheme.nsColor(.editor, theme: theme, isDark: previewDark))
                let accentColor = Color(nsColor: MacIDEATheme.nsColor(.accent, theme: theme, isDark: previewDark))
                Button {
                    settings.selectUITheme(theme)
                } label: {
                    HStack(spacing: 7) {
                        ZStack(alignment: .bottomTrailing) {
                            RoundedRectangle(cornerRadius: 4)
                                .fill(frameColor)
                                .frame(width: 22, height: 16)
                                .overlay {
                                    RoundedRectangle(cornerRadius: theme.usesIslandsChrome ? 3 : 1)
                                        .fill(canvasColor)
                                        .padding(theme.usesIslandsChrome ? 2.5 : 1)
                                }
                                .overlay {
                                    RoundedRectangle(cornerRadius: 4)
                                        .stroke(MacIDEATheme.panelBorder, lineWidth: 0.75)
                                }
                            Circle()
                                .fill(accentColor)
                                .frame(width: 5, height: 5)
                                .padding(2)
                        }
                        Text(theme.title)
                            .font(.system(size: 11.5, weight: isSelected ? .semibold : .regular))
                            .foregroundStyle(MacIDEATheme.primaryText)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .background(
                        RoundedRectangle(cornerRadius: MacIDEATheme.Metrics.controlCornerRadius)
                            .fill(isSelected ? MacIDEATheme.subtleSelection : MacIDEATheme.settingsControlBackground)
                    )
                    .overlay {
                        RoundedRectangle(cornerRadius: MacIDEATheme.Metrics.controlCornerRadius)
                            .stroke(isSelected ? MacIDEATheme.accent : MacIDEATheme.inputBorder, lineWidth: isSelected ? 1.5 : 1)
                    }
                }
                .buttonStyle(.plain)
                .macideaPointer()
            }
        }
    }

    private func importJetBrainsColorScheme() {
        guard let url = model.platformUI.chooseFile(
            title: "Import JetBrains Color Scheme",
            prompt: "Import"
        ) else { return }
        do {
            let imported = try settings.importEditorColorScheme(from: url)
            viewState.colorSchemeImportIsError = false
            viewState.colorSchemeImportFeedback = MacIDEASettingsLocalization.format("Imported \"%@\".", imported.name)
        } catch {
            viewState.colorSchemeImportIsError = true
            viewState.colorSchemeImportFeedback = error.localizedDescription
        }
    }

    private var formatPicker: some View {
        MacIDEASettingsFormRow("Format") {
            VStack(alignment: .leading, spacing: 8) {
                Button {
                    toggleFormatPicker()
                } label: {
                    HStack(spacing: 9) {
                        Image(systemName: settings.commitMessageAI.format.icon)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(MacIDEATheme.accent)
                            .frame(width: 18)

                        VStack(alignment: .leading, spacing: 2) {
                            Text(LocalizedStringKey(settings.commitMessageAI.format.title))
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(MacIDEATheme.primaryText)
                            Text(LocalizedStringKey(settings.commitMessageAI.format.description))
                                .font(MacIDEATheme.smallFont)
                                .foregroundStyle(MacIDEATheme.secondaryText)
                                .lineLimit(1)
                        }

                        Spacer(minLength: 8)

                        Image(systemName: "chevron.down")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(MacIDEATheme.secondaryText)
                            .rotationEffect(.degrees(viewState.isFormatPickerPresented ? 180 : 0))
                            .animation(formatPickerAnimation, value: viewState.isFormatPickerPresented)
                    }
                    .padding(.horizontal, 10)
                    .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                    .background(viewState.isFormatPickerPresented ? MacIDEATheme.inputBackground.opacity(0.9) : MacIDEATheme.inputBackground)
                    .overlay {
                        RoundedRectangle(cornerRadius: MacIDEATheme.Metrics.controlCornerRadius)
                            .stroke(
                                viewState.isFormatPickerPresented ? MacIDEATheme.inputFocusBorder : MacIDEATheme.inputBorder,
                                lineWidth: 1
                            )
                    }
                    .clipShape(RoundedRectangle(cornerRadius: MacIDEATheme.Metrics.controlCornerRadius))
                }
                .buttonStyle(.plain)
                .macideaPointer()
                .popover(isPresented: $viewState.isFormatPickerPresented, arrowEdge: .bottom) {
                    formatPickerPopover
                }

                formatExample
            }
            .frame(maxWidth: 440, alignment: .leading)
        }
    }

    private var formatPickerPopover: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Choose a commit format")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(MacIDEATheme.primaryText)
                    Text("Each built-in preset includes a preview of the generated message.")
                        .font(MacIDEATheme.smallFont)
                        .foregroundStyle(MacIDEATheme.secondaryText)
                }

                Spacer(minLength: 8)

                Button {
                    viewState.isFormatPickerPresented = false
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                }
                .macideaIconButton()
                .help("Close")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)

            Rectangle()
                .fill(MacIDEATheme.divider)
                .frame(height: 1)

            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 4) {
                    ForEach(CommitMessageFormat.builtInCases) { format in
                        formatOption(format)
                    }

                    Rectangle()
                        .fill(MacIDEATheme.divider)
                        .frame(height: 1)
                        .padding(.vertical, 4)

                    formatOption(.custom)
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 360)
        }
        .frame(width: 430)
        .macideaPopupChrome(cornerRadius: 8)
    }

    private func formatOption(_ format: CommitMessageFormat) -> some View {
        let isSelected = settings.commitMessageAI.format == format

        return Button {
            selectFormat(format)
        } label: {
            HStack(alignment: .top, spacing: 9) {
                Image(systemName: format.icon)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(isSelected ? MacIDEATheme.accent : MacIDEATheme.secondaryText)
                    .frame(width: 18, height: 18)

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text(LocalizedStringKey(format.title))
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(MacIDEATheme.primaryText)
                        Spacer(minLength: 0)
                        if isSelected {
                            Image(systemName: "checkmark")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(MacIDEATheme.accent)
                        }
                    }

                    Text(LocalizedStringKey(format.description))
                        .font(MacIDEATheme.smallFont)
                        .foregroundStyle(MacIDEATheme.secondaryText)

                    if format != .custom {
                        Text(LocalizedStringKey(format.example))
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(MacIDEATheme.tertiaryText)
                            .lineLimit(format == .descriptive ? 3 : 2)
                            .fixedSize(horizontal: false, vertical: true)
                            .multilineTextAlignment(.leading)
                    }
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .buttonStyle(.plain)
        .macideaRowHover(
            isActive: isSelected,
            cornerRadius: 5,
            activeBackground: MacIDEATheme.subtleSelection
        )
        .macideaPointer()
    }

    @ViewBuilder
    private var formatExample: some View {
        if settings.commitMessageAI.format != .custom {
            VStack(alignment: .leading, spacing: 5) {
                Text("Example")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(MacIDEATheme.secondaryText)

                Text(LocalizedStringKey(settings.commitMessageAI.format.example))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(MacIDEATheme.primaryText)
                    .lineLimit(settings.commitMessageAI.format == .descriptive ? 4 : 2)
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.leading)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .macideaRoundedControlBackground(MacIDEATheme.inputBackground)
                    .overlay {
                        RoundedRectangle(cornerRadius: MacIDEATheme.Metrics.controlCornerRadius)
                            .stroke(MacIDEATheme.inputBorder, lineWidth: 1)
                    }
                    .id(settings.commitMessageAI.format)
                    .transition(.opacity.combined(with: .move(edge: .top)))
                    .animation(formatPickerAnimation, value: settings.commitMessageAI.format)
            }
        }
    }

    private var formatPickerAnimation: Animation? {
        accessibilityReduceMotion ? nil : .easeOut(duration: 0.18)
    }

    private func toggleFormatPicker() {
        withAnimation(formatPickerAnimation) {
            viewState.isFormatPickerPresented.toggle()
        }
    }

    private func selectFormat(_ format: CommitMessageFormat) {
        withAnimation(formatPickerAnimation) {
            settings.commitMessageAI.format = format
            viewState.isFormatPickerPresented = false
        }
    }

    @ViewBuilder
    private var updateStatusDescription: some View {
        switch updateChecker.status {
        case .idle:
            Text("No update check has been performed yet.")
                .foregroundStyle(MacIDEATheme.secondaryText)
        case .checking:
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text("Checking GitHub Releases…")
            }
            .foregroundStyle(MacIDEATheme.secondaryText)
        case .available(let version, _):
            Label("Version \(version) is available.", systemImage: "arrow.down.circle.fill")
                .foregroundStyle(MacIDEATheme.accent)
        case .downloading(let version, let progress):
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 8) {
                    if let fractionCompleted = progress.fractionCompleted {
                        ProgressView(value: fractionCompleted)
                            .frame(maxWidth: .infinity)
                        Text("\(progress.percentage ?? 0)%")
                            .monospacedDigit()
                            .frame(width: 38, alignment: .trailing)
                    } else {
                        ProgressView()
                            .frame(maxWidth: .infinity)
                        Text("Preparing…")
                            .frame(width: 58, alignment: .trailing)
                    }
                }
                Text("Downloading update \(version)…")
                    .font(MacIDEATheme.smallFont)
                if progress.downloadedBytes > 0 {
                    Text(progress.byteCountDescription)
                        .font(MacIDEATheme.smallFont)
                        .foregroundStyle(MacIDEATheme.tertiaryText)
                }
            }
            .foregroundStyle(MacIDEATheme.secondaryText)
        case .waitingForTermination:
            Text("Waiting to quit to complete the update.")
                .foregroundStyle(MacIDEATheme.secondaryText)
        case .installing(let version):
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text("Installing update \(version)…")
            }
            .foregroundStyle(MacIDEATheme.secondaryText)
        case .upToDate(let version):
            Label("MacIDEA is up to date at version \(version).", systemImage: "checkmark.circle.fill")
                .foregroundStyle(MacIDEATheme.success)
        case .failed(_, let message):
            Label(message, systemImage: "exclamationmark.triangle")
                .foregroundStyle(MacIDEATheme.warning)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func syncAIProviderDraft() {
        viewState.aiAPIKeyDraft = model.activeCommitMessageAPIKey
    }

    private func providerTitle(_ id: UUID) -> String {
        guard let provider = settings.commitMessageAI.providers.first(where: { $0.id == id }) else {
            return "Unnamed provider"
        }
        return provider.name.isEmpty ? "Unnamed provider" : provider.name
    }

    private func reloadAIConfigurations() {
        model.refreshAIConfigurations()
        syncAIProviderDraft()
    }

    private func activeProviderTextBinding(
        _ keyPath: WritableKeyPath<AIProviderProfile, String>
    ) -> Binding<String> {
        Binding(
            get: { settings.activeCommitMessageProvider?[keyPath: keyPath] ?? "" },
            set: { value in
                settings.updateActiveCommitMessageProvider { provider in
                    provider[keyPath: keyPath] = value
                }
            }
        )
    }

    private func activeProviderProtocolBinding() -> Binding<CommitMessageAPIProtocol> {
        Binding(
            get: { settings.activeCommitMessageProvider?.apiProtocol ?? .responses },
            set: { value in
                settings.updateActiveCommitMessageProvider { provider in
                    provider.apiProtocol = value
                }
            }
        )
    }

    private func activeProviderBoolBinding(
        _ keyPath: WritableKeyPath<AIProviderProfile, Bool>
    ) -> Binding<Bool> {
        Binding(
            get: { settings.activeCommitMessageProvider?[keyPath: keyPath] ?? true },
            set: { value in
                settings.updateActiveCommitMessageProvider { provider in
                    provider[keyPath: keyPath] = value
                }
            }
        )
    }

    // MARK: - Honest Footer

    private var footer: some View {
        HStack(spacing: 12) {
            Button("Restore Defaults") {
                // Commit native field editors before resetting so an old draft
                // cannot be submitted later when the settings window closes.
                NSApp.keyWindow?.makeFirstResponder(nil)
                settings.restoreDefaults()
            }
            .buttonStyle(MacIDEASecondaryButtonStyle())

            Text("Changes apply immediately")
                .font(MacIDEATheme.smallFont)
                .foregroundStyle(MacIDEATheme.tertiaryText)

            Spacer()

            Button {
                closeSettings()
            } label: {
                Text("Done")
                    .frame(minWidth: 52)
            }
            .buttonStyle(MacIDEAPrimaryButtonStyle(
                backgroundColor: MacIDEATheme.settingsPrimaryAction,
                restingOpacity: 1
            ))
            .keyboardShortcut(.defaultAction)
        }
        .padding(.horizontal, 16)
        .frame(height: 52)
        .background(MacIDEATheme.settingsSurface)
    }

    private func syncVisibilityDrafts() {
        viewState.hiddenDirectoriesDraft = settings.hiddenDirectoryNames.joined(separator: "\n")
        viewState.hiddenFilePatternsDraft = settings.hiddenFilePatterns.joined(separator: "\n")
    }

    private func applyVisibilityDrafts() {
        settings.hiddenDirectoryNames = entries(from: viewState.hiddenDirectoriesDraft)
        settings.hiddenFilePatterns = entries(from: viewState.hiddenFilePatternsDraft)
    }

    private func entries(from text: String) -> [String] {
        text.split(whereSeparator: { $0 == "\n" || $0 == "," })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private func closeSettings() {
        NSApp.keyWindow?.makeFirstResponder(nil)
        if let onDismiss {
            onDismiss()
        } else {
            dismiss()
        }
    }
}
