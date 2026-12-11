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

for need in blank.ico blank.png blank.icns blank.svg; do
  [ -f "$assets/$need" ] || { echo "missing $assets/$need (run stealth/make-blank-assets.ps1 on a Windows box, or commit the assets)"; exit 1; }
done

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
         flutter/assets/scam.png \
         flutter/ios/Runner/Assets.xcassets/LaunchImage.imageset/LaunchImage.png \
         flutter/ios/Runner/Assets.xcassets/LaunchImage.imageset/LaunchImage@2x.png \
         flutter/ios/Runner/Assets.xcassets/LaunchImage.imageset/LaunchImage@3x.png; do repl "$f" blank.png; done
# `flutter/assets/` is copied verbatim into the app bundle (pubspec `assets: - assets/`), so this
# is the list that decides what the *shipped* artifact looks like. Note `icon.svg`, not `icon.png`:
# flutter/lib/common.dart falls back to assets/icon.svg, and there is no icon.png in the tree.
for f in flutter/assets/icon.svg res/logo.svg res/design.svg res/rustdesk-banner.svg res/scalable.svg; do
  repl "$f" blank.svg
done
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

# Windows version resource: ProductName / FileDescription / OriginalFilename / CompanyName.
# Those strings sit at a fixed offset of every PE file and are the first thing a scanner matches
# on, so they follow the build's identity instead of naming the upstream product.
# `RUSTDESK_STEALTH_APP_NAME` is the same variable the rust build reads (libs/hbb_common/build.rs);
# with it unset a neutral word is used, and never the upstream name.
rc="flutter/windows/runner/Runner.rc"
if [ -e "$root/$rc" ]; then
  name="${RUSTDESK_STEALTH_APP_NAME:-Remote}"
  if [ "$restore" = "1" ]; then
    if [ -e "$backup/$rc" ]; then cp -f "$backup/$rc" "$root/$rc"; echo "restored $rc"; fi
  else
    mkdir -p "$(dirname "$backup/$rc")"
    [ -e "$backup/$rc" ] || cp "$root/$rc" "$backup/$rc"
    # `#` as the sed delimiter: the alternation in the first pattern uses `|`.
    sed -i -E \
      -e "s#(VALUE \"(ProductName|FileDescription|CompanyName|InternalName|LegalTrademarks|Comments)\",[[:space:]]*)\"[^\"]*\"#\1\"$name\"#g" \
      -e "s#(VALUE \"OriginalFilename\",[[:space:]]*)\"[^\"]*\"#\1\"$name.exe\"#g" \
      -e 's#(VALUE "LegalCopyright",[[:space:]]*)"[^"]*"#\1" "#g' \
      "$root/$rc"
    echo "neutralized $rc (ProductName=$name)"
  fi
fi

# Self-check. `repl` deliberately skips paths that do not exist, which once silently hid the fact
# that the list named `flutter/assets/icon.png` (there is no such file) while the real
# `flutter/assets/icon.svg` and the 640 KB `flutter/assets/scam.png` screenshot stayed brand-marked
# in the shipped bundle. These are the files that reach the artifact, so refuse to claim success.
if [ "$restore" != "1" ]; then
  for f in flutter/assets/icon.svg flutter/assets/scam.png res/icon.png res/icon.ico res/logo.svg; do
    [ -e "$root/$f" ] || continue
    n=$(wc -c < "$root/$f")
    if [ "$n" -gt 4096 ]; then
      echo "strip-assets: $f is still $n bytes -- it was not blanked, the artifact stays branded"
      exit 1
    fi
  done
fi

echo done
