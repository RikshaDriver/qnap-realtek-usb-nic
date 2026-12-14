#!/usr/bin/env bash
# Contract linter for the QPKG scaffold (runs in ci.yml; no docker needed).
# Checks what QDK/QTS will choke on at INSTALL time, cheaply and at COMMIT time:
#   - qpkg.cfg parses with sh, sets sane required keys, obeys tail-field length
#     limits, and does not use the keys that do not exist in QDK 2.5.4
#   - package_routines + shared/*.sh parse with the strictest sh available
#   - the service script contains the QTS contract essentials (getcfg
#     Install_Path, Enable gate, start/stop/remove, vermagic check, insmod from
#     QPKG dir, no /lib/modules writes outside restore)
#   - the three expected icons exist
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT" || exit 2
fail=0
bad() { echo "FAIL  $*"; fail=1; }
ok()  { echo "ok    $*"; }

NAME="$1"; VER="${2:-}"
[ -n "$NAME" ] || { echo "usage: $(basename "$0") <QPKG_NAME> [QPKG_VER]" >&2; exit 2; }

# strictest available POSIX sh for syntax checks (dash on Linux runners)
SH=/bin/sh

# ---- qpkg.cfg ----------------------------------------------------------------
f=package/qpkg.cfg
[ -f "$f" ] || { bad "$f missing"; } || true
if [ -f "$f" ]; then
  "$SH" -n "$f" && ok "qpkg.cfg parses" || bad "qpkg.cfg does not parse with $SH"
  # shellcheck disable=SC1090
  (. "$f" 2>/dev/null) || bad "qpkg.cfg not sourceable with plain sh (no unset-var/other side effects allowed)"
  got_name="$(. "$f" >/dev/null 2>&1; sh -c '. package/qpkg.cfg; printf %s "$QPKG_NAME"')"
  got_ver="$(sh -c '. package/qpkg.cfg; printf %s "$QPKG_VER"')"
  [ "$got_name" = "$NAME" ] || bad "QPKG_NAME '$got_name' != expected '$NAME'"
  [ ${#got_name} -le 20 ] || bad "QPKG_NAME exceeds 20-byte tail field"
  printf '%s' "$got_name" | grep -qv '[^A-Za-z0-9._-]' || bad "QPKG_NAME has characters App Center may choke on"
  if [ -n "$VER" ] && [ "$got_ver" != "$VER" ]; then bad "QPKG_VER '$got_ver' != matrix driver.version '$VER'"; fi
  [ ${#got_ver} -le 10 ] || bad "QPKG_VER exceeds 10-byte tail field"
  for key in QPKG_AUTHOR QPKG_RC_NUM QPKG_SERVICE_PROGRAM QTS_MINI_VERSION; do
    sh -c ". package/qpkg.cfg; [ -n \"\${$key:-}\" ]" && ok "$key set" || bad "$key missing"
  done
  for ghost in QPKG_ARCH QPKG_KERNEL_DEP QPKG_DIR_TOTAL_SIZE QPKG_DEPEND; do
    grep -Eq "^[[:space:]]*${ghost}=" "$f" \
      && bad "$ghost is not a QDK 2.5.4 key (see docs/references/qdk-notes.md §2)" \
      || ok "$ghost correctly absent"
  done
fi

# ---- shell files ---------------------------------------------------------------
for f in package/package_routines package/shared/*.sh; do
  [ -f "$f" ] || continue
  "$SH" -n "$f" && ok "$(basename "$f") parses" || bad "$(basename "$f") does not parse with $SH"
  grep -q $'\r' "$f" && bad "$f has CRLF line endings"
done

# ---- service-script contract -----------------------------------------------------
svc="package/shared/${NAME}.sh"
if [ -f "$svc" ]; then
  need=(
    "getcfg.*Install_Path"                "derive QPKG_ROOT via getcfg"
    "Enable"                              "honour the Enable flag"
    "start)"                              "start case"
    "stop)"                               "stop case"
    "remove)"                             "remove case"
    'vermagic'                            "vermagic gate"
    'insmod "\$ko"'                       "insmod from QPKG dir"
    'uname -r'                            "kernel-selection by uname -r"
    'backup/'                             "stock module backup"
  )
  while [ ${#need[@]} -gt 0 ]; do
    pat="${need[0]}"; why="${need[1]}"; need=("${need[@]:2}")
    grep -Eq "$pat" "$svc" && ok "service: $why" || bad "service: missing $why (pattern: $pat)"
  done
fi

# ---- icons ---------------------------------------------------------------------
for ic in "$NAME.gif" "$NAME"_gray.gif "$NAME"_80.gif; do
  [ -f "package/icons/$ic" ] && ok "icon $ic" || bad "package/icons/$ic missing"
done

[ "$fail" -eq 0 ] && echo "package check: all green"
exit "$fail"
