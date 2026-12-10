#!/bin/zsh
set -euo pipefail

ROOT_DIR="${0:A:h:h}"
PROFILE="debug"
TARGET=""
APP_ARCHIVE=false
while [[ $# -gt 0 ]]; do
    case "$1" in
        --release) PROFILE="release"; shift ;;
        --debug) PROFILE="debug"; shift ;;
        --app-archive) APP_ARCHIVE=true; shift ;;
        --target) TARGET="$2"; shift 2 ;;
        *) print -u2 -- "Usage: $0 [--debug|--release] [--target rust-target] [--app-archive]"; exit 2 ;;
    esac
done

cd "$ROOT_DIR"
export MACOSX_DEPLOYMENT_TARGET="${MACOSX_DEPLOYMENT_TARGET:-13.0}"
if [[ -n "$TARGET" ]]; then
    TARGET_LIBDIR="$(rustc --print target-libdir --target "$TARGET")"
    if [[ ! -d "$TARGET_LIBDIR" || -z "$(find "$TARGET_LIBDIR" -maxdepth 1 -name 'libcore-*.rlib' -print -quit)" ]]; then
        print -u2 -- "Rust target $TARGET is not installed; install it with: rustup target add $TARGET"
        exit 1
    fi
fi
if [[ "$APP_ARCHIVE" == true ]]; then
    # Keep the rlib alongside the app's static archive to preserve the usual
    # link-time optimization path. Only standalone callers need the cdylib.
    export CARGO_TARGET_DIR="${MACIDEA_RUST_TARGET_DIR:-${CARGO_TARGET_DIR:-$ROOT_DIR/rust/target}}"
    BUILD_ARGS=(rustc --lib --crate-type staticlib,rlib)
else
    export CARGO_TARGET_DIR="${MACIDEA_RUST_TARGET_DIR:-$ROOT_DIR/rust/target/macos}"
    export RUSTFLAGS="${RUSTFLAGS:+$RUSTFLAGS }-C link-arg=-mmacosx-version-min=$MACOSX_DEPLOYMENT_TARGET"
    BUILD_ARGS=(build)
fi
BUILD_ARGS+=(--manifest-path rust/Cargo.toml -p macidea-core)
OUTPUT_DIR="$CARGO_TARGET_DIR"
if [[ -n "$TARGET" ]]; then
    BUILD_ARGS+=(--target "$TARGET")
    OUTPUT_DIR+="/$TARGET"
fi
if [[ "$PROFILE" == "release" ]]; then
    BUILD_ARGS+=(--release)
fi
cargo "${BUILD_ARGS[@]}"
"$ROOT_DIR/scripts/prepare-rust-core-link.sh" "$OUTPUT_DIR/$PROFILE/libmacidea_core.a"
