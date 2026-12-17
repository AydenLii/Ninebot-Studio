#!/bin/bash
set -eu
cd "$(dirname "$0")"
mkdir -p build/Payload/Ninebot.app build/cache
app=build/Payload/Ninebot.app
export CLANG_MODULE_CACHE_PATH="$PWD/build/cache"
xcrun --sdk iphoneos swiftc -swift-version 5 -target arm64-apple-ios16.0 -sdk "$(xcrun --sdk iphoneos --show-sdk-path)" -whole-module-optimization -Osize App/*.swift -o "$app/Ninebot"
shopt -s nullglob
for asset in Resources/*.ntm Resources/*.bin; do cp "$asset" "$app/"; done
cp Info.plist "$app/"
(cd build && rm -f Ninebot-unsigned.ipa && zip -qr Ninebot-unsigned.ipa Payload)
