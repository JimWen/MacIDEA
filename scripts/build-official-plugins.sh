#!/bin/zsh

set -euo pipefail

ROOT_DIR="${0:A:h:h}"
CONFIGURATION="debug"
TRIPLE=""
OUTPUT_DIR=""
SIGNING_IDENTITY="${MACIDEA_CODESIGN_IDENTITY:--}"
PLUGIN_ID=""

while [[ $# -gt 0 ]]; do
    case "$1" in
        --configuration) CONFIGURATION="$2"; shift 2 ;;
        --triple) TRIPLE="$2"; shift 2 ;;
        --output) OUTPUT_DIR="$2"; shift 2 ;;
        --plugin-id) PLUGIN_ID="$2"; shift 2 ;;
        *) print -u2 -- "Usage: $0 --triple triple [--configuration debug|release] [--output directory] [--plugin-id id]"; exit 2 ;;
    esac
done

if [[ "$CONFIGURATION" != "debug" && "$CONFIGURATION" != "release" ]]; then
    print -u2 -- "Unsupported configuration: $CONFIGURATION"
    exit 2
fi
case "$TRIPLE" in
    arm64-apple-macosx) TARGET="arm64-apple-macosx13.0" ;;
    x86_64-apple-macosx) TARGET="x86_64-apple-macosx13.0" ;;
    *) print -u2 -- "Unsupported macOS Swift triple: $TRIPLE"; exit 2 ;;
esac

BUILD_DIR="$ROOT_DIR/.build/$TRIPLE/$CONFIGURATION"
if [[ -e "$BUILD_DIR/Modules/MacIDEAModuleAPI.swiftmodule" && \
      -e "$BUILD_DIR/Modules/MacIDEACoreContracts.swiftmodule" && \
      -e "$BUILD_DIR/Modules/MacIDEALanguageExtensionSupport.swiftmodule" ]]; then
    MODULE_DIR="$BUILD_DIR/Modules"
else
    # New SwiftPM layouts put module bundles beside the executable.
    MODULE_DIR="$BUILD_DIR"
fi
if [[ ! -e "$MODULE_DIR/MacIDEAModuleAPI.swiftmodule" \
    || ! -e "$MODULE_DIR/MacIDEACoreContracts.swiftmodule" \
    || ! -e "$MODULE_DIR/MacIDEALanguageExtensionSupport.swiftmodule" ]]; then
    print -u2 -- "Build MacIDEA for $TRIPLE ($CONFIGURATION) before packaging official plugins"
    exit 1
fi

if [[ -z "$OUTPUT_DIR" ]]; then
    OUTPUT_DIR="$BUILD_DIR/OfficialPlugins"
fi
SDK_PATH="${SDKROOT:-$(/usr/bin/xcrun --sdk macosx --show-sdk-path)}"
if ! SWIFT_COMPILER=$(command -v swiftc); then
    print -u2 -- "Swift compiler is not available on PATH"
    exit 1
fi

mkdir -p "$OUTPUT_DIR"
if [[ -n "$PLUGIN_ID" ]]; then
    if [[ -f "$OUTPUT_DIR/$PLUGIN_ID/plugin.json" ]]; then
        rm -rf "$OUTPUT_DIR/$PLUGIN_ID"
    fi
else
    for stale_package in "$OUTPUT_DIR"/*(/N); do
        [[ -f "$stale_package/plugin.json" ]] || continue
        rm -rf "$stale_package"
    done
fi
matched=0
for plugin_source in "$ROOT_DIR"/Plugins/mac/Official/*(/N); do
    manifest="$plugin_source/plugin.json"
    [[ -f "$manifest" ]] || continue
    package_id=$(/usr/bin/plutil -extract id raw "$manifest")
    if [[ -n "$PLUGIN_ID" && "$package_id" != "$PLUGIN_ID" ]]; then
        continue
    fi
    entrypoint_kind=$(/usr/bin/plutil -extract entrypoint.kind raw "$manifest")
    matched=$((matched + 1))
    package_dir="$OUTPUT_DIR/$package_id"
    rm -rf "$package_dir"
    mkdir -p "$package_dir"
    cp "$manifest" "$package_dir/plugin.json"
    if [[ -d "$plugin_source/Resources" ]]; then
        cp -R "$plugin_source/Resources" "$package_dir/Resources"
    fi
    if [[ "$entrypoint_kind" == "declarative" ]]; then
        continue
    fi
    info_plist="$plugin_source/Info.plist"
    if [[ ! -f "$info_plist" ]]; then
        print -u2 -- "Official native plugin $package_id is missing Info.plist"
        exit 1
    fi
    module_suffix="${plugin_source:t}"
    source_dir="$plugin_source/Sources/MacIDEA${module_suffix}Module"
    source_files=("$source_dir"/**/*.swift(N))
    if (( ${#source_files[@]} == 0 )); then
        print -u2 -- "Official plugin $package_id has no Swift sources at $source_dir"
        exit 1
    fi
    bundle_name=$(/usr/bin/plutil -extract entrypoint.bundlePath raw "$manifest")
    executable_name=$(/usr/bin/plutil -extract CFBundleExecutable raw "$info_plist")
    bundle_dir="$package_dir/$bundle_name"
    executable_dir="$bundle_dir/Contents/MacOS"

    mkdir -p "$executable_dir"
    cp "$info_plist" "$bundle_dir/Contents/Info.plist"

    plugin_opt_flags=()
    if [[ "$CONFIGURATION" == "release" ]]; then
        plugin_opt_flags=(-O -whole-module-optimization)
    fi

    "$SWIFT_COMPILER" \
        -emit-library \
        -parse-as-library \
        -module-name "MacIDEA${module_suffix}Plugin" \
        -swift-version 6 \
        -target "$TARGET" \
        -sdk "$SDK_PATH" \
        -I "$MODULE_DIR" \
        "${plugin_opt_flags[@]}" \
        -Xlinker -undefined \
        -Xlinker dynamic_lookup \
        "${source_files[@]}" \
        -o "$executable_dir/$executable_name"

    if [[ -f "$plugin_source/sidecars.json" ]]; then
        cp "$plugin_source/sidecars.json" "$package_dir/sidecars.json"
        rust_target=$([[ "$TRIPLE" == "arm64-apple-macosx" ]] && print "aarch64-apple-darwin" || print "x86_64-apple-darwin")
        expected_arch=$([[ "$TRIPLE" == "arm64-apple-macosx" ]] && print "arm64" || print "x86_64")
        cargo_target_root="${CARGO_TARGET_DIR:-$ROOT_DIR/rust/target}"
        sidecar_bins=($(/usr/bin/python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print("\n".join(s["executable"] for s in d.get("sidecars",[])))' "$plugin_source/sidecars.json"))
        for sidecar_bin in "${sidecar_bins[@]}"; do
            [[ -n "$sidecar_bin" ]] || continue
            sidecar_src=""
            for candidate in \
                "$cargo_target_root/$rust_target/$CONFIGURATION/$sidecar_bin" \
                "$cargo_target_root/macos/$rust_target/$CONFIGURATION/$sidecar_bin"; do
                if [[ -x "$candidate" ]] && /usr/bin/lipo "$candidate" -verify_arch "$expected_arch" >/dev/null 2>&1; then
                    sidecar_src="$candidate"
                    break
                fi
            done
            if [[ -n "$sidecar_src" ]]; then
                mkdir -p "$package_dir/bin"
                cp "$sidecar_src" "$package_dir/bin/$sidecar_bin"
                chmod +x "$package_dir/bin/$sidecar_bin"
                /usr/bin/codesign --force --sign "$SIGNING_IDENTITY" "$package_dir/bin/$sidecar_bin"
            elif [[ "$CONFIGURATION" == "release" && "${MACIDEA_SKIP_HTTP_SIDECAR:-0}" != "1" ]]; then
                print -u2 -- "Missing release sidecar executable $sidecar_bin for plugin $package_id ($rust_target / $expected_arch)"
                exit 1
            fi
        done
    fi

    /usr/bin/codesign --force --sign "$SIGNING_IDENTITY" "$bundle_dir"
done

LANGUAGE_PACK_GENERATOR="$ROOT_DIR/Plugins/mac/Official/LanguagePacks/generate-packages.py"
if [[ -f "$LANGUAGE_PACK_GENERATOR" ]]; then
    if [[ -n "$PLUGIN_ID" ]]; then
        if (( matched == 0 )); then
            /usr/bin/python3 "$LANGUAGE_PACK_GENERATOR" --output "$OUTPUT_DIR" --plugin-id "$PLUGIN_ID"
            if [[ -f "$OUTPUT_DIR/$PLUGIN_ID/plugin.json" ]]; then
                matched=$((matched + 1))
            fi
        fi
    else
        /usr/bin/python3 "$LANGUAGE_PACK_GENERATOR" --output "$OUTPUT_DIR"
        matched=$((matched + 1))
    fi
fi

if (( matched == 0 )); then
    if [[ -n "$PLUGIN_ID" ]]; then
        print -u2 -- "No official plugin matched $PLUGIN_ID"
        exit 1
    fi
fi
print -r -- "$OUTPUT_DIR"
