#!/bin/zsh
set -euo pipefail

ROOT_DIR="${0:A:h:h}"
PROFILE="debug"
TARGET=""
while [[ $# -gt 0 ]]; do
    case "$1" in
        --release) PROFILE="release"; shift ;;
        --debug) PROFILE="debug"; shift ;;
        --target) TARGET="$2"; shift 2 ;;
        *) print -u2 -- "Usage: $0 [--debug|--release] [--target rust-target]"; exit 2 ;;
    esac
done

cd "$ROOT_DIR"
export MACOSX_DEPLOYMENT_TARGET="${MACOSX_DEPLOYMENT_TARGET:-13.0}"
export CARGO_TARGET_DIR="${MACIDEA_RUST_TARGET_DIR:-$ROOT_DIR/rust/target/macos}"
if [[ -n "$TARGET" ]]; then
    TARGET_LIBDIR="$(rustc --print target-libdir --target "$TARGET")"
    if [[ ! -d "$TARGET_LIBDIR" || -z "$(find "$TARGET_LIBDIR" -maxdepth 1 -name 'libcore-*.rlib' -print -quit)" ]]; then
        print -u2 -- "Rust target $TARGET is not installed; install it with: rustup target add $TARGET"
        exit 1
    fi
fi
if [[ -n "${RUSTFLAGS:-}" ]]; then
    export RUSTFLAGS="$RUSTFLAGS -C link-arg=-mmacosx-version-min=$MACOSX_DEPLOYMENT_TARGET"
else
    export RUSTFLAGS="-C link-arg=-mmacosx-version-min=$MACOSX_DEPLOYMENT_TARGET"
fi
BUILD_ARGS=(build --manifest-path rust/Cargo.toml -p macidea-core)
OUTPUT_DIR="$CARGO_TARGET_DIR"
if [[ -n "$TARGET" ]]; then
    BUILD_ARGS+=(--target "$TARGET")
    OUTPUT_DIR+="/$TARGET"
fi
if [[ "$PROFILE" == "release" ]]; then
    BUILD_ARGS+=(--release)
fi
cargo "${BUILD_ARGS[@]}"
if [[ "$PROFILE" == release && -f "$OUTPUT_DIR/$PROFILE/libmacidea_core.dylib" ]]; then
    # The GUI links the archive statically. Stamp the companion dylib produced by
    # this same Cargo invocation so the separate C ABI benchmark can verify it.
    node --input-type=module - "$OUTPUT_DIR/$PROFILE/libmacidea_core.dylib" <<'JS'
import { execFileSync } from 'node:child_process';
import { createHash, randomUUID } from 'node:crypto';
import { readFileSync, renameSync, writeFileSync } from 'node:fs';
const file = process.argv[2];
const git = (...args) => execFileSync('git', args, { encoding: 'utf8', stdio: ['ignore', 'pipe', 'ignore'] }).trim();
let revision = null, dirty = null;
try {
    revision = git('rev-parse', '--verify', 'HEAD');
    dirty = git('status', '--porcelain', '--untracked-files=normal') !== '';
} catch { /* Exported source trees have no Git provenance. */ }
const sha256 = createHash('sha256').update(readFileSync(file)).digest('hex');
const stamp = file + '.build.json', tmp = stamp + '.' + randomUUID();
writeFileSync(tmp, JSON.stringify({ revision, dirty, configuration: 'release', sha256 }) + '\n', { flag: 'wx' });
renameSync(tmp, stamp);
JS
fi
"$ROOT_DIR/scripts/prepare-rust-core-link.sh" "$OUTPUT_DIR/$PROFILE/libmacidea_core.a"
