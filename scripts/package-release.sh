#!/bin/bash
set -euo pipefail

if [[ $# != 2 ]]; then
    printf 'Usage: %s version-tag output-directory\n' "$0" >&2
    exit 1
fi

tag=$1
tag_pattern='^v\.?(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$'
if [[ ! "$tag" =~ $tag_pattern ]]; then
    printf 'Expected a version tag such as v0.1.0, got %s.\n' "$tag" >&2
    exit 1
fi

version=${tag#v}
version=${version#.}
output_dir=$2
project_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
configured_version=$(awk -F ' *= *' '$1 == "MARKETING_VERSION" { print $2 }' "$project_root/Version.xcconfig")
if [[ "$configured_version" != "$version" ]]; then
    printf 'Tag %s does not match the app version %s in Version.xcconfig.\n' "$tag" "$configured_version" >&2
    exit 1
fi

work_dir=$(mktemp -d "${TMPDIR:-/tmp}/deepgram-studio-release.XXXXXX")
trap 'rm -rf -- "$work_dir"' EXIT

xcodebuild \
    -project "$project_root/DeepgramStudio.xcodeproj" \
    -scheme DeepgramStudio \
    -configuration Release \
    -destination 'generic/platform=macOS' \
    -derivedDataPath "$work_dir/DerivedData" \
    ARCHS='arm64 x86_64' ONLY_ACTIVE_ARCH=NO \
    -quiet build

app="$work_dir/DerivedData/Build/Products/Release/DeepgramStudio.app"
info="$app/Contents/Info.plist"
bundle_version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$info")
bundle_id=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$info")
executable=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$info")
if [[ "$bundle_version" != "$version" ]]; then
    printf 'Built version %s does not match %s.\n' "$bundle_version" "$tag" >&2
    exit 1
fi
codesign --verify --deep --strict "$app"
architectures=$(lipo -archs "$app/Contents/MacOS/$executable")
if [[ " $architectures " != *' arm64 '* || " $architectures " != *' x86_64 '* ]]; then
    printf 'Expected a universal app, got architectures: %s.\n' "$architectures" >&2
    exit 1
fi

artifact="DeepgramStudio-$tag"
pkg_root="$work_dir/pkg-root"
dmg_root="$work_dir/dmg-root"
mkdir "$pkg_root" "$dmg_root"
ditto "$app" "$pkg_root/DeepgramStudio.app"
pkgbuild --analyze --root "$pkg_root" "$work_dir/components.plist"
plutil -replace '0.BundleIsRelocatable' -bool false "$work_dir/components.plist"
pkgbuild --root "$pkg_root" \
    --component-plist "$work_dir/components.plist" \
    --install-location /Applications \
    --identifier "$bundle_id" --version "$version" \
    "$work_dir/$artifact.pkg"
pkgutil --payload-files "$work_dir/$artifact.pkg" > "$work_dir/pkg-files.txt"
grep -q -Fx "./DeepgramStudio.app/Contents/MacOS/$executable" "$work_dir/pkg-files.txt"

ditto "$app" "$dmg_root/DeepgramStudio.app"
ln -s /Applications "$dmg_root/Applications"
hdiutil create -quiet -volname 'Deepgram Studio' -srcfolder "$dmg_root" \
    -fs HFS+ -format UDZO "$work_dir/$artifact.dmg"
hdiutil verify -quiet "$work_dir/$artifact.dmg"

mkdir -p "$output_dir"
mv "$work_dir/$artifact.pkg" "$work_dir/$artifact.dmg" "$output_dir/"
printf 'Built %s.pkg and %s.dmg.\n' "$artifact" "$artifact"
