#!/bin/bash
# Builds APKRunner.app. Needs only the Swift toolchain that ships with Xcode / Command Line Tools.
set -euo pipefail
cd "$(dirname "$0")"

APP="APKRunner.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

swiftc -O -swift-version 5 -target "$(uname -m)-apple-macos12.0" Sources/*.swift -o "$APP/Contents/MacOS/APKRunner"
cp Info.plist "$APP/Contents/Info.plist"

ICONSET="$(mktemp -d)/AppIcon.iconset"
swift Tools/make_icon.swift "$ICONSET"
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"

codesign --force --sign - "$APP"
echo "Built $(pwd)/$APP"
