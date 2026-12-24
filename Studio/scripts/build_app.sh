#!/bin/bash
# エンジンとアプリをビルドし、build/SiriVoice Studio.app を作る。
set -euo pipefail
studio="$(cd "$(dirname "$0")/.." && pwd)"
engine="$studio/../Engine"
app="$studio/build/SiriVoice Studio.app"

swift build -c release --package-path "$engine" --product sirivoice
swift build -c release --package-path "$studio" --product SiriVoiceStudio

rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Helpers" "$app/Contents/Resources"
cp "$studio/Resources/Info.plist" "$app/Contents/"
cp "$studio/Resources/AppIcon.icns" "$app/Contents/Resources/"
cp "$(swift build -c release --package-path "$studio" --show-bin-path)/SiriVoiceStudio" "$app/Contents/MacOS/"
cp "$(swift build -c release --package-path "$engine" --show-bin-path)/sirivoice" "$app/Contents/Helpers/"
codesign --force --sign - "$app/Contents/Helpers/sirivoice"
codesign --force --sign - "$app"
codesign --verify --strict --deep "$app"
echo "$app"
