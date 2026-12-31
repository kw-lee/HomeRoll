#!/bin/bash
# Run a release build on a dedicated simulator. No Immich credentials required.
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
runtime=${RUNTIME:-27.3}
runs=${1:-3}
[[ "$runs" =~ ^[1-9][0-9]*$ && "$runtime" =~ ^[0-9]+\.[0-9]+$ ]] || exit 2
name="HomeRoll Bench $runtime"
id=$(xcrun simctl list devices available | awk -F '[()]' -v name="$name" '$1 == "    " name " " {print $2; exit}')
if [[ -z "$id" ]]; then
    id=$(xcrun simctl create "$name" com.apple.CoreSimulator.SimDeviceType.iPhone-17 \
        "com.apple.CoreSimulator.SimRuntime.iOS-${runtime/./-}")
fi
echo "$name ($id)"
xcrun simctl bootstatus "$id" -b
mkdir -p build
xcodegen generate -q
xcodebuild -project HomeRoll.xcodeproj -scheme HomeRoll -configuration Release \
    -destination "platform=iOS Simulator,id=$id" -derivedDataPath build/benchmark \
    SWIFT_ACTIVE_COMPILATION_CONDITIONS=HOMEROLL_BENCHMARK build >build/benchmark.log 2>&1 || {
    grep -E 'error:|BUILD FAILED' build/benchmark.log >&2
    exit 1
}
app=org.homeroll.app
xcrun simctl install "$id" build/benchmark/Build/Products/Release-iphonesimulator/HomeRoll.app
data=$(xcrun simctl get_app_container "$id" "$app" data)
run_case() {
    local report="$data/Documents/benchmark.txt"
    # The previous report belongs only to the benchmark app.
    xcrun simctl terminate "$id" "$app" 2>/dev/null || true
    if [[ -f "$report" ]]; then mv "$report" build/last-benchmark.txt; fi
    xcrun simctl launch "$id" "$app" "$@"
    for ((tick=0; tick<240; tick++)); do
        if [[ -s "$report" ]]; then
            cat "$report"
            echo
            grep -q '^error:' "$report" && return 1
            return 0
        fi
        sleep .25
    done
    echo "Timed out waiting for $report" >&2
    return 1
}
run_case --seed
for ((i=0; i<runs; i++)); do run_case; done
