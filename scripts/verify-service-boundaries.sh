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

"$ROOT_DIR/scripts/verify-macos-app-build-safety.sh"

core_pattern='import (SwiftUI|AppKit|CoreServices)|\b(FileManager|UserDefaults|NSWorkspace|NSApp)\b|(^|[^A-Za-z])Process\(|(^|[^A-Za-z])Pipe\(|FileHandle'
service_pattern='import (SwiftUI|AppKit)|\b(FileManager|UserDefaults|NSWorkspace|NSApp)\b|(^|[^A-Za-z])Process\(|(^|[^A-Za-z])Pipe\(|FileHandle|String\(contentsOf:|Data\(contentsOf:|write\(to:.*encoding:|/opt/homebrew|/usr/local|/usr/bin'
mac_adapter_pattern='\bMac(?!IDEA)[A-Z][A-Za-z]+\b'
ui_service_pattern='\b(MavenService|JavaRunService|JavaDebugService|ProjectRuntimeService|GitService|WorkspaceSearchIndex)\b'
application_ui_pattern='import AppKit|\b(NSOpenPanel|NSWorkspace|NSPasteboard|NSEvent)\b'
appmodel_business_pattern='Task\.detached|LocalHistoryService|WorkspaceTextFilePolicy|DirectoryChangeSource|fileOperations\.(fileExists|isDirectory|createFile|createDirectory|copyItem|moveItem|removeItem|trashItem|writeText)|mavenFeature\.loadProject|runFeature\.loadProject|configuration\.kind|debugFeature\.(startMaven|toggleBreakpoint|attachRemote)'
model_platform_pattern='\b(FileManager|UserDefaults|NSWorkspace|NSApp)\b|(^|[^A-Za-z])Process\(|(^|[^A-Za-z])Pipe\(|FileHandle'

find_mac_adapters() {
    python3 -c '
import pathlib, re, sys
pat = re.compile(r"\bMac(?!IDEA)[A-Z][A-Za-z]+\b")
for arg in sys.argv[1:]:
    root = pathlib.Path(arg)
    files = [root] if root.is_file() else sorted(root.rglob("*.swift"))
    for p in files:
        for idx, line in enumerate(p.read_text(encoding="utf-8", errors="ignore").splitlines(), 1):
            if pat.search(line):
                print(f"{p}:{idx}:{line}")
' "$@"
}

core_violations=$(rg -n "$core_pattern" macos/Sources/MacIDEA/Core || true)
service_violations=$( { rg -n "$service_pattern" macos/Sources/MacIDEA/Services || true; find_mac_adapters macos/Sources/MacIDEA/Services; } )
ui_violations=$(rg -n "$ui_service_pattern" macos/Sources/MacIDEA/Views || true)
appmodel_path=macos/Sources/MacIDEA/Models/AppModel/AppModel.swift
composition_violations=$(find_mac_adapters "$appmodel_path")
application_ui_violations=$(rg -n "$application_ui_pattern" "$appmodel_path" || true)
appmodel_business_violations=$(rg -n "$appmodel_business_pattern" "$appmodel_path" || true)
model_platform_violations=$(rg -n "$model_platform_pattern" macos/Sources/MacIDEA/Models || true)
appmodel_line_count=$(wc -l < "$appmodel_path" | tr -d ' ')

if [[ -n "$core_violations" ]]; then
    print -u2 "Core boundary violations:"
    print -u2 "$core_violations"
    exit 1
fi

if [[ -n "$service_violations" ]]; then
    print -u2 "Service boundary violations:"
    print -u2 "$service_violations"
    exit 1
fi

if [[ -n "$ui_violations" ]]; then
    print -u2 "UI boundary violations:"
    print -u2 "$ui_violations"
    exit 1
fi

if [[ -n "$composition_violations" ]]; then
    print -u2 "AppModel composition violations:"
    print -u2 "$composition_violations"
    exit 1
fi

if [[ -n "$application_ui_violations" ]]; then
    print -u2 "AppModel platform UI violations:"
    print -u2 "$application_ui_violations"
    exit 1
fi

if [[ -n "$appmodel_business_violations" ]]; then
    print -u2 "AppModel business ownership violations:"
    print -u2 "$appmodel_business_violations"
    exit 1
fi

if [[ -n "$model_platform_violations" ]]; then
    print -u2 "Model platform boundary violations:"
    print -u2 "$model_platform_violations"
    exit 1
fi

if (( appmodel_line_count > 1800 )); then
    print -u2 "AppModel is too large for a UI-only aggregator: ${appmodel_line_count} lines"
    exit 1
fi

print "Service boundary verification passed: Core, Services, UI, and AppModel composition boundaries are intact"
