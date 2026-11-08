#!/bin/zsh
# Builds Game Button.app into ~/Applications. Needs the Xcode command line tools.
set -e
cd "$(dirname "$0")"
APP=~/Applications/"Game Button.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
swiftc -O -swift-version 5 main.swift -o "$APP/Contents/MacOS/GameButton"
cp Info.plist "$APP/Contents/Info.plist"
cp AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
codesign --force -s - "$APP"
echo "built $APP"
