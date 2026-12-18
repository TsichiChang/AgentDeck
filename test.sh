#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p .build
arch="$(uname -m)"
sources=()
for file in Sources/*.swift; do
  [ "$file" = "Sources/App.swift" ] && continue
  sources+=("$file")
done
xcrun swiftc -swift-version 5 -target "${arch}-apple-macosx14.0" -strict-concurrency=complete -parse-as-library "${sources[@]}" Tests/AgentDeckTests.swift -o .build/AgentDeckTests
.build/AgentDeckTests
