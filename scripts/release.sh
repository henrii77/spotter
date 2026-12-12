#!/bin/sh
# Publishes a GitHub release of Spotter.app and points the Homebrew tap's cask at it.
#   scripts/release.sh
# Needs a clean, pushed main and the gh CLI. The release is built with the default icon (not your
# config's) and signed with the self-signed certificate of scripts/bundle.sh: no personal certificate
# ends up in a public download, and macOS keeps the permissions across updates.
set -eu
cd "$(dirname "$0")/.."

TAP=${TAP:-}
[ -z "$(git status --porcelain)" ] || { echo "release: commit your changes first" >&2; exit 1; }
git push -q origin HEAD

OUT=.build/release-app
EMPTY=$(mktemp -d)
APP=$(XDG_CONFIG_HOME="$EMPTY" SIGN_IDENTITY=self scripts/bundle.sh "$OUT" | tail -n 1)
rm -rf "$EMPTY"
VERSION=$(defaults read "$PWD/$APP/Contents/Info" CFBundleShortVersionString)
ZIP="$OUT/Spotter-$VERSION.zip"
rm -f "$ZIP"
ditto -c -k --keepParent "$APP" "$ZIP"
SHA=$(shasum -a 256 "$ZIP" | cut -d' ' -f1)

gh release create "v$VERSION" "$ZIP" --target "$(git rev-parse HEAD)" --title "Spotter $VERSION" \
  --notes "Download the archive and move Spotter.app to Applications."

# Update a Spotter tap only when the publisher configures one.
[ -n "$TAP" ] || exit 0
WORK=$(mktemp -d)
gh repo clone "$TAP" "$WORK" -- -q
sed -i '' -e "s/^  version \".*\"/  version \"$VERSION\"/" -e "s/^  sha256 \".*\"/  sha256 \"$SHA\"/" "$WORK/Casks/spotter.rb"
git -C "$WORK" commit -qam "spotter $VERSION"
git -C "$WORK" push -q
rm -rf "$WORK"
echo "released $VERSION ($SHA)"
