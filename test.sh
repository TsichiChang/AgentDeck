#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p .build
arch="$(uname -m)"
xcrun swiftc -swift-version 5 -target "${arch}-apple-macosx14.0" -parse-as-library Sources/Models.swift Sources/Preferences.swift Sources/SessionBoard.swift Sources/Made90Simulator.swift Sources/Made90CodexEvent.swift Sources/Made90CodexWire.swift Sources/Made90HardwareSession.swift Sources/Made90CodexReplay.swift Sources/Made90LightingPreview.swift Sources/DeckSignalTrace.swift Sources/SessionSynchronizer.swift Sources/SessionTransitions.swift Sources/CommandGate.swift Sources/T3Client.swift Sources/DeckStore.swift Tests/AgentDeckTests.swift -o .build/AgentDeckTests
.build/AgentDeckTests
