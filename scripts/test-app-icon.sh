#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
app="${1:-$root/build/AutoMac.app}"
name="$(plutil -extract CFBundleIconFile raw "$app/Contents/Info.plist")"
[[ "$name" == AutoMac.icns ]] || { echo "Unexpected icon name: $name" >&2; exit 1; }
icon="$app/Contents/Resources/$name"
cmp "$root/Resources/AutoMac.icns" "$icon"
temp="$(mktemp -d)"
trap 'rm -rf "$temp"' EXIT
iconutil -c iconset "$icon" -o "$temp/AutoMac.iconset"
for size in 16 32 128 256 512; do
  for scale in '' '@2x'; do
    test -s "$temp/AutoMac.iconset/icon_${size}x${size}${scale}.png"
  done
done
echo "Verified AutoMac icon and all ten sizes."
