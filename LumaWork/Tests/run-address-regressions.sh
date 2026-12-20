#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
app=LumaWork/LumaWork
work=$(mktemp -d "${TMPDIR:-/tmp}/lumawork-address.XXXXXX")
trap 'rm -rf "$work"' EXIT
cp "${1:-$app/crimea-localities.json}" "$work/crimea-localities.json"
{
    echo 'import CoreLocation'
    sed -n '/^nonisolated struct AppleRouteCoordinate:/,/^}/p' "$app/HomeFeature/AppleRouteDistance.swift"
    sed -n '/^nonisolated struct ClosedRequestInfoField:/,/^nonisolated struct ClosedRequestsSnapshot:/{ /^nonisolated struct ClosedRequestsSnapshot:/!p; }' "$app/AppModels.swift"
} > "$work/Models.swift"
xcrun swiftc "$work/Models.swift" "$app/AddressNormalization.swift" "$app/HomeFeature/YandexRouteLinks.swift" \
    "$app/ClosedRequestsFeature/ClosedRequestsIndexSupport.swift" \
    "$app/SimpleOneRequestsFeature/SimpleOneRequestsModels.swift" \
    "$app/ActiveSimpleOneRequestDetailScreen/ActiveSimpleOneRequestData.swift" \
    LumaWork/Tests/AddressNormalizationTests.swift -o "$work/tests"
"$work/tests"
