#!/bin/zsh
set -euo pipefail

ROOT_DIR="${0:A:h:h}"
cd "$ROOT_DIR"

verify_existing=0
app_path=""
dmg_path=""
if [[ "${1:-}" == "--verify-existing" ]]; then
    if (( $# != 3 )); then
        print -u2 -- "Usage: $0 [--verify-existing <app_path> <dmg_path>]"
        exit 2
    fi
    verify_existing=1
    app_path="$2"
    dmg_path="$3"
elif (( $# != 0 )); then
    print -u2 -- "Usage: $0 [--verify-existing <app_path> <dmg_path>]"
    exit 2
fi

arch="${MACIDEA_ARCH:-universal}"
case "$arch" in
    universal) expected_arches=(arm64 x86_64) ;;
    arm64|x86_64) expected_arches=("$arch") ;;
    *)
        print -u2 -- "Unsupported verification architecture: $arch"
        exit 1
        ;;
esac

if (( verify_existing == 0 )); then
    temporary_directory=$(mktemp -d "${TMPDIR:-/tmp}/macidea-package-verification.XXXXXX")
    trap 'rm -rf -- "$temporary_directory"' EXIT
    dist_root="$temporary_directory/dist"
    package_log="$temporary_directory/package.log"
    dmg_log="$temporary_directory/dmg.log"

    env -u MACIDEA_JDK_ROOT \
        MACIDEA_ARCH="$arch" \
        MACIDEA_DIST_ROOT="$dist_root" \
        MACIDEA_CODESIGN_IDENTITY="-" \
        scripts/package-app.sh | tee "$package_log"

    app_path="$(tail -n 1 "$package_log")"
    suffix="-$arch"
    if [[ "$arch" == "universal" ]]; then suffix=""; fi
    expected_app_path="$dist_root/MacIDEA${suffix}.app"
    if [[ "$app_path" != "$expected_app_path" ]]; then
        print -u2 -- "Unexpected packaged app path: $app_path"
        exit 1
    fi

    MACIDEA_ARCH="$arch" \
        MACIDEA_DIST_ROOT="$dist_root" \
        MACIDEA_VERSION="ci-smoke" \
        scripts/create-dmg.sh | tee "$dmg_log"
    dmg_path="$(tail -n 1 "$dmg_log")"
    expected_dmg_path="$dist_root/MacIDEA-ci-smoke${suffix}.dmg"
    if [[ "$dmg_path" != "$expected_dmg_path" || ! -s "$dmg_path" ]]; then
        print -u2 -- "Disk image was not created at the expected path: $dmg_path"
        exit 1
    fi
else
    if [[ ! -d "$app_path" ]]; then
        print -u2 -- "Packaged app bundle is missing: $app_path"
        exit 1
    fi
    if [[ ! -s "$dmg_path" ]]; then
        print -u2 -- "Disk image is missing or empty: $dmg_path"
        exit 1
    fi
fi

required_executables=(
    "$app_path/Contents/MacOS/MacIDEA"
    "$app_path/Contents/Frameworks/Sparkle.framework/Sparkle"
    "$app_path/Contents/Frameworks/Sparkle.framework/Versions/B/Autoupdate"
    "$app_path/Contents/Frameworks/Sparkle.framework/Versions/B/Updater.app/Contents/MacOS/Updater"
    "$app_path/Contents/Helpers/macidea-db-sidecar"
    "$app_path/Contents/Helpers/macidea-db-mcp"
    "$app_path/Contents/Resources/OfficialPlugins/dev.macidea.plugin.http-client/bin/macidea-http-sidecar"
)
for executable in "${required_executables[@]}"; do
    if [[ ! -x "$executable" ]]; then
        print -u2 -- "Packaged executable is missing: $executable"
        exit 1
    fi
done

required_resources=(
    "$app_path/Contents/Info.plist"
    "$app_path/Contents/Resources/LICENSE"
    "$app_path/Contents/Resources/NOTICE"
    "$app_path/Contents/Resources/MacIDEA_MacIDEA.bundle"
    "$app_path/Contents/Resources/SwiftTerm_SwiftTerm.bundle/Shaders.metal"
)
for resource in "${required_resources[@]}"; do
    if [[ ! -e "$resource" ]]; then
        print -u2 -- "Packaged resource is missing: $resource"
        exit 1
    fi
done

for arch_checked_executable in \
    "$app_path/Contents/MacOS/MacIDEA" \
    "$app_path/Contents/Frameworks/Sparkle.framework/Sparkle" \
    "$app_path/Contents/Helpers/macidea-db-sidecar" \
    "$app_path/Contents/Helpers/macidea-db-mcp" \
    "$app_path/Contents/Resources/OfficialPlugins/dev.macidea.plugin.http-client/bin/macidea-http-sidecar"; do
    /usr/bin/lipo "$arch_checked_executable" -verify_arch "${expected_arches[@]}"
done

# Java resources must remain absent even when old preparation caches exist.
for retired_resource in "$app_path/Contents/Resources/LanguageServers"/jdk*(N) \
    "$app_path/Contents/Resources/LanguageServers/jdtls" \
    "$app_path/Contents/Resources/OfficialPlugins/dev.macidea.plugin.linux-do-support"; do
    if [[ -e "$retired_resource" ]]; then
        print -u2 -- "Retired resource was included: $retired_resource"
        exit 1
    fi
done

/usr/bin/otool -l "$app_path/Contents/MacOS/MacIDEA" | /usr/bin/grep -F '@executable_path/../Frameworks' >/dev/null
if [[ ! -d "$app_path/Contents/Resources/en.lproj" || -d "$app_path/Contents/Resources/zh-Hans.lproj" ]]; then
    print -u2 -- "Packaged host app must ship en.lproj only (without zh-Hans.lproj)"
    exit 1
fi
if [[ ! -f "$app_path/Contents/Resources/OfficialPlugins/dev.macidea.plugin.langpack-zh-hans/Resources/messages.json" ]]; then
    print -u2 -- "Packaged app is missing official Chinese language pack messages.json"
    exit 1
fi

for official_native_bundle in \
    dev.macidea.plugin.go-support/GoSupport.bundle \
    dev.macidea.plugin.rust-support/RustSupport.bundle \
    dev.macidea.plugin.python-support/PythonSupport.bundle \
    dev.macidea.plugin.web-support/WebSupport.bundle \
    dev.macidea.plugin.http-client/HTTPSupport.bundle; do
    if [[ ! -d "$app_path/Contents/Resources/OfficialPlugins/$official_native_bundle" ]]; then
        print -u2 -- "Packaged app is missing official native plugin bundle: $official_native_bundle"
        exit 1
    fi
done

plugin_manifests=("$app_path/Contents/Resources/OfficialPlugins"/*/plugin.json(N))
if (( ${#plugin_manifests[@]} == 0 )); then
    print -u2 -- "Packaged app does not contain any official plugin manifests"
    exit 1
fi

/usr/bin/codesign --verify --deep --strict "$app_path"
hdiutil imageinfo "$dmg_path" > /dev/null

/usr/bin/ruby -e '
  require "find"
  bytes = 0
  Find.find(ARGV.fetch(0)) { |path| bytes += File.size(path) if File.file?(path) && !File.symlink?(path) }
  puts "#{ARGV.fetch(2)} app file bytes: #{bytes}"
  puts "#{ARGV.fetch(2)} DMG bytes: #{File.size(ARGV.fetch(1))}"
' "$app_path" "$dmg_path" "$arch"

print -- "macOS package and disk image verification passed for architecture: $arch"
