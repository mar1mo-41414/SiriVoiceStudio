#!/bin/zsh
# 検証プログラムを build/sirivoice-probe に作る。
set -euo pipefail
cd "${0:A:h}/.."
SDK="$(xcrun --sdk macosx --show-sdk-path)"
mkdir -p build
xcrun swiftc -swift-version 5 -O -target arm64-apple-macosx26.0 -sdk "$SDK" \
  -I Sources/PrivateInterfaces -F "$SDK/System/Library/PrivateFrameworks" \
  -module-cache-path build/ModuleCache \
  Sources/sirivoice-probe/main.swift -o build/sirivoice-probe \
  -Xlinker -weak_framework -Xlinker SiriTTSService \
  -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker Sources/sirivoice-probe/Info.plist
echo "build/sirivoice-probe"
