#!/bin/bash
# Checks a release's disk image as a person's Mac will: signed by our
# Developer ID team, notarized and stapled, let through by Gatekeeper as a
# browser download, and holding the version it says, for Apple Silicon and
# Intel. Needs no secrets. The release workflow runs it on a fresh runner
# before publishing, and again on the published file.
#
#   scripts/check-release.sh Varlatch-X.Y.Z.dmg X.Y.Z
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=scripts/apple-identity.sh
. "$here/apple-identity.sh"

stop() { echo "check-release: $*" >&2; exit 1; }
[ $# = 2 ] && [ -f "$1" ] || { echo "usage: scripts/check-release.sh Varlatch-X.Y.Z.dmg X.Y.Z" >&2; exit 64; }
version=$2

work=$(mktemp -d)
cleanup() {
  hdiutil detach -quiet "$work/mount" 2>/dev/null || true
  rm -rf "$work"
}
trap cleanup EXIT

# Apple's Developer ID certificate chain, for this team and no other.
requirement="anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] and certificate leaf[field.1.2.840.113635.100.6.1.13] and certificate leaf[subject.OU] = \"$TEAM_ID\""

# What codesign says about $1, into $signature.
signed() {
  codesign --verify --strict --deep -R="$requirement" "$1" || stop "$1 is not signed by team $TEAM_ID"
  signature=$(codesign --display --verbose=4 "$1" 2>&1)
  grep -qx "TeamIdentifier=$TEAM_ID" <<< "$signature" || stop "$1 names another team"
  grep -q '^Timestamp=' <<< "$signature" || stop "$1 has no secure timestamp"
  xcrun stapler validate -q "$1" || stop "$1 has no notarization ticket stapled to it"
}

# As a browser leaves it: quarantined, so Gatekeeper assesses it.
quarantine="0083;$(printf '%x' "$(date +%s)");Safari;$(uuidgen)"
dmg="$work/Varlatch.dmg"
cp "$1" "$dmg"
xattr -w com.apple.quarantine "$quarantine" "$dmg"
signed "$dmg"
spctl --assess --type open --context context:primary-signature --verbose=2 "$dmg" 2>&1 | tee "$work/dmg.txt" \
  || stop "Gatekeeper refuses the disk image"
grep -qx 'source=Notarized Developer ID' "$work/dmg.txt" || stop "Gatekeeper does not see the disk image as notarized"

mkdir "$work/mount"
hdiutil attach -quiet -nobrowse -readonly -mountpoint "$work/mount" "$dmg"
[ "$(readlink "$work/mount/Applications")" = /Applications ] || stop "the image has no link to Applications"
app="$work/Varlatch.app"
ditto "$work/mount/Varlatch.app" "$app"
xattr -w com.apple.quarantine "$quarantine" "$app"
signed "$app"
grep -qx "Identifier=$APP_IDENTIFIER" <<< "$signature" || stop "the app is not signed as $APP_IDENTIFIER"
grep -Eq '^CodeDirectory .*flags=0x[0-9a-f]+\(([a-z-]+,)*runtime(,[a-z-]+)*\)' <<< "$signature" || stop "the app lacks the hardened runtime"
spctl --assess --type execute --verbose=2 "$app" 2>&1 | tee "$work/app.txt" || stop "Gatekeeper refuses the app"
grep -qx 'source=Notarized Developer ID' "$work/app.txt" || stop "Gatekeeper does not see the app as notarized"

plist="$app/Contents/Info.plist"
[ "$(plutil -extract CFBundleIdentifier raw "$plist")" = "$APP_IDENTIFIER" ] || stop "the app's bundle identifier is not $APP_IDENTIFIER"
[ "$(plutil -extract CFBundleShortVersionString raw "$plist")" = "$version" ] || stop "the app is not version $version"
for arch in arm64 x86_64; do
  lipo "$app/Contents/MacOS/Varlatch" -verify_arch "$arch" || stop "the app has no $arch code"
done
echo "check-release: Varlatch $version is signed by $TEAM_ID, notarized, stapled and universal"
