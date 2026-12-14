#!/usr/bin/env bash
# Build + verify every (or selected) matrix target sequentially on this host.
#   scripts/build-all-targets.sh                 # all rows
#   scripts/build-all-targets.sh armv7-4.2.8-alpine
# Requires docker (or run inside each image with --native passed through).
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT" || exit 2
PY=""
for cand in python3 python; do
  command -v "$cand" >/dev/null 2>&1 && "$cand" -c 'pass' >/dev/null 2>&1 && { PY="$cand"; break; }
done
[ -n "$PY" ] || { echo "error: python3 required" >&2; exit 2; }

ids=("$@")
[ ${#ids[@]} -gt 0 ] || mapfile -t ids < <("$PY" scripts/matrix.py ids)
rc=0
for id in "${ids[@]}"; do
  if ! ./scripts/build-target.sh "$id"; then
    echo "!! build failed: $id" >&2; rc=1
  fi
done
./scripts/verify-artifacts.sh "${ids[@]}" || rc=1
exit "$rc"
