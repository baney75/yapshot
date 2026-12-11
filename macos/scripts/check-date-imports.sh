#!/bin/bash
# macOS 27.2 (26B5091g) passes the SDK availability check but lacks Date.>=.
# Inspect every slice of the optimized app, since unit tests link a different binary.
set -euo pipefail
imports=$(xcrun nm -arch all -u "$1")
if grep -Fq '_$s10Foundation4DateV2geoiySbAC_ACtFZ' <<<"$imports"; then
  echo "Yapshot imports Date.>=, which crashes on macOS 27.2 (26B5091g). Compare time intervals instead." >&2
  exit 1
fi
