#!/bin/bash
# Builds Varlatch.app from this checkout: `swift build -c release`, then the
# app bundle around the binary (Info.plist and icons), signed ad hoc. Needs
# the Command Line Tools only.
#
#   scripts/bundle.sh [--version X.Y.Z] [--output DIR] [--universal] [-- <swift build options>]
#
# The version defaults to the latest vX.Y.Z tag, or 0.0.0 without one. The
# app lands in DIR/Varlatch.app (default: build/Varlatch.app). --universal
# builds for Apple Silicon and Intel in one app, as releases are. Options
# after `--` go to `swift build`. Releases are signed again, with Developer
# ID, by scripts/sign-release.sh.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
version=""
output="$root/build"
universal=no
swift_args=()
while [ $# -gt 0 ]; do
  case "$1" in
    --version) version=${2:?--version needs X.Y.Z}; shift 2 ;;
    --output) output=${2:?--output needs a directory}; shift 2 ;;
    --universal) universal=yes; shift ;;
    --) shift; swift_args=("$@"); break ;;
    *) echo "usage: scripts/bundle.sh [--version X.Y.Z] [--output DIR] [--universal] [-- <swift build options>]" >&2; exit 64 ;;
  esac
done

revision=$(git -C "$root" rev-parse --short HEAD 2>/dev/null || true)
if [ -z "$version" ]; then
  version=$(git -C "$root" describe --tags --abbrev=0 --match 'v[0-9]*' 2>/dev/null || true)
  version=${version#v}
  version=${version:-0.0.0}
fi
if ! [[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "bundle.sh: the version must look like 1.2.3, not \"$version\"" >&2
  exit 64
fi

cd "$root"
archs=("$(uname -m)")
if [ "$universal" = yes ]; then archs=(arm64 x86_64); fi
slices=$(mktemp -d)
trap 'rm -rf "$slices"' EXIT
for arch in "${archs[@]}"; do
  # One build per architecture, joined below: SwiftPM's own universal build
  # needs Xcode. bash 3.2 (macOS's /bin/bash) treats an empty array as unset
  # under set -u.
  args=(-c release --product Varlatch --triple "$arch-apple-macosx13.0" ${swift_args[@]+"${swift_args[@]}"})
  swift build "${args[@]}"
  # Newer toolchains build every architecture into the same directory.
  cp "$(swift build "${args[@]}" --show-bin-path)/Varlatch" "$slices/$arch"
done

app="$output/Varlatch.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
lipo -create "$slices"/* -output "$app/Contents/MacOS/Varlatch"
cp Resources/AppIcon.icns Resources/MenuBarIcon.png Resources/MenuBarIcon@2x.png "$app/Contents/Resources/"
sed -e "s/__VERSION__/$version/g" -e "s/__REVISION__/${revision}/g" Resources/Info.plist > "$app/Contents/Info.plist"
plutil -lint -s "$app/Contents/Info.plist"

# Ad hoc, for a build used on this Mac: it is not quarantined, so Gatekeeper
# lets it run; notifications and login items need the bundle identifier the
# signature carries.
codesign --force --sign - --identifier com.varlatch.menubar "$app"
codesign --verify --strict "$app"
echo "$app"
