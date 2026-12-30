#!/bin/bash
# Checks the counting logic. Doesn't touch your settings or apps.
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p build
swiftc -swift-version 5 Sources/Core.swift Tests/main.swift -o build/tests
./build/tests
# "./test.sh live" also opens and closes Calculator to check the real steps.
if [ "${1:-}" = live ]; then
  mkdir -p build/live && cp Tests/live/main.swift build/live/main.swift
  swiftc -swift-version 5 Sources/Core.swift Sources/System.swift Sources/Model.swift build/live/main.swift -o build/livetests
  ./build/livetests
fi
