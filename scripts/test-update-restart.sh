#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
build_dir="$(mktemp -d -t focus-studio-restart-tests)"
trap 'rm -f "$build_dir/restart-test"; rmdir "$build_dir"' EXIT
swiftc -parse-as-library \
    Sources/FocusStudio/AppTermination.swift \
    Tests/FocusStudioUpdateRestartTests/main.swift \
    -o "$build_dir/restart-test"
"$build_dir/restart-test"
"$build_dir/restart-test" --refuse-first
