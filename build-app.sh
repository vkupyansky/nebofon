#!/bin/bash
set -euo pipefail

project="$(cd "$(dirname "$0")" && pwd)"
build_root="$HOME/Library/Caches/LocalBuilds/nebofon"
build_dir="$build_root/swift-build"
name="$(plutil -extract CFBundleName raw -o - "$project/AppInfo.plist")"
archive="$build_root/$name.zip"

if [[ "${1:-}" == test ]]; then
    test_flags=()
    plugins="$(xcode-select -p)/usr/lib/swift/host/plugins/testing"
    if [[ -f "$plugins/libTestingMacros.dylib" ]]; then
        test_flags+=(-Xswiftc -plugin-path -Xswiftc "$plugins")
    fi
    exec swift test --package-path "$project" --scratch-path "$build_dir" --disable-xctest \
        -Xswiftc -warnings-as-errors "${test_flags[@]}"
fi

swift build --package-path "$project" --scratch-path "$build_dir" -c release -Xswiftc -warnings-as-errors >&2
bin_path="$(swift build --package-path "$project" --scratch-path "$build_dir" -c release --show-bin-path)"
# Sign off the synced workspace so File Provider cannot attach Finder metadata mid-build.
stage="$(mktemp -d "${TMPDIR:-/tmp}/weather-wallpapers-build.XXXXXX")"
trap 'rm -rf "$stage"' EXIT
staged_bundle="$stage/$name.app"
mkdir -p "$staged_bundle/Contents/MacOS" "$staged_bundle/Contents/Resources"
install -m 755 "$bin_path/WeatherWallpapers" "$staged_bundle/Contents/MacOS/WeatherWallpapers"
xcrun strip -S "$staged_bundle/Contents/MacOS/WeatherWallpapers"
install -m 644 "$project/AppInfo.plist" "$staged_bundle/Contents/Info.plist"
install -m 644 "$project/Пример ночной съёмки/Северное сияние с МКС__night.jpg" "$staged_bundle/Contents/Resources/ISS030-E-110900.jpg"
ditto --norsrc --noextattr "$project/CatalogPhotos" "$staged_bundle/Contents/Resources/CatalogPhotos"
# Check the exact bytes that will be signed and packaged.
(
    cd "$staged_bundle/Contents/Resources"
    shopt -s dotglob
    for photo in CatalogPhotos/*; do
        [[ "$photo" == CatalogPhotos/credits.json ]] && continue
        [[ -f "$photo" && ! -L "$photo" ]] || exit 1
        shasum -a 256 "$photo"
    done
    shasum -a 256 ISS030-E-110900.jpg
) | diff -u "$project/scripts/reviewed-photos.sha256" -
xattr -cr "$staged_bundle"
codesign --force --sign - "$staged_bundle"
codesign --verify --strict "$staged_bundle"
ditto -c -k --norsrc --noextattr --keepParent "$staged_bundle" "$stage/$name.zip"
mv -f "$stage/$name.zip" "$archive"
printf '%s\n' "$archive"
