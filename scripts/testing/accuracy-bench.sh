#!/usr/bin/env bash
# Compiles and runs accuracy-bench.swift (see there). Needs the English (India) speech model.
set -euo pipefail
cd "$(dirname "$0")/../.."
work=build.noindex/bench
mkdir -p "$work"
cp scripts/testing/accuracy-bench.swift "$work/main.swift"
swiftc -O "$work/main.swift" -o "$work/accuracy-bench" 2>&1 | grep -E "error" || true
"$work/accuracy-bench" "$@"
