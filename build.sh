#!/bin/zsh
# Buduje „Czysty Dysk.app” (Apple Silicon, macOS 26+) bez Xcode – wystarczą Command Line Tools.
set -e
cd "$(dirname "$0")"
APP="build/Czysty Dysk.app"

mkdir -p build
if [ ! -f build/AppIcon.icns ]; then
  echo "→ ikona"
  swift make_icon.swift build/icon_1024.png
  rm -rf build/AppIcon.iconset && mkdir build/AppIcon.iconset
  for s in 16 32 128 256 512; do
    sips -z $s $s build/icon_1024.png --out build/AppIcon.iconset/icon_${s}x${s}.png >/dev/null
    sips -z $((s*2)) $((s*2)) build/icon_1024.png --out build/AppIcon.iconset/icon_${s}x${s}@2x.png >/dev/null
  done
  iconutil -c icns build/AppIcon.iconset -o build/AppIcon.icns
fi

echo "→ kompilacja"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
swiftc -O -swift-version 5 -parse-as-library -target arm64-apple-macos26.0 \
  Sources/*.swift -o "$APP/Contents/MacOS/CzystyDysk"
cp Info.plist "$APP/Contents/Info.plist"
cp build/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
python3 tools/gen_strings.py "$APP/Contents/Resources" Localization/keys.json

# Stały podpis = macOS pamięta uprawnienia (Pełny dostęp do dysku) między wersjami.
# Certyfikat „VIZIM Czysty Dysk Local Signing” jest w pęku kluczy tego Maca; bez niego – podpis ad-hoc.
SIGN_ID=$(security find-identity -p codesigning 2>/dev/null | awk -F'"' '/VIZIM Czysty Dysk Local Signing/{print $0; exit}' | awk '{print $2}')
if [ -n "$SIGN_ID" ]; then
  echo "→ podpis (certyfikat VIZIM, lokalny)"
  codesign --force --deep -s "$SIGN_ID" "$APP"
else
  echo "→ podpis (ad-hoc)"
  codesign --force --deep -s - "$APP"
fi
echo "✓ $APP"
