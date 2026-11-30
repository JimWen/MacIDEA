#!/bin/zsh
set -euo pipefail

ROOT_DIR="${0:A:h:h}"
cd "$ROOT_DIR"

# 1. Host resources must ship English (`en.lproj`) as the sole built-in localization.
if [[ ! -f "macos/Resources/en.lproj/Localizable.strings" ]]; then
    print -u2 -- "Localization gate failed: missing host macos/Resources/en.lproj/Localizable.strings"
    exit 1
fi
if [[ -d "macos/Resources/zh-Hans.lproj" ]]; then
    print -u2 -- "Localization gate failed: zh-Hans.lproj must ship as official Language Pack plugin, not in host macos/Resources"
    exit 1
fi

# 2. Verify official declarative Simplified Chinese Language Pack manifest and message catalog.
PACK_DIR="Plugins/mac/Official/ChineseSimplifiedLanguagePack"
if [[ ! -f "$PACK_DIR/plugin.json" || ! -f "$PACK_DIR/Resources/messages.json" ]]; then
    print -u2 -- "Localization gate failed: missing official ChineseSimplifiedLanguagePack plugin files"
    exit 1
fi

/usr/bin/python3 - <<'PY'
import json, pathlib, re, subprocess, sys

pack_dir = pathlib.Path("Plugins/mac/Official/ChineseSimplifiedLanguagePack")
manifest = json.loads((pack_dir / "plugin.json").read_text(encoding="utf-8"))
assert manifest["id"] == "dev.macidea.plugin.langpack-zh-hans", "Unexpected plugin ID"
assert manifest["entrypoint"]["kind"] == "declarative", "Language pack must be declarative"
assert manifest["modules"] == [], "Declarative language pack must declare empty modules"
lp = manifest.get("languagePack") or {}
assert lp.get("locale") == "zh-Hans", "Expected zh-Hans locale"
messages = json.loads((pack_dir / "Resources/messages.json").read_text(encoding="utf-8"))
assert isinstance(messages, dict) and len(messages) > 2000, f"Unexpected message count: {len(messages)}"

# Verify valid English strings plist
en_json = subprocess.check_output(
    ["/usr/bin/plutil", "-convert", "json", "-o", "-", "macos/Resources/en.lproj/Localizable.strings"],
    text=True,
)
en_table = json.loads(en_json)
assert len(en_table) > 1000, f"Unexpected English table count: {len(en_table)}"

# Verify every command title & subtitle in MacIDEACommandCatalog is present in the Chinese pack
catalog_src = pathlib.Path("macos/Sources/MacIDEA/Models/Keymap/MacIDEACommandCatalog.swift").read_text(encoding="utf-8")
missing = []
for m in re.finditer(r'command\(\s*"[^"]+"\s*,\s*"([^"]+)"\s*,\s*"([^"]+)"', catalog_src):
    title, subtitle = m.group(1), m.group(2)
    if title not in messages:
        missing.append(f"title:{title}")
    if subtitle not in messages:
        missing.append(f"subtitle:{subtitle}")
if missing:
    print("Missing Chinese pack translations for catalog commands:", missing, file=sys.stderr)
    sys.exit(1)

print(f"Localization verification passed: host en.lproj ({len(en_table)} keys) + official zh-Hans pack ({len(messages)} keys)")
PY
