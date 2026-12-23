#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
mkdir -p .build
swiftc Sources/Shared/Protocol.swift Sources/Mac/Metrics.swift Tests/TelemetrySmoke.swift -o .build/telemetry-smoke
.build/telemetry-smoke
