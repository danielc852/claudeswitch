#!/bin/zsh
# Build ClaudeSwitch.app into ~/Applications and (re)launch it.
set -e
cd "$(dirname "$0")"
APP=~/Applications/ClaudeSwitch.app
mkdir -p "$APP/Contents/MacOS"
cp Info.plist "$APP/Contents/Info.plist"
swiftc -O main.swift -o "$APP/Contents/MacOS/ClaudeSwitch"
codesign -s - --force "$APP"
pkill -x ClaudeSwitch || true
open "$APP"
echo "Installed $APP"
