#!/bin/zsh
set -euo pipefail

ROOT_DIR="${0:A:h:h}"
OUTPUT_PATH=""
APP_PATH="${MACIDEA_BENCH_APP:-/Applications/MacIDEA.app}"
RUST_ARCHIVE_OVERRIDE="${MACIDEA_RUST_ARCHIVE:-}"
SKIP_BUILD_CORE="${MACIDEA_BENCH_SKIP_BUILD_CORE:-0}"
COMPARE_PATH=""
REGRESSION_THRESHOLD="15"
FAIL_ON_REGRESSION="0"

while (( $# > 0 )); do
    case "$1" in
        --no-build-core)
            SKIP_BUILD_CORE="1"
            shift
            ;;
        --rust-archive)
            if (( $# < 2 )); then
                print -u2 -- "Missing value for --rust-archive"
                exit 2
            fi
            RUST_ARCHIVE_OVERRIDE="$2"
            shift 2
            ;;
        --app)
            if (( $# < 2 )); then
                print -u2 -- "Missing value for --app"
                exit 2
            fi
            APP_PATH="$2"
            shift 2
            ;;
        --compare)
            if (( $# < 2 )); then
                print -u2 -- "Missing value for --compare"
                exit 2
            fi
            COMPARE_PATH="$2"
            shift 2
            ;;
        --regression-threshold)
            if (( $# < 2 )); then
                print -u2 -- "Missing value for --regression-threshold"
                exit 2
            fi
            REGRESSION_THRESHOLD="$2"
            shift 2
            ;;
        --fail-on-regression)
            FAIL_ON_REGRESSION="1"
            shift
            ;;
        -h|--help)
            cat <<'USAGE'
Usage:
  scripts/bench-ffi-swift.sh [output.json] [options]

Options:
  --app <path>                   MacIDEA.app bundle path (default: $MACIDEA_BENCH_APP or /Applications/MacIDEA.app)
  --no-build-core                Reuse existing Release libmacidea_core.a without running cargo build
  --compare <baseline.json>      Compare output against a saved bench-ffi-swift.sh JSON baseline
  --regression-threshold <pct>   Regression alert threshold in % (default: 15)
  --fail-on-regression           Exit with code 1 when any tracked metric regresses past threshold
USAGE
            exit 0
            ;;
        -*)
            print -u2 -- "Unknown option: $1"
            exit 2
            ;;
        *)
            if [[ -z "$OUTPUT_PATH" ]]; then
                OUTPUT_PATH="$1"
            else
                print -u2 -- "Unexpected positional argument: $1"
                exit 2
            fi
            shift
            ;;
    esac
done

if [[ -z "$OUTPUT_PATH" ]]; then
    OUTPUT_PATH="$ROOT_DIR/.build/bench-ffi-swift.json"
fi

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

# Ensure Release Rust Core static library is up to date (honoring MACIDEA_RUST_TARGET_DIR or explicit --rust-archive)
RUST_TARGET_DIR="${MACIDEA_RUST_TARGET_DIR:-$ROOT_DIR/rust/target/macos}"
if [[ -n "$RUST_ARCHIVE_OVERRIDE" ]]; then
    RUST_ARCHIVE="$RUST_ARCHIVE_OVERRIDE"
else
    RUST_ARCHIVE="$RUST_TARGET_DIR/release/libmacidea_core.a"
    if [[ "$SKIP_BUILD_CORE" != "1" || ! -f "$RUST_ARCHIVE" ]]; then
        "$ROOT_DIR/scripts/build-rust-core.sh" --release >/dev/null
    fi
fi
if [[ ! -f "$RUST_ARCHIVE" ]]; then
    print -u2 -- "Release Rust archive missing: $RUST_ARCHIVE"
    exit 1
fi
RUST_SHA256="$(/usr/bin/shasum -a 256 "$RUST_ARCHIVE" | awk '{print $1}')"

HOST_ARCH="$(uname -m)"
HOST_TRIPLE="${HOST_ARCH}-apple-darwin"
if [[ "$HOST_ARCH" == "arm64" ]]; then
    HOST_TRIPLE="aarch64-apple-darwin"
fi

# Locate Release sidecars (explicit override > target app bundle > local Cargo release outputs)
DB_SIDECAR="${MACIDEA_DB_SIDECAR:-}"
HTTP_SIDECAR="${MACIDEA_HTTP_SIDECAR:-}"
if [[ -z "$DB_SIDECAR" ]]; then
    for cand in \
        "$APP_PATH/Contents/Helpers/macidea-db-sidecar" \
        "$RUST_TARGET_DIR/$HOST_TRIPLE/release/macidea-db-sidecar" \
        "$ROOT_DIR/rust/target/$HOST_TRIPLE/release/macidea-db-sidecar" \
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
        "$RUST_TARGET_DIR/$HOST_TRIPLE/release/macidea-http-sidecar" \
        "$ROOT_DIR/rust/target/$HOST_TRIPLE/release/macidea-http-sidecar" \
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

if [[ -n "$COMPARE_PATH" ]]; then
    CMP_ARGS=(
        --compare-only "$OUTPUT_PATH" "$COMPARE_PATH"
        --regression-threshold "$REGRESSION_THRESHOLD"
    )
    if [[ "$FAIL_ON_REGRESSION" == "1" ]]; then
        CMP_ARGS+=(--fail-on-regression)
    fi
    node "$ROOT_DIR/scripts/bench-integration-baseline.mjs" "${CMP_ARGS[@]}"
fi
