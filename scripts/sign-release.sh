#!/bin/bash
# Signs a Varlatch.app built by scripts/bundle.sh with the Developer ID,
# has Apple notarize it, and packs it in a disk image that is signed and
# notarized too. Runs in the release workflow's signing job only, on macOS.
#
#   scripts/sign-release.sh --app DIR/Varlatch.app --version X.Y.Z --output DIR
#
# Writes DIR/Varlatch-X.Y.Z.dmg. The app inside is stapled before it is
# packed, so it opens offline once copied out of the image. Any failure,
# Apple's notary service being down included, stops the release: there is no
# option to go on without a signature or notarization. Run the job again
# later instead (docs/releasing.md).
#
# Reads from the environment, and prints none of it:
#   APPLE_DEVELOPER_ID_P12_BASE64, APPLE_DEVELOPER_ID_P12_PASSWORD
#   APPLE_NOTARY_KEY_P8, APPLE_NOTARY_KEY_ID, APPLE_NOTARY_ISSUER_ID
set -euo pipefail
umask 077

stop() { echo "sign-release: $*" >&2; exit 1; }

here=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=scripts/apple-identity.sh
. "$here/apple-identity.sh"

app="" version="" output=""
while [ $# -gt 0 ]; do
  case "$1" in
    --app) app=${2:?}; shift 2 ;;
    --version) version=${2:?}; shift 2 ;;
    --output) output=${2:?}; shift 2 ;;
    *) stop "unknown option $1" ;;
  esac
done
[ -d "$app" ] && [ -n "$output" ] || stop "--app and --output are required"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || stop "the version must look like 1.2.3, not \"$version\""
for name in APPLE_DEVELOPER_ID_P12_BASE64 APPLE_DEVELOPER_ID_P12_PASSWORD \
  APPLE_NOTARY_KEY_P8 APPLE_NOTARY_KEY_ID APPLE_NOTARY_ISSUER_ID; do
  [ -n "${!name:-}" ] || stop "$name is not set (the apple-signing environment holds it)"
done

work=$(mktemp -d)
keychain="$work/signing.keychain-db"
cleanup() {
  security delete-keychain "$keychain" 2>/dev/null || true
  rm -rf "$work"
}
trap cleanup EXIT

# The identity, in a keychain of its own that only codesign may use and
# that is deleted on exit.
keychain_password=$(openssl rand -hex 24)
security create-keychain -p "$keychain_password" "$keychain"
security set-keychain-settings -lut 7200 "$keychain"
security unlock-keychain -p "$keychain_password" "$keychain"
printf '%s' "$APPLE_DEVELOPER_ID_P12_BASE64" | base64 -D > "$work/identity.p12"
security import "$work/identity.p12" -k "$keychain" -f pkcs12 \
  -P "$APPLE_DEVELOPER_ID_P12_PASSWORD" -T /usr/bin/codesign > /dev/null
rm "$work/identity.p12"
security set-key-partition-list -S apple-tool:,apple: -s -k "$keychain_password" "$keychain" > /dev/null
previous=()
while IFS= read -r line; do previous+=("$line"); done \
  < <(security list-keychains -d user | sed -e 's/^ *"//' -e 's/"$//')
security list-keychains -d user -s "$keychain" ${previous[@]+"${previous[@]}"}
identity=$(security find-identity -v -p codesigning "$keychain" \
  | awk -v team="($TEAM_ID)" '/"Developer ID Application: / && index($0, team) { print $2; exit }')
[ -n "$identity" ] || stop "the keychain holds no valid Developer ID Application identity of team $TEAM_ID"

printf '%s\n' "$APPLE_NOTARY_KEY_P8" > "$work/notary.p8"

# Apple's timestamp server now and then fails to answer.
sign() {
  local attempt
  for attempt in 1 2 3; do
    if codesign --force --timestamp --sign "$identity" --keychain "$keychain" "$@"; then return; fi
    echo "sign-release: codesign failed (attempt $attempt)" >&2
    sleep $((attempt * 20))
  done
  stop "codesign failed"
}

# Accepted, or the release stops. Apple's log says why a build was refused,
# and lists warnings for one that was not.
notarize() {
  local file=$1 attempt id status
  for attempt in 1 2 3; do
    # Read the answer whatever the exit code: a refusal may come with either.
    xcrun notarytool submit "$file" --key "$work/notary.p8" --key-id "$APPLE_NOTARY_KEY_ID" \
      --issuer "$APPLE_NOTARY_ISSUER_ID" --wait --timeout 30m --output-format json > "$work/notary.json" || true
    id=$(plutil -extract id raw "$work/notary.json" 2> /dev/null) || id=""
    status=$(plutil -extract status raw "$work/notary.json" 2> /dev/null) || status=""
    echo "sign-release: notarization of $(basename "$file"): ${status:-no answer} ${id}"
    [ -n "$status" ] || cat "$work/notary.json"
    if [ -n "$id" ]; then
      xcrun notarytool log "$id" --key "$work/notary.p8" --key-id "$APPLE_NOTARY_KEY_ID" \
        --issuer "$APPLE_NOTARY_ISSUER_ID" || true
    fi
    [ "$status" != Accepted ] || return 0
    [ "$status" != Invalid ] && [ "$status" != Rejected ] || stop "Apple refused $(basename "$file")"
    sleep $((attempt * 30))
  done
  stop "Apple's notary service did not answer. Run this job again later; nothing was published."
}

# The ticket can take a moment to reach Apple's CDN.
staple() {
  local attempt
  for attempt in 1 2 3 4 5; do
    if xcrun stapler staple "$1"; then return; fi
    sleep $((attempt * 15))
  done
  stop "could not staple $1"
}

# A copy: the build's own stays as it was.
mkdir -p "$work/image" "$output"
chmod 755 "$work/image"
ditto "$app" "$work/image/Varlatch.app"
app="$work/image/Varlatch.app"
sign --options runtime --identifier "$APP_IDENTIFIER" "$app"
codesign --verify --strict --deep --verbose=2 "$app"
ditto -c -k --keepParent "$app" "$work/Varlatch.zip"
notarize "$work/Varlatch.zip"
staple "$app"
# The ticket is a new file, and this script's files are private by default.
chmod -R go=rX "$app"

dmg="$output/Varlatch-$version.dmg"
rm -f "$dmg"
ln -s /Applications "$work/image/Applications"
for attempt in 1 2 3; do
  # hdiutil fails with "Resource busy" at times on hosted runners.
  if hdiutil create -quiet -volname Varlatch -srcfolder "$work/image" -fs HFS+ -format UDZO -ov "$dmg"; then break; fi
  [ "$attempt" -lt 3 ] || stop "hdiutil could not make the disk image"
  sleep 10
done
sign --identifier "$APP_IDENTIFIER.dmg" "$dmg"
notarize "$dmg"
staple "$dmg"
chmod 644 "$dmg"
echo "sign-release: wrote $dmg"
