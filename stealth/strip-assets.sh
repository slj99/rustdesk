#!/usr/bin/env bash
# Same as stealth/strip-assets.ps1, for building on Linux / macOS.
#   bash stealth/strip-assets.sh            # blank every brand image
#   bash stealth/strip-assets.sh --restore  # put them back
#   bash stealth/strip-assets.sh --keep-launcher-icons
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
assets="$root/stealth/assets"
backup="$root/stealth/backup"
restore=0
launcher=1

for a in "$@"; do
  case "$a" in
    --restore) restore=1 ;;
    --keep-launcher-icons) launcher=0 ;;
    *) echo "unknown option: $a"; exit 1 ;;
  esac
done

[ -f "$assets/blank.ico" ] || { echo "missing $assets/blank.ico (run stealth/make-blank-assets.ps1 on a Windows box, or commit the assets)"; exit 1; }

repl() { # repl <relative path> <asset name>
  local rel="$1" with="$2" target="$root/$1" bak="$backup/$1"
  [ -e "$target" ] || return 0
  if [ "$restore" = "1" ]; then
    if [ -e "$bak" ]; then cp -f "$bak" "$target"; echo "restored $rel"; fi
    return 0
  fi
  mkdir -p "$(dirname "$bak")"
  [ -e "$bak" ] || cp "$target" "$bak"
  cp -f "$assets/$with" "$target"
  echo "blanked  $rel <- $with"
}

mkdir -p "$backup"

for f in res/icon.ico res/tray-icon.ico flutter/windows/runner/resources/app_icon.ico; do repl "$f" blank.ico; done
for f in res/icon.png res/mac-icon.png res/mac-tray-dark-x2.png res/mac-tray-light-x2.png \
         res/32x32.png res/64x64.png res/128x128.png 'res/128x128@2x.png' \
         flutter/assets/icon.png \
         flutter/ios/Runner/Assets.xcassets/LaunchImage.imageset/LaunchImage.png \
         flutter/ios/Runner/Assets.xcassets/LaunchImage.imageset/LaunchImage@2x.png \
         flutter/ios/Runner/Assets.xcassets/LaunchImage.imageset/LaunchImage@3x.png; do repl "$f" blank.png; done
repl flutter/macos/Runner/AppIcon.icns blank.icns

# Android
if [ -d "$root/flutter/android/app/src/main/res" ]; then
  if [ "$restore" = "1" ] || [ "$launcher" = "1" ]; then
    find_expr=( -name 'ic_launcher*.png' -o -name 'ic_stat_logo.png' )
  else
    find_expr=( -name 'ic_stat_logo.png' )
  fi
  while IFS= read -r f; do
    repl "${f#$root/}" blank.png
  done < <(find "$root/flutter/android/app/src/main/res" -type f \( "${find_expr[@]}" \))
fi

# iOS
if [ -d "$root/flutter/ios/Runner/Assets.xcassets/AppIcon.appiconset" ]; then
  while IFS= read -r f; do repl "${f#$root/}" blank.png; done \
    < <(find "$root/flutter/ios/Runner/Assets.xcassets/AppIcon.appiconset" -name 'Icon-App-*.png')
fi

echo done
