#!/bin/zsh
set -euo pipefail

ROOT_DIR="${0:A:h:h}"
cd "$ROOT_DIR"

if ! command -v rg >/dev/null 2>&1; then
    rg() {
        /usr/bin/python3 -c '
import pathlib, re, sys
args = sys.argv[1:]
show_num = quiet = invert = False
while args and args[0].startswith("-") and args[0] != "--":
    flag = args.pop(0)
    for ch in flag[1:]:
        if ch == "n": show_num = True
        elif ch == "q": quiet = True
        elif ch == "v": invert = True
        else: sys.exit(2)
if args and args[0] == "--": args.pop(0)
pat = re.compile(args.pop(0).replace("[:space:]", r"\s"))
matched = False
def scan(lines, prefix):
    global matched
    for idx, line in enumerate(lines, 1):
        line = line.rstrip("\r\n")
        hit = bool(pat.search(line))
        if invert: hit = not hit
        if hit:
            matched = True
            if quiet: sys.exit(0)
            out = f"{idx}:{line}" if show_num else line
            print(f"{prefix}:{out}" if prefix else out)
if not args:
    scan(sys.stdin, "")
else:
    for target in args:
        p = pathlib.Path(target)
        files = [p] if p.is_file() else sorted(f for f in p.rglob("*") if f.is_file())
        multi = len(args) > 1 or p.is_dir()
        for f in files:
            try:
                text = f.read_text(encoding="utf-8")
            except UnicodeDecodeError:
                continue
            scan(text.splitlines(), str(f) if multi else "")
sys.exit(0 if matched else 1)
' "$@"
    }
fi

module_ids=(workspace git search localHistory languageIntelligence execution debug terminal database aiAgent aiAssistance)
module_types=(WorkspaceFoundation Database Git Search History LanguageIntelligence Execution Debug Terminal AIAgent AIAssistance)
module_targets=(MacIDEAWorkspaceModule MacIDEADatabaseModule MacIDEAGitModule MacIDEASearchModule MacIDEALocalHistoryModule MacIDEALanguageIntelligenceModule MacIDEAExecutionModule MacIDEADebugModule MacIDEATerminalModule MacIDEAAIAgentModule MacIDEAAIAssistanceModule)

# This is a support library shared by execution modules and native plugins,
# not another runtime module with an ID or a composition-root registration.
support_target=macos/Sources/MacIDEALanguageExtensionSupport
[[ -d "$support_target" ]] || { print -u2 "Missing language extension support library"; exit 1; }
if rg -n '^import ' "$support_target" | rg -v ':import (Foundation|MacIDEACoreContracts|MacIDEAModuleAPI)$'; then
    print -u2 "Language extension support may depend only on its contracts and module API"
    exit 1
fi
if rg -n '(Process|Pipe|FileHandle|FileManager)\(|: MacIDEAModule\b' "$support_target"; then
    print -u2 "Language extension support must not own native I/O or declare a runtime module"
    exit 1
fi

for id in "${module_ids[@]}"; do
    if ! rg -q "static let ${id} = ModuleID" macos/Sources/MacIDEAModuleAPI/Lifecycle/ModuleTypes.swift; then
        print -u2 "Missing built-in module ID: ${id}"
        exit 1
    fi
done

for index in {1..${#module_types[@]}}; do
    type="${module_types[$index]}"
    target="${module_targets[$index]}"
    if ! rg -q "(final|open) class ${type}Module" "macos/Sources/${target}"; then
        print -u2 "Missing module implementation: ${type}Module"
        exit 1
    fi
    if ! rg -q "name: \"${target}\"" Package.swift; then
        print -u2 "Missing SwiftPM module target: ${target}"
        exit 1
    fi
    if ! rg -q "${type}Module\.moduleManifest" macos/Sources/MacIDEA/Platform/MacOS/MacServiceContainer.swift; then
        print -u2 "Missing composition registration: ${type}Module"
        exit 1
    fi
done

for contribution_type in Database Git Search History LanguageIntelligence Execution Debug Terminal AIAgent AIAssistance; do
    if ! rg -q "${contribution_type}Module\.moduleContributions" macos/Sources/MacIDEA/Platform/MacOS/MacServiceContainer.swift; then
        print -u2 "Missing lazy contribution registration: ${contribution_type}Module"
        exit 1
    fi
done

if ! rg -q '^import MacIDEAAIAssistanceModule$' macos/Sources/MacIDEA/Platform/MacOS/MacServiceContainer.swift; then
    print -u2 "AI Assistance must remain statically composed as an internal module"
    exit 1
fi
if rg -n 'AIAssistancePluginEntrypoint|dev\.macidea\.plugin\.ai-assistance' macos/Sources Plugins; then
    print -u2 "AI Assistance must not be exposed as a downloadable native plugin"
    exit 1
fi

rg -q 'Contents/Resources/OfficialPlugins' scripts/package-app.sh || {
    print -u2 "Packaged official plugins must use the signed resources package root"
    exit 1
}
if rg -n 'Contents/PlugIns' scripts/package-app.sh scripts/preview.sh; then
    print -u2 "Static plugin package directories must not be placed directly in Contents/PlugIns"
    exit 1
fi

if rg -n "final class (WorkspaceFoundation|Database|Git|Search|History|LanguageIntelligence|Execution|Debug|Terminal|AIAgent|AIAssistance)Module([[:space:]:{])" macos/Sources/MacIDEA; then
    print -u2 "Module lifecycle implementation leaked back into the executable target"
    exit 1
fi

if rg -n "(terminalFactory|shellDiscovery|commitMessageGenerator)" macos/Sources/MacIDEA/Application/Composition/AppServices.swift; then
    print -u2 "Lazy module-owned factories leaked into AppServices"
    exit 1
fi

for legacy_terminal_file in \
    macos/Sources/MacIDEA/Application/TerminalFeatureModel.swift \
    macos/Sources/MacIDEA/Services/TerminalSession.swift \
    macos/Sources/MacIDEA/Services/TerminalLinkResolver.swift \
    macos/Sources/MacIDEA/Core/Ports/TerminalTransport.swift; do
    if [[ -e "$legacy_terminal_file" ]]; then
        print -u2 "Terminal implementation leaked outside MacIDEATerminalModule: $legacy_terminal_file"
        exit 1
    fi
done

for terminal_type in TerminalFeatureModel TerminalSession TerminalTransport TerminalLinkResolver; do
    rg -q "(class|protocol|enum) ${terminal_type}" macos/Sources/MacIDEATerminalModule || {
        print -u2 "Terminal module is missing real implementation: ${terminal_type}"
        exit 1
    }
done

for legacy_ai_file in \
    macos/Sources/MacIDEA/Application/AIAssistanceServiceBox.swift \
    macos/Sources/MacIDEA/Services/CommitMessageGenerationService.swift \
    macos/Sources/MacIDEA/Models/CommitMessageModels.swift; do
    if [[ -e "$legacy_ai_file" ]]; then
        print -u2 "AI Assistance implementation leaked outside MacIDEAAIAssistanceModule: $legacy_ai_file"
        exit 1
    fi
done

for ai_type in AIAssistanceCapability CommitMessageGenerationService; do
    rg -q "(class|struct|protocol|enum) ${ai_type}" macos/Sources/MacIDEAAIAssistanceModule || {
        print -u2 "AI Assistance module is missing real implementation: ${ai_type}"
        exit 1
    }
done

for ai_contract in AIHTTPTransport AIProviderCredentialResolver AIProviderProfile CommitMessageAISettings; do
    rg -q "(class|struct|protocol|enum) ${ai_contract}" macos/Sources/MacIDEACoreContracts || {
        print -u2 "AI Assistance shared contract is missing from MacIDEACoreContracts: ${ai_contract}"
        exit 1
    }
done

if rg -n '^import MacIDEAAIAssistanceModule$' macos/Sources/MacIDEA/Application/Composition/AppServices.swift; then
    print -u2 "AppServices must consume shared AI contracts rather than the concrete AI module"
    exit 1
fi

if rg -n 'FeatureModuleHandle|AIAssistanceServiceBox' macos/Sources/MacIDEAAIAssistanceModule; then
    print -u2 "AI Assistance must own its service graph rather than hosting an executable-target handle"
    exit 1
fi

for legacy_search_file in \
    macos/Sources/MacIDEA/Application/SearchFeatureModel.swift \
    macos/Sources/MacIDEA/Models/SearchModels.swift \
    macos/Sources/MacIDEA/Models/ProjectReplacementModels.swift; do
    if [[ -e "$legacy_search_file" ]]; then
        print -u2 "Search implementation leaked outside MacIDEASearchModule: $legacy_search_file"
        exit 1
    fi
done

for search_type in SearchFeatureModel SearchOperations FileSearchResult ProjectReplacementFile; do
    rg -q "(class|struct|protocol|enum) ${search_type}" macos/Sources/MacIDEASearchModule || {
        print -u2 "Search module is missing real implementation: ${search_type}"
        exit 1
    }
done

if rg -n 'FeatureModuleHandle' macos/Sources/MacIDEASearchModule; then
    print -u2 "Search must own its feature graph rather than hosting an executable-target handle"
    exit 1
fi

for legacy_history_file in \
    macos/Sources/MacIDEA/Application/ProjectHistoryFeatureModel.swift \
    macos/Sources/MacIDEA/Services/LocalHistoryService.swift \
    macos/Sources/MacIDEA/Models/LocalHistoryModels.swift; do
    if [[ -e "$legacy_history_file" ]]; then
        print -u2 "Local History implementation leaked outside MacIDEALocalHistoryModule: $legacy_history_file"
        exit 1
    fi
done

for history_type in ProjectHistoryFeatureModel LocalHistoryService LocalHistoryOperations LocalHistoryEntry; do
    rg -q "(actor|class|struct|protocol|enum) ${history_type}" macos/Sources/MacIDEALocalHistoryModule || {
        print -u2 "Local History module is missing real implementation: ${history_type}"
        exit 1
    }
done

if rg -n 'FeatureModuleHandle|EditorDocument|RustCoreBridge' macos/Sources/MacIDEALocalHistoryModule; then
    print -u2 "Local History must own its graph without executable, editor, or Rust bridge types"
    exit 1
fi

for legacy_git_file in \
    macos/Sources/MacIDEA/Application/GitFeatureModel.swift \
    macos/Sources/MacIDEA/Services/GitService.swift \
    macos/Sources/MacIDEA/Services/ShelveService.swift \
    macos/Sources/MacIDEA/Services/GitGraphLayoutService.swift \
    macos/Sources/MacIDEA/Models/GitModels.swift \
    macos/Sources/MacIDEA/Models/GitGraphModels.swift; do
    if [[ -e "$legacy_git_file" ]]; then
        print -u2 "Git implementation leaked outside MacIDEAGitModule: $legacy_git_file"
        exit 1
    fi
done

for git_type in GitFeatureModel GitService ShelveService GitOperations GitGraphLayoutService; do
    rg -q "(class|struct|protocol|enum) ${git_type}" macos/Sources/MacIDEAGitModule || {
        print -u2 "Git module is missing real implementation: ${git_type}"
        exit 1
    }
done

if rg -n 'FeatureModuleHandle|RustCoreBridge|FileStorage' macos/Sources/MacIDEAGitModule; then
    print -u2 "Git must own its graph through ports without executable-target handles or adapters"
    exit 1
fi

if rg -n 'Debug(Adapter|Launch|Breakpoint|Thread|StackFrame|Scope|Variable|ExecutionCommand)' macos/Sources/MacIDEA/Core/Ports/LanguageTooling.swift; then
    print -u2 "Debug/DAP contracts leaked back into LanguageTooling.swift"
    exit 1
fi

if rg -n 'LanguageTest(Item|Scope|Context|Plan|Provider)' macos/Sources/MacIDEA/Core/Ports/LanguageTooling.swift; then
    print -u2 "Execution/Test contracts leaked back into LanguageTooling.swift"
    exit 1
fi

if rg -n 'terminal\.sessions|git\.log|language\.problems|execution\.(maven|run|tests)|debug\.session' macos/Sources/MacIDEA/Views/Workbench/WorkbenchView.swift; then
    print -u2 "Workbench switches on concrete module contribution IDs"
    exit 1
fi

for legacy_database_file in \
    macos/Sources/MacIDEA/Application/DatabaseFeatureModel.swift \
    macos/Sources/MacIDEA/Application/DatabaseSQLSupport.swift \
    macos/Sources/MacIDEA/Application/DatabaseSchemaDiff.swift \
    macos/Sources/MacIDEA/Services/DatabaseConnectionStore.swift \
    macos/Sources/MacIDEA/Services/DatabaseDBXImportService.swift \
    macos/Sources/MacIDEA/Services/DatabaseSidecarService.swift \
    macos/Sources/MacIDEA/Core/Ports/DatabaseRecovery.swift; do
    if [[ -e "$legacy_database_file" ]]; then
        print -u2 "Database implementation leaked outside MacIDEADatabaseModule: $legacy_database_file"
        exit 1
    fi
done

for database_type in DatabaseFeatureModel DatabaseSidecarService DatabaseConnectionStore DatabaseProcessRunning DatabaseRecoveryStoring; do
    rg -q "(class|struct|protocol|enum) ${database_type}" macos/Sources/MacIDEADatabaseModule || {
        print -u2 "Database module is missing real implementation: ${database_type}"
        exit 1
    }
done

if rg -n 'FeatureModuleHandle|ProcessRunner|KeyValueStore|SecureStore|FileStorage' macos/Sources/MacIDEADatabaseModule | rg -v 'Database(ProcessRunner|PreferenceStore|SecureStore|FileStorage)'; then
    print -u2 "Database must own its graph through database-scoped ports"
    exit 1
fi

for language_type in LanguageIntelligenceModule LanguageIntelligenceCapability LanguageIntelligenceServiceGraph; do
    rg -q "(class|struct|protocol|enum) ${language_type}" macos/Sources/MacIDEALanguageIntelligenceModule || {
        print -u2 "Language Intelligence module is missing its owned lifecycle boundary: ${language_type}"
        exit 1
    }
done

if rg -n '(FeatureModuleHandle\(|: HostedFeatureModule)' macos/Sources/MacIDEALanguageIntelligenceModule; then
    print -u2 "Language Intelligence must not host an arbitrary executable-target feature handle"
    exit 1
fi

if [[ ! -f macos/Tests/MacIDEALanguageIntelligenceModuleTests/LanguageIntelligenceModuleTests.swift ]]; then
    print -u2 "Language Intelligence module is missing independent lifecycle tests"
    exit 1
fi

for debug_type in DebugModule DebugModuleCapability DebugServiceGraph; do
    rg -q "(class|struct|protocol|enum) ${debug_type}" macos/Sources/MacIDEADebugModule || {
        print -u2 "Debug module is missing its owned lifecycle boundary: ${debug_type}"
        exit 1
    }
done

if rg -n '(FeatureModuleHandle\(|: HostedFeatureModule)' macos/Sources/MacIDEADebugModule; then
    print -u2 "Debug must not host an arbitrary executable-target feature handle"
    exit 1
fi

if [[ ! -f macos/Tests/MacIDEADebugModuleTests/DebugModuleTests.swift ]]; then
    print -u2 "Debug module is missing independent lifecycle tests"
    exit 1
fi

for execution_type in ExecutionModule ExecutionModuleCapability ExecutionServiceGraph; do
    rg -q "(class|struct|protocol|enum) ${execution_type}" macos/Sources/MacIDEAExecutionModule || {
        print -u2 "Execution module is missing its owned lifecycle boundary: ${execution_type}"
        exit 1
    }
done

if rg -n '(FeatureModuleHandle\(|: HostedFeatureModule)' macos/Sources/MacIDEAExecutionModule; then
    print -u2 "Execution must not host an arbitrary executable-target feature handle"
    exit 1
fi

if [[ ! -f macos/Tests/MacIDEAExecutionModuleTests/ExecutionModuleTests.swift ]]; then
    print -u2 "Execution module is missing independent lifecycle tests"
    exit 1
fi

for workspace_type in WorkspaceFoundationModule WorkspaceFoundationCapability WorkspaceResourceGraph; do
    rg -q "(class|struct|protocol|enum) ${workspace_type}" macos/Sources/MacIDEAWorkspaceModule || {
        print -u2 "Workspace module is missing its owned lifecycle boundary: ${workspace_type}"
        exit 1
    }
done

if rg -n '(FeatureModuleHandle\(|: HostedFeatureModule)' macos/Sources/MacIDEAWorkspaceModule; then
    print -u2 "Workspace must not host an arbitrary executable-target feature handle"
    exit 1
fi

if [[ ! -f macos/Tests/MacIDEAWorkspaceModuleTests/WorkspaceModuleTests.swift ]]; then
    print -u2 "Workspace module is missing independent lifecycle tests"
    exit 1
fi

if rg -n 'SearchFeatureModel\(' macos/Sources/MacIDEA/Models/AppModel/AppModel.swift; then
    print -u2 "Search must be constructed only by its module factory"
    exit 1
fi

if rg -n 'ProjectHistoryFeatureModel\(' macos/Sources/MacIDEA/Models/AppModel/AppModel.swift; then
    print -u2 "Local History must be constructed only by its module factory"
    exit 1
fi

if rg -n 'let (gitService|mavenService|runService|javaDebugService|languageTestService):|let (gitFeature|mavenFeature|runFeature|debugFeature|genericDebugFeature):' macos/Sources/MacIDEA/Application/Composition/AppServices.swift macos/Sources/MacIDEA/Models/AppModel/AppModel.swift; then
    print -u2 "Concrete feature module ownership leaked into AppServices or AppModel"
    exit 1
fi

for target in "${module_targets[@]}"; do
    if rg -n '^import (SwiftUI|AppKit|MacIDEA)$' "macos/Sources/${target}"; then
        print -u2 "Feature target ${target} imports UI or executable implementation"
        exit 1
    fi
done

for official_plugin_dir in Plugins/mac/Official/*(/N); do
    plugin_sources="$official_plugin_dir/Sources"
    [[ -d "$plugin_sources" ]] || continue
    if rg -n '^import ' "$plugin_sources" | rg -v ':import (Foundation|MacIDEACoreContracts|MacIDEAModuleAPI|MacIDEALanguageExtensionSupport)$'; then
        print -u2 "Official plugin ${official_plugin_dir:t} may import only Foundation, MacIDEACoreContracts, MacIDEAModuleAPI, and MacIDEALanguageExtensionSupport"
        exit 1
    fi
    if rg -n '(Process|Pipe|FileHandle|FileManager)\(' "$plugin_sources"; then
        print -u2 "Official plugin ${official_plugin_dir:t} must not directly spawn processes or perform host filesystem I/O"
        exit 1
    fi
done

if awk '
    /\.executableTarget\(/ { in_exec = 1; next }
    in_exec && /name: "MacIDEA",/ { in_macidea = 1; in_exec = 0; next }
    in_exec && /name:/ { in_exec = 0 }
    in_macidea { print }
    in_macidea && /path: "macos\/Sources\/MacIDEA"/ { exit }
' Package.swift | rg -q 'MacIDEA(Go|Rust|Python)SupportModule'; then
    print -u2 "Executable target MacIDEA must not statically link official language plugin bundles"
    exit 1
fi

if find macos/Sources -maxdepth 1 -type d -name 'MacIDEA*Module' | while read -r target; do
    [[ -n "$(find "$target" -type f -name '*.swift' -print -quit)" ]] || {
        print -u2 "Empty feature target is not a valid module boundary: $target"
        exit 1
    }
done; then
    :
else
    exit 1
fi

print "Module boundary verification passed: IDs, implementations, registrations, and lazy ownership checks are intact"
