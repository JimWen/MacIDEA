#!/bin/zsh

set -euo pipefail

ROOT_DIR="${0:A:h:h}"
ARCH="${MACIDEA_ARCH:-$(uname -m)}"
CONFIGURATION="${MACIDEA_RUST_CONFIGURATION:-release}"
MANIFEST="$ROOT_DIR/rust/Cargo.toml"
TARGET_ROOT="${CARGO_TARGET_DIR:-$ROOT_DIR/rust/target}"

export MACOSX_DEPLOYMENT_TARGET="${MACOSX_DEPLOYMENT_TARGET:-13.0}"

build_arch() {
    local architecture="$1"
    local target
    case "$architecture" in
        arm64) target="aarch64-apple-darwin" ;;
        x86_64) target="x86_64-apple-darwin" ;;
        *) print -u2 -- "Unsupported HTTP sidecar architecture: $architecture"; return 1 ;;
    esac
    local rust_sysroot
    rust_sysroot=$(rustc --print sysroot)
    if [[ ! -d "$rust_sysroot/lib/rustlib/$target" ]]; then
        print -u2 -- "Rust target $target is not installed. Install it with: rustup target add $target"
        return 2
    fi
    if [[ "$CONFIGURATION" == "release" ]]; then
        cargo build --manifest-path "$MANIFEST" --release --target "$target" -p macidea-http-sidecar >&2
        print -r -- "$TARGET_ROOT/$target/release/macidea-http-sidecar"
    else
        cargo build --manifest-path "$MANIFEST" --target "$target" -p macidea-http-sidecar >&2
        print -r -- "$TARGET_ROOT/$target/debug/macidea-http-sidecar"
    fi
}

case "$ARCH" in
    arm64|x86_64)
        build_arch "$ARCH"
        ;;
    universal)
        build_arch arm64 >/dev/null
        build_arch x86_64 >/dev/null
        print -r -- "$TARGET_ROOT/aarch64-apple-darwin/$CONFIGURATION/macidea-http-sidecar"
        ;;
    *)
        print -u2 -- "Unsupported HTTP sidecar architecture: $ARCH"
        exit 1
        ;;
esac
