#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p .build dist/AgentDeck.app/Contents/MacOS
arch="$(uname -m)"
xcrun swiftc -swift-version 5 -target "${arch}-apple-macosx14.0" -O -parse-as-library Sources/*.swift -o .build/AgentDeck
cp .build/AgentDeck dist/AgentDeck.app/Contents/MacOS/AgentDeck
cp Info.plist dist/AgentDeck.app/Contents/Info.plist
/usr/bin/codesign --force --sign - dist/AgentDeck.app
printf '\nBuilt: %s\n' "$PWD/dist/AgentDeck.app"
