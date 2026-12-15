#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
PATCH_DIR="$ROOT/android/patches-winlator"

shopt -s nullglob
patches=("$PATCH_DIR"/*.patch)
(("${#patches[@]}" > 0)) || { echo "No Winlator port patches found" >&2; exit 2; }

for patch in "${patches[@]}"; do
  if git -C "$ROOT" apply --check "$patch"; then
    git -C "$ROOT" apply "$patch"
    echo "APPLIED: $(basename "$patch")"
  elif git -C "$ROOT" apply --reverse --check "$patch"; then
    echo "ALREADY_PRESENT: $(basename "$patch")"
  else
    echo "CONFLICT: $(basename "$patch")" >&2
    exit 1
  fi
done
