#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
swift test
node --test Tests/AgentMonitorTests/*.test.mjs
