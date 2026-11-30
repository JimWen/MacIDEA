#!/usr/bin/env python3
"""Generate individual zero-code declarative language plugin packages from pack.json.

All secondary languages live in this single source project so maintenance stays
centralized while each language appears and hot-toggles independently in MacIDEA's
Plugin Management UI.
"""

from __future__ import annotations

import argparse
import json
import pathlib
import shutil
import sys


def generate(pack_path: pathlib.Path, output_dir: pathlib.Path, plugin_filter: str | None) -> int:
    data = json.loads(pack_path.read_text(encoding="utf-8"))
    schema_version = data["schemaVersion"]
    pack_version = data["packVersion"]
    host_compat = data["hostCompatibility"]
    vendor = data["vendor"]

    output_dir.mkdir(parents=True, exist_ok=True)
    emitted = 0

    for entry in data["languages"]:
        plugin_id = entry["pluginID"]
        if plugin_filter and plugin_id != plugin_filter:
            continue

        support = entry["support"]
        syntax = dict(entry["syntax"])
        syntax["languageID"] = support["id"]
        syntax["displayName"] = support["displayName"]
        syntax["fileExtensions"] = support.get("fileExtensions", [])
        syntax["fileNames"] = support.get("fileNames", [])
        syntax.setdefault("directivePrefixes", [])
        syntax.setdefault("booleanLiterals", ["true", "false"])
        syntax.setdefault("nullLiterals", [])
        syntax.setdefault("builtinTypes", [])
        syntax.setdefault("builtinFunctions", [])
        syntax.setdefault("functionDeclarationKeywords", [])
        syntax.setdefault("typeDeclarationKeywords", [])
        syntax.setdefault("completionKeywords", [])

        manifest = {
            "schemaVersion": schema_version,
            "id": plugin_id,
            "displayName": entry["displayName"],
            "version": pack_version,
            "apiVersion": 1,
            "hostCompatibility": host_compat,
            "vendor": vendor,
            "entrypoint": {"kind": "declarative"},
            "modules": [],
            "languageSupports": [
                {
                    "id": support["id"],
                    "displayName": support["displayName"],
                    "fileExtensions": support.get("fileExtensions", []),
                    "fileNames": support.get("fileNames", []),
                    "projectFileNames": support.get("projectFileNames", []),
                    "syntaxProfilePath": "Resources/syntax.json",
                }
            ],
            "metadata": {
                "summary": entry["summary"],
                "iconSystemName": entry.get("iconSystemName", "chevron.left.forwardslash.chevron.right"),
                "category": entry["category"],
            },
        }

        package_dir = output_dir / plugin_id
        if package_dir.exists():
            shutil.rmtree(package_dir)
        resources_dir = package_dir / "Resources"
        resources_dir.mkdir(parents=True, exist_ok=True)

        (package_dir / "plugin.json").write_text(
            json.dumps(manifest, indent=2, ensure_ascii=False) + "\n",
            encoding="utf-8",
        )
        (resources_dir / "syntax.json").write_text(
            json.dumps(syntax, indent=2, ensure_ascii=False) + "\n",
            encoding="utf-8",
        )
        emitted += 1

    return emitted


def main() -> int:
    parser = argparse.ArgumentParser(description="Generate declarative MacIDEA language plugins.")
    parser.add_argument("--pack", type=pathlib.Path, default=pathlib.Path(__file__).with_name("pack.json"))
    parser.add_argument("--output", type=pathlib.Path, required=True)
    parser.add_argument("--plugin-id", type=str, default=None)
    args = parser.parse_args()

    emitted = generate(args.pack, args.output, args.plugin_id)
    if args.plugin_id and emitted == 0:
        print(f"No declarative language pack matched {args.plugin_id}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
