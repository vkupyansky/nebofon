#!/bin/bash
set -euo pipefail

project="$(cd "$(dirname "$0")/.." && pwd)"
bash "$project/build-app.sh" test
archive="$(bash "$project/build-app.sh")"

stage="$(mktemp -d "${TMPDIR:-/tmp}/weather-wallpapers-check.XXXXXX")"
trap 'rm -rf "$stage"' EXIT
name="$(plutil -extract CFBundleName raw -o - "$project/AppInfo.plist")"
ditto -x -k "$archive" "$stage"
bundle="$stage/$name.app"
plutil -lint "$bundle/Contents/Info.plist"
test "$(plutil -extract LSUIElement raw -o - "$bundle/Contents/Info.plist")" = true
codesign --verify --strict "$bundle"
test -x "$bundle/Contents/MacOS/WeatherWallpapers"
printf '%s\n' 'Тесты, сборка и проверка архива прошли.'
