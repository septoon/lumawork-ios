#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
test_dir="$(mktemp -d "${TMPDIR:-/tmp}/lumawork-connectivity.XXXXXX")"
trap 'rm -rf "$test_dir"' EXIT
xcrun swiftc -parse-as-library \
    LumaWork/LumaWork/EngineerNetworkDiagnostics.swift \
    LumaWork/LumaWork/EngineerNetworkConnectivity.swift \
    LumaWork/LumaWork/EngineerNetworkSpeedTest.swift \
    LumaWork/Tests/test-network-connectivity.swift -o "$test_dir/tests"
"$test_dir/tests"
