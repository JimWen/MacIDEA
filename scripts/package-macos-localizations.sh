#!/bin/zsh
set -euo pipefail

if (( $# != 2 )); then
    print -u2 -- "Usage: $0 SOURCE_RESOURCES DESTINATION_RESOURCES"
    exit 2
fi

source_resources=${1:A}
destination_resources=${2:A}
if [[ "$source_resources" == "$destination_resources" ]]; then
    print -u2 -- "Localization packaging must not overwrite source resources"
    exit 2
fi

# MacIDEA ships English (`en.lproj`) as the sole built-in host localization.
# All additional UI languages (such as Simplified Chinese) ship as independent
# declarative Language Pack plugins under `Contents/Resources/OfficialPlugins/`.
if [[ ! -f "$source_resources/en.lproj/Localizable.strings" ]]; then
    print -u2 -- "Missing built-in English localization: $source_resources/en.lproj/Localizable.strings"
    exit 1
fi

mkdir -p "$destination_resources/en.lproj"
cp -R "$source_resources/en.lproj/" "$destination_resources/en.lproj/"
for table in "$destination_resources/en.lproj"/**/*.strings(N) \
             "$destination_resources/en.lproj"/**/*.stringsdict(N); do
    /usr/bin/plutil -convert binary1 "$table"
done
