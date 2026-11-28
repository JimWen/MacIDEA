#!/bin/zsh
set -euo pipefail
plist="${1:?Usage: configure-sparkle-app.sh Info.plist architecture}"
architecture="${2:?}"
channel="${MACIDEA_UPDATE_CHANNEL:-stable}"
[[ "$channel" == stable || "$channel" == preview ]] || { print -u2 -- "Invalid update channel"; exit 1; }
repository="${GITHUB_REPOSITORY:-JimWen/MacIDEA}"
if [[ "$channel" == preview ]]; then
    : "${MACIDEA_PREVIEW_TAG:?Preview builds require a rolling release tag}"
    [[ "$MACIDEA_PREVIEW_TAG" == [a-zA-Z0-9]* && "$MACIDEA_PREVIEW_TAG" != *[^a-zA-Z0-9._-]* ]] || exit 1
    release_url="https://github.com/$repository/releases/tag/$MACIDEA_PREVIEW_TAG"
    feed_url="https://github.com/$repository/releases/download/$MACIDEA_PREVIEW_TAG/appcast-preview-$architecture.xml"
else
    release_url="https://github.com/$repository/releases/latest"
    feed_url="$release_url/download/appcast-$architecture.xml"
fi
/usr/libexec/PlistBuddy -c "Add :MacIDEAUpdateChannel string $channel" "$plist"
/usr/libexec/PlistBuddy -c "Add :SUDefaultsDomain string app.macidea.desktop.sparkle.$channel" "$plist"
/usr/libexec/PlistBuddy -c "Add :MacIDEAUpdateReleaseURL string $release_url" "$plist"
/usr/libexec/PlistBuddy -c "Add :MacIDEAUpdateStableManifestURL string https://github.com/$repository/releases/latest/download/latest-macos.json" "$plist"
/usr/libexec/PlistBuddy -c "Add :MacIDEAUpdateStableReleaseURL string https://github.com/$repository/releases/latest" "$plist"
if [[ -n "${MACIDEA_SPARKLE_PUBLIC_KEY:-}" ]]; then
    [[ "$architecture" == arm64 || "$architecture" == x86_64 ]] || { print -u2 -- "Sparkle feeds require an architecture-specific app"; exit 1; }
    /usr/libexec/PlistBuddy -c "Add :SUPublicEDKey string $MACIDEA_SPARKLE_PUBLIC_KEY" "$plist"
    /usr/libexec/PlistBuddy -c "Add :SUFeedURL string $feed_url" "$plist"
fi
