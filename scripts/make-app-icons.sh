#!/usr/bin/env bash
# Regenerate every platform app icon from the source art.
#
#   scripts/make-app-icons.sh [source.png]
#
# Source defaults to <repo>/sketchist.png (square RGB PNG; >=1024px ideal).
# Outputs (all derived, re-run this after editing the source art):
#   - Android  res/mipmap-{mdpi..xxxhdpi}/ic_launcher.png   48/72/96/144/192
#   - iOS      AppIcon.appiconset/Icon-App-*.png            (Contents.json sizes)
#   - macOS    AppIcon.appiconset/app_icon_*.png            16..1024
#   - Windows  runner/resources/app_icon.ico                multi-res 16..256
#   - Linux    linux/icons/hicolor/<size>/apps/<app>.png    64/128/256/512
#
# Requires ImageMagick 7 (`magick`). iOS icons stay RGB (no alpha) which is
# what the App Store requires; the source art has no alpha channel anyway.
set -euo pipefail
cd "$(dirname "$0")/.."

SRC="${1:-sketchist.png}"
[ -f "$SRC" ] || { echo "source art not found: $SRC" >&2; exit 1; }
command -v magick >/dev/null 2>&1 || { echo "ImageMagick 7 ('magick') is required" >&2; exit 1; }

ROOT="$PWD"
ANDROID="$ROOT/flutter/android/app/src/main/res"
IOS="$ROOT/flutter/ios/Runner/Assets.xcassets/AppIcon.appiconset"
MACOS="$ROOT/flutter/macos/Runner/Assets.xcassets/AppIcon.appiconset"
WIN="$ROOT/flutter/windows/runner/resources"
LINUX="$ROOT/flutter/linux/icons/hicolor"
APP_ID="com.sketchist.sketchist"

resize() { magick "$SRC" -resize "${1}x${1}!" -strip "$2"; }

echo "==> Android (source: $SRC)"
for pair in "mdpi 48" "hdpi 72" "xhdpi 96" "xxhdpi 144" "xxxhdpi 192"; do
  set -- $pair
  mkdir -p "$ANDROID/mipmap-$1"
  resize "$2" "$ANDROID/mipmap-$1/ic_launcher.png"
  echo "  mipmap-$1/ic_launcher.png ($2px)"
done

echo "==> iOS"
# "<filename> <px>" — filenames must match AppIcon.appiconset/Contents.json.
for pair in \
  "Icon-App-20x20@1x.png 20"      "Icon-App-20x20@2x.png 40" \
  "Icon-App-20x20@3x.png 60"      "Icon-App-29x29@1x.png 29" \
  "Icon-App-29x29@2x.png 58"      "Icon-App-29x29@3x.png 87" \
  "Icon-App-40x40@1x.png 40"      "Icon-App-40x40@2x.png 80" \
  "Icon-App-40x40@3x.png 120"     "Icon-App-60x60@2x.png 120" \
  "Icon-App-60x60@3x.png 180"     "Icon-App-76x76@1x.png 76" \
  "Icon-App-76x76@2x.png 152"     "Icon-App-83.5x83.5@2x.png 167" \
  "Icon-App-1024x1024@1x.png 1024"; do
  set -- $pair
  resize "$2" "$IOS/$1"
  echo "  $1 ($2px)"
done

echo "==> macOS"
for s in 16 32 64 128 256 512 1024; do
  resize "$s" "$MACOS/app_icon_$s.png"
  echo "  app_icon_$s.png"
done

echo "==> Windows"
mkdir -p "$WIN"
magick "$SRC" -define icon:auto-resize=256,128,64,48,32,24,16 "$WIN/app_icon.ico"
echo "  app_icon.ico (16..256 multi-res)"

echo "==> Linux (hicolor)"
for s in 64 128 256 512; do
  mkdir -p "$LINUX/${s}x${s}/apps"
  resize "$s" "$LINUX/${s}x${s}/apps/$APP_ID.png"
  echo "  hicolor/${s}x${s}/apps/$APP_ID.png"
done

echo "done."