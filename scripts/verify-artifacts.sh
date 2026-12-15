#!/usr/bin/env bash
# Per-target gates for out/<id>/:
#
#   * out/<id>/r8152.ko + build-info.json + sha256sums.txt exist
#   * modinfo vermagic == matrix vermagic      (skipped while the row pins
#     null: then the ACTUAL vermagic is reported so it can be pinned - the
#     kernelrelease equality is still enforced via build-info)
#   * modinfo version matches driver.version from matrix.json
#   * srcversion looks real (>= 10 hex chars)
#   * sha256 in sha256sums.txt matches the file on disk
#
#   scripts/verify-artifacts.sh              # every matrix target
#   scripts/verify-artifacts.sh id [id...]   # selected targets
#
# exit 0 every row passed · exit 1 at least one failure
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT" || exit 2
PY=""
for cand in python3 python; do
  command -v "$cand" >/dev/null 2>&1 && "$cand" -c 'pass' >/dev/null 2>&1 && { PY="$cand"; break; }
done
[ -n "$PY" ] || { echo "error: python3 required" >&2; exit 2; }

if command -v sha256sum >/dev/null 2>&1; then HASH="sha256sum"
elif command -v shasum >/dev/null 2>&1; then HASH="shasum -a 256"
else echo "error: need sha256sum or shasum" >&2; exit 2; fi

ids=("$@")
[ ${#ids[@]} -gt 0 ] || mapfile -t ids < <("$PY" scripts/matrix.py ids)

fail=0
for id in "${ids[@]}"; do
  echo "--- $id"
  out="out/$id"
  info="$out/build-info.json"
  ko="$out/r8152.ko"
  bad() { echo "  FAIL  $*"; fail=1; }
  ok()  { echo "  ok    $*"; }

  if [ ! -f "$ko" ] || [ ! -f "$info" ]; then
    bad "missing $ko or $info (run scripts/build-target.sh $id)"
    continue
  fi

  verdict="$("$PY" - "$id" "$info" <<'PYEOF'
import json, sys
tid, info_path = sys.argv[1:3]
m = json.load(open("matrix.json", encoding="utf-8"))
row = next(r for r in m["targets"] if r["id"] == tid)
info = json.load(open(info_path, encoding="utf-8"))
want_vm = row.get("vermagic")
want_rel = row["kernelrelease"]
want_ver = m["driver"]["version"]
problems, notes = [], []
if info.get("kernelrelease") != want_rel:
    problems.append("build-info kernelrelease %r != matrix %r" % (info.get("kernelrelease"), want_rel))
# The payload path is a promise to the loader ("a <abiKey> box may insmod this"),
# so it gets checked twice from two directions: against the row, and against the
# kernel tree the build actually ran in - which the build image recorded for
# itself. The second one is the witness that matters: the label and the row agree
# by construction, so only the tree can catch a row built in the wrong image.
want_abi = (row.get("abi") or {}).get("payloadKey")
tree_abi = ((info.get("buildEnv") or {}).get("kernelConfig") or {}).get("abiDerived")
if want_abi:
    if info.get("abiKey") != want_abi:
        problems.append("build-info abiKey %r != matrix %r" % (info.get("abiKey"), want_abi))
    if tree_abi is None:
        notes.append("build-env metadata has no abiDerived - artifact not cross-checked against its kernel tree")
    elif tree_abi != want_abi:
        problems.append("payload path says %s but the kernel tree it was built in was %s - a %s box "
                        "would load a module compiled for a %s one" % (want_abi, tree_abi, want_abi, tree_abi))
vm = info.get("vermagic") or ""
if want_vm is None:
    notes.append("vermagic UNPINNED in matrix - actual: %r (pin it from a device capture)" % vm)
else:
    if vm.strip() != want_vm.strip():
        problems.append("vermagic %r != matrix %r" % (vm, want_vm))
mv = (info.get("modversion") or "")
if want_ver not in mv:
    problems.append("modinfo version %r does not contain driver.version %r" % (mv, want_ver))
sv = info.get("srcversion") or ""
hexish = all(c in "0123456789ABCDEFabcdef" for c in sv)
if len(sv) < 10 or not hexish:
    problems.append("srcversion %r implausible" % sv)
for p in problems:
    print("FAIL\t%s" % p)
for n in notes:
    print("NOTE\t%s" % n)
if not problems and not notes:
    print("OK\tvermagic %r == pinned" % vm)
PYEOF
)"
  while IFS=$'\t' read -r tag msg; do
    [ -n "$tag" ] || continue
    case "$tag" in
      FAIL) echo "  FAIL  $msg"; fail=1 ;;
      NOTE) echo "  NOTE  $msg" ;;
      OK)   echo "  ok    $msg" ;;
    esac
  done <<< "$verdict"

  # sha256sums cross-check (host-side, independent of build machine)
  if [ -f "$out/sha256sums.txt" ]; then
    ( cd "$out" && $HASH -c --status sha256sums.txt ) \
      && ok "sha256sums.txt verifies" || bad "sha256sums.txt mismatch"
  else
    bad "missing sha256sums.txt"
  fi
done

if [ "$fail" -eq 0 ]; then echo "verify: all rows passed"; else echo "verify: FAILURES" >&2; fi
exit "$fail"
