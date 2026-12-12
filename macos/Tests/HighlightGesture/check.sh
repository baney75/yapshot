#!/bin/bash
# Run with bash Tests/HighlightGesture/check.sh from macos. Never link the app entry point.
set -euo pipefail
cd "$(dirname "$0")/../.."
work=$(mktemp -d "${TMPDIR:-/tmp}/highlight-gesture.XXXXXX")
trap 'rm -rf "$work"' EXIT
swiftc -j 1 -parse-as-library -whole-module-optimization -module-name ShotateCore \
    -emit-object -emit-module -emit-module-path "$work/ShotateCore.swiftmodule" \
    Sources/ShotateCore/{Document,Highlight,MarkLayer,Renderer}.swift -o "$work/ShotateCore.o"
swiftc -j 1 -I "$work" Sources/Shotate/CanvasView.swift Tests/HighlightGesture/main.swift \
    "$work/ShotateCore.o" -o "$work/gesture"
"$work/gesture"
