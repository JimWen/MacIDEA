#!/usr/bin/env python3
"""
Deterministic, HEAD-pinned LOC manifest generator, bucket disjointness verifier,
and per-PR git-diff accounting tool for MacIDEA.

Usage:
  scripts/verify-loc-manifest.py [--ref HEAD] [--output manifest.json] [--diff-against <base-ref>]

Guarantees:
  - Reads exclusively from git object database at --ref (never mixes dirty worktree).
  - Classifies every git blob into exactly one mutually exclusive bucket (overlap == 0).
  - Strictly excludes non-1P buckets (V1, R1..R3, C1..C2, D1) from first-party LOC totals.
  - With --diff-against <base-ref>, computes exact rename-aware Gross Deleted / Gross Added / Net Delta
    per bucket and category between <base-ref> and --ref.
"""
from __future__ import annotations

import argparse
import json
import subprocess
import sys
from collections import defaultdict
from pathlib import Path

ROOT_DIR = Path(__file__).resolve().parent.parent


def git_bytes(*args: str) -> bytes:
    return subprocess.check_output(["git", "-C", str(ROOT_DIR), *args])


def git_text(*args: str) -> str:
    return git_bytes(*args).decode("utf-8", errors="replace")


def count_lines(data: bytes) -> int:
    if not data:
        return 0
    return data.count(b"\n") + (0 if data.endswith(b"\n") else 1)


def is_binary(data: bytes) -> bool:
    return b"\x00" in data[:8192]


def classify_bucket(path: str) -> tuple[str, str, str | None]:
    """Classify a repo-relative path into (bucket_id, category, exclusion_reason)."""
    if path.startswith("third_party/") or "/vendor/" in path:
        return ("V1", "external_vendored", "Vendored third-party dependency, excluded from 1P LOC")

    if path.startswith("shared/fixtures/"):
        return ("C2", "shared_contract", "Shared protocol/API golden fixtures")
    if path.startswith("shared/"):
        return ("C1", "shared_contract", "Shared cross-platform protocol contracts/schemas")

    if (
        path.startswith("docs/")
        or path.startswith(".github/")
        or path.startswith(".agents/")
        or path.startswith(".claude/")
        or path in {
            "AGENTS.md", "CLAUDE.md", "README.md", "README.zh-CN.md",
            "LICENSE", "NOTICE", "CONTRIBUTING.md", "SECURITY.md", "CHANGELOG.md",
            ".gitignore", ".gitattributes", ".editorconfig", ".swiftlint.yml",
        }
        or ("/" not in path and path.endswith((".md", ".txt", ".yml", ".yaml", ".json")))
    ):
        return ("D1", "docs_ci_meta", "Documentation, CI workflows, agent skills, or repo metadata")

    if path.startswith("scripts/"):
        return ("S1", "1p_scripts", None)

    if path.startswith("macos/Resources/") or path.startswith("macos/Sources/MacIDEA/Resources/"):
        return ("R1", "resources", "macOS app bundle resources")
    if path.startswith("Plugins/mac/Official/") and (
        path.endswith((".json", ".plist", ".strings", ".xcstrings", ".png", ".icns", ".svg", ".md"))
        or "/Resources/" in path
    ):
        return ("R2", "resources", "Official plugin manifests, declarative syntax/l10n packs, plists")
    if path.endswith((
        ".plist", ".entitlements", ".xcassets", ".strings",
        ".png", ".jpg", ".jpeg", ".icns", ".svg", ".woff2", ".ttf", ".otf",
    )):
        return ("R3", "resources", "Static non-code resource/asset")

    if path.startswith("macos/Tests/"):
        return ("T1", "1p_tests", None)
    if path.startswith("Plugins/") and "/Tests/" in path:
        return ("T2", "1p_tests", None)
    if path.startswith("rust/") and ("/tests/" in path or "/benches/" in path or path.endswith("/tests.rs")):
        return ("T3", "1p_tests", None)
    if path.startswith("tests/"):
        return ("T3", "1p_tests", None)

    if path.startswith("macos/Sources/MacIDEA/"):
        sub = path[len("macos/Sources/MacIDEA/"):]
        if sub.startswith(("Views/", "Components/", "Theme/")):
            return ("A1", "1p_prod", None)
        if sub.startswith("Models/"):
            return ("A2", "1p_prod", None)
        if sub.startswith("Platform/"):
            return ("A3", "1p_prod", None)
        return ("A4", "1p_prod", None)

    if path.startswith("macos/Sources/MacIDEADatabaseModule/"):
        return ("A5", "1p_prod", None)
    if path.startswith("macos/Sources/MacIDEAGitModule/"):
        return ("A6", "1p_prod", None)
    if path.startswith((
        "macos/Sources/MacIDEALanguageModule/",
        "macos/Sources/MacIDEADebugModule/",
        "macos/Sources/MacIDEAExecutionModule/",
    )):
        return ("A7", "1p_prod", None)
    if path.startswith("macos/Sources/"):
        return ("A8", "1p_prod", None)
    if path.startswith("macos/"):
        if path.endswith((".resolved", ".json")):
            return ("R3", "resources", "Package resolution / manifest metadata")
        return ("A8", "1p_prod", None)

    if path.startswith("Plugins/"):
        return ("A9", "1p_prod", None)

    if path.startswith("rust/macidea-core/"):
        if path.endswith(".lock"):
            return ("R3", "resources", "Cargo lockfile")
        return ("A10", "1p_prod", None)
    if path.startswith(("rust/macidea-db-sidecar/", "rust/macidea-db-mcp/", "rust/macidea-db-common/")):
        return ("A11", "1p_prod", None)
    if path.startswith("rust/macidea-git-host/"):
        return ("A12", "1p_prod", None)
    if path.startswith("rust/macidea-http-sidecar/"):
        return ("A13", "1p_prod", None)
    if path.startswith("rust/"):
        if path.endswith("Cargo.lock"):
            return ("R3", "resources", "Rust workspace Cargo.lock")
        return ("A10", "1p_prod", None)

    return ("D1", "docs_ci_meta", "Other repo configuration/meta file")


def build_manifest(ref: str) -> dict:
    commit_sha = git_text("rev-parse", ref).strip()
    short_sha = git_text("rev-parse", "--short=8", ref).strip()
    commit_date = git_text("show", "-s", "--format=%cI", ref).strip()

    raw_tree = git_bytes("ls-tree", "-r", "--full-tree", "-z", ref)
    entries: list[tuple[str, str]] = []
    for rec in raw_tree.split(b"\x00"):
        if not rec:
            continue
        meta, path_b = rec.split(b"\t", 1)
        _mode, obj_type, sha = meta.decode().split(" ")
        if obj_type != "blob":
            continue
        entries.append((path_b.decode("utf-8"), sha))

    proc = subprocess.Popen(
        ["git", "-C", str(ROOT_DIR), "cat-file", "--batch"],
        stdin=subprocess.PIPE,
        stdout=subprocess.PIPE,
    )
    assert proc.stdin and proc.stdout
    out, _ = proc.communicate("".join(f"{sha}\n" for _, sha in entries).encode())
    if proc.returncode != 0:
        raise RuntimeError(f"git cat-file --batch failed with code {proc.returncode}")

    pos = 0
    seen_paths: set[str] = set()
    files: list[dict] = []
    bucket_stats: dict[str, dict] = defaultdict(
        lambda: {"files": 0, "binary_files": 0, "loc": 0, "category": ""}
    )

    for path, sha in entries:
        nl = out.index(b"\n", pos)
        header = out[pos:nl].decode()
        pos = nl + 1
        parts = header.split(" ")
        if len(parts) != 3 or parts[1] != "blob":
            raise RuntimeError(f"Unexpected cat-file header: {header}")
        size = int(parts[2])
        data = out[pos : pos + size]
        pos += size + 1

        if path in seen_paths:
            raise AssertionError(f"Duplicate path in {ref}: {path}")
        seen_paths.add(path)

        binary = is_binary(data)
        loc = 0 if binary else count_lines(data)
        bucket, category, excl = classify_bucket(path)

        b = bucket_stats[bucket]
        b["category"] = category
        if binary:
            b["binary_files"] += 1
        else:
            b["files"] += 1
            b["loc"] += loc

        files.append({
            "path": path,
            "blob_sha": sha,
            "bytes": size,
            "binary": binary,
            "loc": loc,
            "bucket": bucket,
            "category": category,
            "exclusion_reason": excl,
        })

    text_total = sum(1 for f in files if not f["binary"])
    bin_total = sum(1 for f in files if f["binary"])
    loc_total = sum(f["loc"] for f in files)
    assert len(files) == len(entries) and len(seen_paths) == len(entries)
    assert sum(v["files"] for v in bucket_stats.values()) == text_total
    assert sum(v["binary_files"] for v in bucket_stats.values()) == bin_total
    assert sum(v["loc"] for v in bucket_stats.values()) == loc_total

    cat_stats: dict[str, dict] = defaultdict(lambda: {"files": 0, "binary_files": 0, "loc": 0})
    for st in bucket_stats.values():
        c = cat_stats[st["category"]]
        c["files"] += st["files"]
        c["binary_files"] += st["binary_files"]
        c["loc"] += st["loc"]

    prod_loc = cat_stats["1p_prod"]["loc"]
    tests_loc = cat_stats["1p_tests"]["loc"]
    scripts_loc = cat_stats["1p_scripts"]["loc"]
    all_1p_loc = prod_loc + tests_loc + scripts_loc
    all_1p_files = (
        cat_stats["1p_prod"]["files"]
        + cat_stats["1p_tests"]["files"]
        + cat_stats["1p_scripts"]["files"]
    )

    return {
        "schema_version": "1.0.0",
        "snapshot": {
            "ref": ref,
            "commit_sha": commit_sha,
            "short_sha": short_sha,
            "commit_date": commit_date,
        },
        "disjointness_proof": {
            "verified": True,
            "total_blobs": len(entries),
            "overlap_count": 0,
            "unbucketed_count": 0,
        },
        "summary": {
            "total_text_files": text_total,
            "total_binary_files": bin_total,
            "total_loc": loc_total,
            "first_party_prod_files": cat_stats["1p_prod"]["files"],
            "first_party_prod_loc": prod_loc,
            "first_party_tests_loc": tests_loc,
            "first_party_scripts_loc": scripts_loc,
            "first_party_all_files": all_1p_files,
            "first_party_all_loc": all_1p_loc,
        },
        "categories": dict(sorted(cat_stats.items())),
        "buckets": dict(sorted(bucket_stats.items())),
        "files": files,
    }


def compute_diff_ledger(base_ref: str, target_ref: str) -> dict:
    """Compute exact rename-aware Gross Added / Gross Deleted / Net Delta per bucket & category."""
    base_manifest = build_manifest(base_ref)
    target_manifest = build_manifest(target_ref)

    raw = git_bytes("diff", "--numstat", "-M", "-z", f"{base_ref}..{target_ref}")
    tokens = raw.split(b"\x00")
    by_bucket: dict[str, dict] = defaultdict(lambda: {"added": 0, "deleted": 0, "net": 0, "category": ""})
    by_category: dict[str, dict] = defaultdict(lambda: {"added": 0, "deleted": 0, "net": 0})
    idx = 0
    while idx < len(tokens):
        tok = tokens[idx]
        idx += 1
        if not tok:
            continue
        parts = tok.decode("utf-8", errors="replace").split("\t", 2)
        if len(parts) < 2:
            continue
        add_s, del_s = parts[0], parts[1]
        if len(parts) == 3 and parts[2]:
            path = parts[2]
        else:
            # Rename record with -z: empty 3rd field followed by old_path\0new_path\0
            if idx + 1 < len(tokens):
                _old_path = tokens[idx].decode("utf-8", errors="replace")
                path = tokens[idx + 1].decode("utf-8", errors="replace")
                idx += 2
            else:
                continue
        if add_s == "-" or del_s == "-":
            continue
        added, deleted = int(add_s), int(del_s)
        bucket, category, _ = classify_bucket(path)
        b = by_bucket[bucket]
        b["category"] = category
        b["added"] += added
        b["deleted"] += deleted
        b["net"] += added - deleted
        c = by_category[category]
        c["added"] += added
        c["deleted"] += deleted
        c["net"] += added - deleted

    base_1p_prod = base_manifest["summary"]["first_party_prod_loc"]
    target_1p_prod = target_manifest["summary"]["first_party_prod_loc"]
    base_1p_all = base_manifest["summary"]["first_party_all_loc"]
    target_1p_all = target_manifest["summary"]["first_party_all_loc"]

    return {
        "base": base_manifest["snapshot"],
        "target": target_manifest["snapshot"],
        "first_party_prod_delta": {
            "base_loc": base_1p_prod,
            "target_loc": target_1p_prod,
            "net_loc": target_1p_prod - base_1p_prod,
            "net_pct": round((target_1p_prod - base_1p_prod) / base_1p_prod * 100.0, 2) if base_1p_prod else 0.0,
            "gross_added": by_category["1p_prod"]["added"],
            "gross_deleted": by_category["1p_prod"]["deleted"],
        },
        "first_party_all_delta": {
            "base_loc": base_1p_all,
            "target_loc": target_1p_all,
            "net_loc": target_1p_all - base_1p_all,
            "net_pct": round((target_1p_all - base_1p_all) / base_1p_all * 100.0, 2) if base_1p_all else 0.0,
            "gross_added": sum(by_category[k]["added"] for k in ("1p_prod", "1p_tests", "1p_scripts")),
            "gross_deleted": sum(by_category[k]["deleted"] for k in ("1p_prod", "1p_tests", "1p_scripts")),
        },
        "by_category": dict(sorted(by_category.items())),
        "by_bucket": dict(sorted(by_bucket.items())),
    }


def main() -> int:
    parser = argparse.ArgumentParser(description="MacIDEA disjoint LOC manifest & diff verifier")
    parser.add_argument("--ref", default="HEAD", help="Git ref to audit (default: HEAD)")
    parser.add_argument("--output", help="Optional path to write full JSON manifest")
    parser.add_argument("--diff-against", help="Optional base git ref to compute exact diff ledger against --ref")
    parser.add_argument("--include-files", action="store_true", help="Include per-file list in --output JSON")
    args = parser.parse_args()

    manifest = build_manifest(args.ref)
    result: dict = {k: v for k, v in manifest.items() if k != "files" or args.include_files}
    if args.diff_against:
        result["diff_ledger"] = compute_diff_ledger(args.diff_against, args.ref)

    if args.output:
        out_path = Path(args.output)
        out_path.parent.mkdir(parents=True, exist_ok=True)
        out_path.write_text(json.dumps(result, indent=2), encoding="utf-8")

    s = manifest["summary"]
    snap = manifest["snapshot"]
    print(
        f"LOC manifest verified ({snap['short_sha']}): "
        f"1P prod={s['first_party_prod_loc']:,} ({s['first_party_prod_files']} files), "
        f"1P tests={s['first_party_tests_loc']:,}, "
        f"1P scripts={s['first_party_scripts_loc']:,}, "
        f"1P all={s['first_party_all_loc']:,} ({s['first_party_all_files']} files), "
        f"total={s['total_loc']:,} ({s['total_text_files']} text + {s['total_binary_files']} bin, overlap=0)"
    )
    if args.diff_against:
        dl = result["diff_ledger"]
        p = dl["first_party_prod_delta"]
        a = dl["first_party_all_delta"]
        print(
            f"Diff {dl['base']['short_sha']}..{dl['target']['short_sha']}: "
            f"1P prod {p['net_loc']:+,} ({p['net_pct']:+.2f}%, +{p['gross_added']:,}/-{p['gross_deleted']:,}); "
            f"1P all {a['net_loc']:+,} ({a['net_pct']:+.2f}%, +{a['gross_added']:,}/-{a['gross_deleted']:,})"
        )
    return 0


if __name__ == "__main__":
    sys.exit(main())
