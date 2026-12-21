#!/bin/sh
# Builds build/A7iii.app (no Xcode project needed). Run: ./build.sh && open build/A7iii.app
set -e
cd "$(dirname "$0")"
mkdir -p build
swiftc -swift-version 5 App/PropInfo.swift App/Tests/main.swift -o build/selftest && build/selftest
APP=build/A7iii.app
mkdir -p "$APP/Contents/MacOS"
swiftc -swift-version 5 -O -target arm64-apple-macos14 App/main.swift App/SonyCamera.swift App/PTPIP.swift App/PropInfo.swift \
  -o "$APP/Contents/MacOS/A7iii"
cp App/Info.plist "$APP/Contents/"
codesign --force -s - "$APP"
echo "Built $APP"
