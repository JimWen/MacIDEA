#!/bin/zsh
set -euo pipefail

ROOT_DIR="${0:A:h:h}"
OUTPUT_PATH="${1:-$ROOT_DIR/.build/bench-ffi-swift.json}"
APP_PATH="${MACIDEA_BENCH_APP:-/Applications/MacIDEA.app}"

cd "$ROOT_DIR"

# Resolve Cargo via PATH, configurable MACIDEA_CARGO_BIN, $HOME/.cargo/bin, or rustup (no hardcoded local paths)
if ! command -v cargo >/dev/null 2>&1; then
    if [[ -n "${MACIDEA_CARGO_BIN:-}" && -x "${MACIDEA_CARGO_BIN}" ]]; then
        export PATH="${MACIDEA_CARGO_BIN:h}:$PATH"
    elif [[ -x "$HOME/.cargo/bin/cargo" ]]; then
        export PATH="$HOME/.cargo/bin:$PATH"
    elif command -v rustup >/dev/null 2>&1; then
        RUSTUP_CARGO="$(rustup which cargo 2>/dev/null || true)"
        [[ -x "$RUSTUP_CARGO" ]] && export PATH="${RUSTUP_CARGO:h}:$PATH"
    fi
fi

# Ensure Release Rust Core static library is up to date (honoring MACIDEA_RUST_TARGET_DIR)
RUST_TARGET_DIR="${MACIDEA_RUST_TARGET_DIR:-$ROOT_DIR/rust/target/macos}"
"$ROOT_DIR/scripts/build-rust-core.sh" --release >/dev/null
RUST_ARCHIVE="$RUST_TARGET_DIR/release/libmacidea_core.a"
if [[ ! -f "$RUST_ARCHIVE" ]]; then
    print -u2 -- "Release Rust archive missing: $RUST_ARCHIVE"
    exit 1
fi
RUST_SHA256="$(/usr/bin/shasum -a 256 "$RUST_ARCHIVE" | awk '{print $1}')"

# Ensure Release sidecars exist if cargo is available
DB_SIDECAR="${MACIDEA_DB_SIDECAR:-}"
HTTP_SIDECAR="${MACIDEA_HTTP_SIDECAR:-}"
if [[ -z "$DB_SIDECAR" ]]; then
    for cand in \
        "$APP_PATH/Contents/Helpers/macidea-db-sidecar" \
        "$ROOT_DIR/rust/target/aarch64-apple-darwin/release/macidea-db-sidecar" \
        "$ROOT_DIR/rust/target/release/macidea-db-sidecar"; do
        if [[ -x "$cand" ]]; then
            DB_SIDECAR="$cand"
            break
        fi
    done
fi
if [[ -z "$HTTP_SIDECAR" ]]; then
    for cand in \
        "$APP_PATH/Contents/Resources/OfficialPlugins/dev.macidea.plugin.http-client/bin/macidea-http-sidecar" \
        "$ROOT_DIR/rust/target/aarch64-apple-darwin/release/macidea-http-sidecar" \
        "$ROOT_DIR/rust/target/release/macidea-http-sidecar"; do
        if [[ -x "$cand" ]]; then
            HTTP_SIDECAR="$cand"
            break
        fi
    done
fi

HEAD_SHA="$(git rev-parse HEAD)"
DIRTY_FLAG="false"
if [[ -n "$(git status --porcelain=v1)" ]]; then
    DIRTY_FLAG="true"
fi

SDK_PATH="${SDKROOT:-$(xcrun --sdk macosx --show-sdk-path)}"
BENCH_BIN="$(mktemp -t macidea-bench-ffi-swift)"
UMBRELLA_HDR="$(mktemp -t macidea-bench-ffi-hdr).h"
trap 'rm -f "$BENCH_BIN" "$UMBRELLA_HDR"' EXIT
cat >"$UMBRELLA_HDR" <<EOF
#include "$ROOT_DIR/rust/macidea-core/include/macidea_core.h"
#include "$ROOT_DIR/rust/macidea-core/include/macidea_core_v2.h"
EOF

swiftc -O \
    -sdk "$SDK_PATH" \
    -import-objc-header "$UMBRELLA_HDR" \
    "$ROOT_DIR/scripts/bench-ffi-swift-driver.swift" \
    "$RUST_ARCHIVE" \
    -framework Security \
    -framework Foundation \
    -o "$BENCH_BIN"

ARGS=(
    --output "$OUTPUT_PATH"
    --head-sha "$HEAD_SHA"
    --dirty "$DIRTY_FLAG"
    --rust-sha256 "$RUST_SHA256"
)
if [[ -d "$APP_PATH" ]]; then
    ARGS+=(--app "$APP_PATH")
fi
if [[ -n "$DB_SIDECAR" ]]; then
    ARGS+=(--db-sidecar "$DB_SIDECAR")
fi
if [[ -n "$HTTP_SIDECAR" ]]; then
    ARGS+=(--http-sidecar "$HTTP_SIDECAR")
fi

"$BENCH_BIN" "${ARGS[@]}"
