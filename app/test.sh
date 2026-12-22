#!/bin/zsh
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p app/.build/release/Modules
swiftc -emit-library -static -module-name MonitorCore \
  -emit-module-path app/.build/release/Modules/MonitorCore.swiftmodule \
  app/Core/MonitorCore.swift app/Core/TaskPresentation.swift \
  -o app/.build/release/Modules/libMonitorCore.a
swiftc -parse-as-library -O -module-name CodexMonitorMenu \
  -I app/.build/release/Modules -L app/.build/release/Modules -lMonitorCore \
  app/Tests/MonitorTests/MonitorTests.swift -o app/.build/release/MonitorTests
app/.build/release/MonitorTests
