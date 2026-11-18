#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
task_test_dir="$(mktemp -d "${TMPDIR:-/tmp}/lumawork-request-sla.XXXXXX")"
trap 'rm -rf "$task_test_dir"' EXIT
python3 - "$task_test_dir/Models.swift" <<'PY'
from pathlib import Path
import sys
source = Path('LumaWork/LumaWork/AppModels.swift').read_text()
start = source.index('nonisolated struct ClosedRequestInfoField:')
end = source.index('nonisolated struct TimeReportEntry:', start)
Path(sys.argv[1]).write_text('import Foundation\n' + source[start:end])
PY
xcrun swiftc -parse-as-library "$task_test_dir/Models.swift" \
    LumaWork/LumaWork/AddressNormalization.swift \
    LumaWork/LumaWork/SimpleOneRequestsFeature/SimpleOneRequestsModels.swift \
    LumaWork/LumaWork/ActiveSimpleOneRequestDetailScreen/ActiveSimpleOneRequestData.swift \
    LumaWork/Tests/test-request-sla.swift -o "$task_test_dir/tests"
"$task_test_dir/tests"
