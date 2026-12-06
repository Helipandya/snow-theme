#!/bin/zsh
# Build and run SnowTheme
cd "$(dirname "$0")"
swiftc -O -target "$(uname -m)-apple-macos12" SnowTheme.swift -o SnowTheme || exit 1
echo "Build succeeded ❄︎  Use the ❄︎ menu bar icon to pause, change the snow amount or quit"
./SnowTheme
