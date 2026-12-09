#!/bin/zsh
set -euo pipefail

ROOT_DIR="${0:A:h:h}"
cd "$ROOT_DIR"

workbench_path="macos/Sources/MacIDEA/Views/Workbench/WorkbenchView.swift"
drawing_group_pattern='\.drawingGroup[[:space:]]*\('
workbench_rasterization_violations=$(
    /usr/bin/grep -En -- "$drawing_group_pattern" "$workbench_path" || true
)

if ! print -r -- 'content.drawingGroup()' | /usr/bin/grep -Eq -- "$drawing_group_pattern"; then
    print -u2 -- "The Workbench drawing-group safety pattern is not detecting the known failure form"
    exit 1
fi

if [[ -n "$workbench_rasterization_violations" ]]; then
    print -u2 -- "Workbench rendering safety violation:"
    print -u2 -- "WorkbenchView contains AppKit-backed controls and must not use drawingGroup()."
    print -u2 -- "SwiftUI otherwise fails with 'Unable to render flattened version' and displays yellow error tiles."
    print -u2 -- "$workbench_rasterization_violations"
    exit 1
fi

if ! /usr/bin/grep -Fq -- 'verify-macos-app-build-safety.sh' scripts/build-macos.sh; then
    print -u2 -- "macOS builds must run the rendering safety gate"
    exit 1
fi

for packaging_script in scripts/package-app.sh scripts/preview.sh; do
    if ! /usr/bin/grep -Fq -- 'stamp-macos-app-build-info.sh' "$packaging_script"; then
        print -u2 -- "$packaging_script must stamp traceable build metadata"
        exit 1
    fi
    if ! /usr/bin/grep -Fq -- 'SwiftTerm_SwiftTerm.bundle' "$packaging_script"; then
        print -u2 -- "$packaging_script must package SwiftTerm's Metal shader resources"
        exit 1
    fi
done

temporary_directory=$(mktemp -d "${TMPDIR:-/tmp}/macidea-build-info-verification.XXXXXX")
trap 'rm -rf -- "$temporary_directory"' EXIT
test_plist="$temporary_directory/Info.plist"
cp macos/Resources/Info.plist "$test_plist"

MACIDEA_BUILD_GIT_REVISION="0123456789abcdef0123456789abcdef01234567" \
MACIDEA_BUILD_GIT_BRANCH="test/rendering-safety" \
MACIDEA_BUILD_GIT_DIRTY="true" \
MACIDEA_BUILD_TIMESTAMP="2026-01-02T03:04:05Z" \
MACIDEA_RELEASE_DATE="2026-01-02" \
    scripts/stamp-macos-app-build-info.sh "$test_plist" >/dev/null 2>&1

assert_plist_value() {
    local key="$1"
    local expected="$2"
    local actual
    actual=$(/usr/bin/plutil -extract "$key" raw "$test_plist")
    if [[ "$actual" != "$expected" ]]; then
        print -u2 -- "Unexpected $key in stamped app metadata: $actual"
        exit 1
    fi
}

assert_plist_value MacIDEABuildGitRevision "0123456789abcdef0123456789abcdef01234567"
assert_plist_value MacIDEABuildGitBranch "test/rendering-safety"
assert_plist_value MacIDEABuildGitDirty "true"
assert_plist_value MacIDEABuildTimestamp "2026-01-02T03:04:05Z"
assert_plist_value MacIDEAReleaseDate "2026-01-02"

# Guard against Swift 6.4-only ternary leading-dot Color inference inside generic
# `.foregroundStyle<S: ShapeStyle>(...)`, which breaks Swift 6.2 on macos-15 CI.
/usr/bin/python3 - <<'PY'
import pathlib, re, sys

call_start = re.compile(r'\.foregroundStyle\(')
ternary_bare_color = re.compile(
    r'(?:(?<![\w\)])\?\s*|:\s*)\.(white|black|clear|red|green|blue|orange|yellow|gray|purple|pink|cyan|indigo|mint|teal|brown|primary|secondary|accentColor)\b'
)

def extract_balanced(text: str, start: int) -> str:
    depth = 1
    i = start
    n = len(text)
    in_string = False
    while i < n and depth > 0:
        ch = text[i]
        if in_string:
            if ch == '\\' and i + 1 < n:
                i += 2
                continue
            if ch == '"':
                in_string = False
        else:
            if ch == '"':
                in_string = True
            elif ch == '(':
                depth += 1
            elif ch == ')':
                depth -= 1
        i += 1
    return text[start:i - 1] if depth == 0 else text[start:]

def find_violations(text: str):
    hits = []
    for match in call_start.finditer(text):
        inner = extract_balanced(text, match.end())
        if '?' in inner and ':' in inner and ternary_bare_color.search(inner):
            line = text.count('\n', 0, match.start()) + 1
            hits.append((line, ' '.join(inner.split())))
    return hits

# Self-test detector so regressions in the check itself fail closed.
assert find_violations('Text("a").foregroundStyle(isSelected ? .white.opacity(0.8) : MacIDEATheme.primaryText)'), \
    "Swift 6.2 foregroundStyle detector failed to catch known violation"
assert not find_violations('Text("a").foregroundStyle(isSelected ? Color.white.opacity(0.8) : MacIDEATheme.primaryText)'), \
    "Swift 6.2 foregroundStyle detector produced a false positive on Color.white"

violations = []
for root in ('macos/Sources', 'macos/Tests', 'Plugins/mac/Official'):
    root_path = pathlib.Path(root)
    if not root_path.exists():
        continue
    for swift_file in sorted(root_path.rglob('*.swift')):
        content = swift_file.read_text(encoding='utf-8', errors='ignore')
        for line, snippet in find_violations(content):
            violations.append(f"{swift_file}:{line}: .foregroundStyle({snippet})")

if violations:
    sys.stderr.write(
        "Swift 6.2 foregroundStyle compatibility violation:\n"
        "Use explicit Color.<name> (e.g., Color.white) instead of leading-dot colors inside ternary .foregroundStyle(...) calls.\n"
        + "\n".join(violations) + "\n"
    )
    sys.exit(1)

# Guard against Swift 6.2.1 swift-frontend SIGABRT crash (`Decl.cpp:3803
# LocalDiscriminator == InvalidDiscriminator`) triggered by property-wrapper
# closure parameters (`ForEach($items) { $item in ... }`).
pw_closure_pat = re.compile(
    r'\{\s*(?:\[[^\]]*\]\s*)?\(?\s*(?:[A-Za-z0-9_$,\s:<>?\[\]\.]*\$[A-Za-z_][A-Za-z0-9_]*[A-Za-z0-9_$,\s:<>?\[\]\.]*)\)?\s+in\b'
)

def find_pw_closure_violations(text: str):
    hits = []
    for match in pw_closure_pat.finditer(text):
        line = text.count('\n', 0, match.start()) + 1
        hits.append((line, ' '.join(match.group(0).split())))
    return hits

assert find_pw_closure_violations('ForEach($items) { $item in Text(item.key) }'), \
    "Swift 6.2.1 property-wrapper closure detector failed to catch { $item in }"
assert find_pw_closure_violations('ForEach($items) { ($item: Binding<Item>) in Text(item.key) }'), \
    "Swift 6.2.1 property-wrapper closure detector failed to catch typed { ($item: Binding<Item>) in }"
assert not find_pw_closure_violations('ForEach($items) { itemBinding in RowView(item: itemBinding) }'), \
    "Swift 6.2.1 property-wrapper closure detector produced a false positive"

pw_violations = []
for root in ('macos/Sources', 'macos/Tests', 'Plugins/mac/Official'):
    root_path = pathlib.Path(root)
    if not root_path.exists():
        continue
    for swift_file in sorted(root_path.rglob('*.swift')):
        content = swift_file.read_text(encoding='utf-8', errors='ignore')
        for line, snippet in find_pw_closure_violations(content):
            pw_violations.append(f"{swift_file}:{line}: {snippet}")

if pw_violations:
    sys.stderr.write(
        "Swift 6.2.1 compiler crash hazard (Decl.cpp:3803 LocalDiscriminator):\n"
        "Do not use property-wrapper closure parameters (`{ $item in ... }`). Pass the Binding<Element> to a child View with `@Binding var` instead.\n"
        + "\n".join(pw_violations) + "\n"
    )
    sys.exit(1)
# Guard against SwiftUI `Canvas {` in production macOS views, which triggers
# Metal shader loading (`MTLLoader sliceIDForDevice`) and aborts on headless
# `macos-15-intel` VMs without a Metal GPU. Use CoreGraphics `NSViewRepresentable`.
swiftui_canvas_pat = re.compile(r'(?<![A-Za-z0-9_])Canvas\s*(?:\([^)]*\))?\s*\{')

def find_swiftui_canvas_violations(text: str):
    hits = []
    for match in swiftui_canvas_pat.finditer(text):
        line = text.count('\n', 0, match.start()) + 1
        hits.append((line, match.group(0).strip()))
    return hits

assert find_swiftui_canvas_violations('Canvas { context, size in }'), \
    "SwiftUI Canvas detector failed to catch Canvas {"
assert find_swiftui_canvas_violations('Canvas(opaque: false) { context, size in }'), \
    "SwiftUI Canvas detector failed to catch parameterized Canvas(...) {"
assert not find_swiftui_canvas_violations('VirtualizedCodeCanvas(view: v)'), \
    "SwiftUI Canvas detector produced a false positive on VirtualizedCodeCanvas"

canvas_violations = []
for root in ('macos/Sources', 'Plugins/mac/Official'):
    root_path = pathlib.Path(root)
    if not root_path.exists():
        continue
    for swift_file in sorted(root_path.rglob('*.swift')):
        content = swift_file.read_text(encoding='utf-8', errors='ignore')
        for line, snippet in find_swiftui_canvas_violations(content):
            canvas_violations.append(f"{swift_file}:{line}: {snippet}")

if canvas_violations:
    sys.stderr.write(
        "Headless Metal safety violation (SwiftUI Canvas):\n"
        "Use CoreGraphics NSViewRepresentable instead of SwiftUI Canvas { ... } to avoid MTLLoader aborts on headless macOS VMs without a Metal GPU.\n"
        + "\n".join(canvas_violations) + "\n"
    )
    sys.exit(1)
PY

/usr/bin/ruby -ryaml -e '
  workflow = YAML.load_file(".github/workflows/ci-plugins.yml")
  steps = workflow.dig("jobs", "plugin-tests", "steps") || []
  sidecar_idx = steps.index do |step|
    run_script = step["run"].to_s
    run_script.lines.any? { |l| !l.lstrip.start_with?("#") && l.include?("./scripts/build-http-sidecar.sh") }
  end
  test_idx = steps.index do |step|
    run_script = step["run"].to_s
    run_script.lines.any? { |l| !l.lstrip.start_with?("#") && l.include?("test-stability-macos.sh") }
  end
  if sidecar_idx.nil? || test_idx.nil? || sidecar_idx >= test_idx
    abort "macOS Plugin CI (.github/workflows/ci-plugins.yml) must execute ./scripts/build-http-sidecar.sh in a step before test-stability-macos.sh"
  end
'

if ! /usr/bin/grep -Fq -- '-verify_arch "$expected_arch"' scripts/build-official-plugins.sh; then
    print -u2 -- "scripts/build-official-plugins.sh must verify sidecar architecture slices with lipo -verify_arch"
    exit 1
fi

print -- "macOS app build safety verification passed"
