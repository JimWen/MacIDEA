#!/bin/zsh
set -euo pipefail
ROOT_DIR="${0:A:h:h}"
cd "$ROOT_DIR"
: "${MACIDEA_ARCH:?}"
: "${MACIDEA_VERSION:?}"
: "${MACIDEA_BUILD_NUMBER:?}"
: "${GITHUB_REPOSITORY:?}"
: "${MACIDEA_SPARKLE_PRIVATE_KEY:?}"
[[ "$MACIDEA_ARCH" == arm64 || "$MACIDEA_ARCH" == x86_64 ]] || exit 2
tools=$(zsh scripts/prepare-sparkle-tools.sh)
temporary=$(mktemp -d)
trap 'rm -rf "$temporary"' EXIT
archives="$temporary/archives"
mkdir -p "$archives" "$temporary/bundle"
archive="MacIDEA-$MACIDEA_VERSION-$MACIDEA_ARCH.zip"
release_tag="v$MACIDEA_VERSION"
feed_name="appcast-$MACIDEA_ARCH.xml"
channel="${MACIDEA_UPDATE_CHANNEL:-stable}"
if [[ "$channel" == preview ]]; then
    : "${MACIDEA_PREVIEW_TAG:?}"
    archive="MacIDEA-preview-$MACIDEA_BUILD_NUMBER-$MACIDEA_ARCH.zip"
    release_tag="$MACIDEA_PREVIEW_TAG"
    feed_name="appcast-preview-$MACIDEA_ARCH.xml"
elif [[ "$channel" != stable ]]; then
    print -u2 -- "Invalid update channel"; exit 1
fi
ditto "dist/MacIDEA-$MACIDEA_ARCH.app" "$temporary/bundle/MacIDEA.app"
ditto -c -k --sequesterRsrc --keepParent "$temporary/bundle/MacIDEA.app" "$archives/$archive"

# Only prior Sparkle builds in the selected channel are baselines. Missing history is normal
# for the bootstrap release; an API or download failure must fail publication.
gh api --paginate --slurp "repos/$GITHUB_REPOSITORY/releases?per_page=100" > "$temporary/release-pages.json"
ruby -rjson -e 'puts JSON.generate(JSON.parse(File.read(ARGV[0])).flatten(1))' "$temporary/release-pages.json" > "$temporary/releases.json"
if [[ "$channel" == preview ]]; then
    ruby scripts/select-sparkle-baselines.rb "$temporary/releases.json" "$MACIDEA_BUILD_NUMBER" "$MACIDEA_ARCH" preview "$release_tag" > "$temporary/baselines"
else
    ruby scripts/select-sparkle-baselines.rb "$temporary/releases.json" "$MACIDEA_VERSION" "$MACIDEA_ARCH" > "$temporary/baselines"
fi
while IFS=$'\t' read -r tag name; do
    [[ -n "$tag" ]] || continue
    gh release download "$tag" --repo "$GITHUB_REPOSITORY" --pattern "$name" --dir "$archives"
done < "$temporary/baselines"

if [[ "$channel" == stable ]]; then
    # Keep legacy DMGs while authenticating full-package rollback with the same
    # publisher key used for Sparkle archives. Only the public signature is saved.
    print -r -- "$MACIDEA_SPARKLE_PRIVATE_KEY" | "$tools/sign_update" --ed-key-file - -p \
        "dist/MacIDEA-$MACIDEA_VERSION-$MACIDEA_ARCH.dmg" > "dist/MacIDEA-$MACIDEA_VERSION-$MACIDEA_ARCH.dmg.edsig"
    notes="docs/releases/v$MACIDEA_VERSION.md"
    test -s "$notes" || { print -u2 -- "Missing release notes: $notes"; exit 1; }
    # The native details view consumes plain text, not rendered HTML.
    cp "$notes" "$archives/${archive%.zip}.txt"
fi
print -r -- "$MACIDEA_SPARKLE_PRIVATE_KEY" | "$tools/generate_appcast" \
    --embed-release-notes \
    --ed-key-file - --versions "$MACIDEA_BUILD_NUMBER" \
    --maximum-versions 1 --maximum-deltas 3 \
    --download-url-prefix "https://github.com/$GITHUB_REPOSITORY/releases/download/$release_tag/" \
    --link "https://github.com/$GITHUB_REPOSITORY/releases/tag/$release_tag" \
    -o "$archives/$feed_name" "$archives"
ruby scripts/name-sparkle-deltas.rb "$archives/$feed_name" "$MACIDEA_ARCH"
if [[ "$channel" == preview ]]; then
    ruby scripts/set-preview-appcast-date.rb "$archives/$feed_name" "${MACIDEA_BUILD_TIMESTAMP:?}"
fi
print -r -- "$MACIDEA_SPARKLE_PRIVATE_KEY" | "$tools/sign_update" \
    --ed-key-file - "$archives/$feed_name"
mkdir -p "dist/sparkle-$MACIDEA_ARCH"
cp "$archives/$archive" "$archives/$feed_name" "dist/sparkle-$MACIDEA_ARCH/"
for delta in "$archives"/*.delta(N); do
    cp "$delta" "dist/sparkle-$MACIDEA_ARCH/"
done
ruby scripts/verify-sparkle-appcast.rb "dist/sparkle-$MACIDEA_ARCH/$feed_name" "$MACIDEA_BUILD_NUMBER"
