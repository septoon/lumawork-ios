#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
task_test_dir="$(mktemp -d "${TMPDIR:-/tmp}/lumawork-fuel-summary.XXXXXX")"
trap 'rm -rf "$task_test_dir"' EXIT
python3 - "$task_test_dir/Support.swift" <<'PY'
from pathlib import Path
import sys
app = Path('LumaWork/LumaWork')
models = (app / 'AppModels.swift').read_text()
types = (app / 'FuelFeature/FuelServiceStore.swift').read_text()
source = (app / 'FuelFeature/FuelSummarySupport.swift').read_text()
Path(sys.argv[1]).write_text(
    'import Foundation\n'
    + models[models.index('struct FuelRecord:'):models.index('struct FuelRecordInput')]
    + types[types.index('struct FuelSummaryMonth:'):types.index('struct FuelRecordsSnapshot:')]
    + source[source.index('enum FuelSummaryCalculator'):source.index('struct FuelProjection:')]
    + '''
enum AppFormatting {
    static func monthLabel(_ key: String) -> String { key }
    static func number(_ value: Double) -> String { String(value) }
}
''')
PY
xcrun swiftc -parse-as-library "$task_test_dir/Support.swift" LumaWork/Tests/test-fuel-summary.swift -o "$task_test_dir/test"
"$task_test_dir/test"
