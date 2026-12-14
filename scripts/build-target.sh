#!/usr/bin/env bash
# Build r8152.ko for one matrix target. Same entry point inside the build-env
# container (CI) and on a workstation with docker (local).
#
#   scripts/build-target.sh <target-id>          # docker: run the row's image
#   scripts/build-target.sh <target-id> --native # run inside a prepared image
#
# In container mode the repo is mounted read-only at /src and outputs are
# written to /src/out/<id>/ - which is <repo>/out/<id>/ on the host.
# The kernel tree is the one baked into the image at /opt/kernel (built from
# the same matrix row - the kernelrelease gate catches drift).
#
# exit 0  out/<id>/r8152.ko produced with build-info.json + sha256sums.txt
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT" || exit 2
ID="${1:-}"
[ -n "$ID" ] || { echo "usage: $(basename "$0") <target-id> [--native] [--image <ref>]" >&2; exit 2; }
shift
native=0; image=""
while [ $# -gt 0 ]; do
  case "$1" in
    --native) native=1 ;;
    --image) image="${2:-}"; shift ;;
    *) echo "unknown option: $1" >&2; exit 2 ;;
  esac
  shift
done

PY=""
for cand in python3 python; do
  command -v "$cand" >/dev/null 2>&1 && "$cand" -c 'pass' >/dev/null 2>&1 && { PY="$cand"; break; }
done
[ -n "$PY" ] || { echo "error: python3 required" >&2; exit 2; }

row="$(mktemp)"; trap 'rm -f "$row"' EXIT
"$PY" scripts/matrix.py row "$ID" > "$row" || exit 2
[ -s "$row" ] || exit 2

if [ -z "$image" ]; then
  image="$("$PY" -c 'import json,sys;print(json.load(open(sys.argv[1]))["image"])' "$row")"
fi

# ---------------- in-container (native) build --------------------------------
build_native() {
  local arch xcc out src kdir extra ctap xcflags
  arch="$("$PY" -c 'import json,sys;print(json.load(open(sys.argv[1]))["make"]["arch"] or "")' "$row")"
  xcc="$("$PY" -c 'import json,sys;v=json.load(open(sys.argv[1]))["make"].get("crossCompile");print(v or "")' "$row")"
  ctap="$("$PY" -c 'import json,sys;print(json.load(open(sys.argv[1]))["flags"].get("ctapShort","ON"))' "$row")"
  xcflags="$("$PY" -c 'import json,sys;print(json.load(open(sys.argv[1]))["flags"].get("extraCflags",""))' "$row")"
  mapfile -t extra < <("$PY" -c 'import json,sys;print("\n".join(json.load(open(sys.argv[1]))["make"].get("extra",[])))' "$row")

  out="${R8152_OUT:-/src/out}/$ID"
  src="${R8152_SRC:-/src/driver}"
  kdir="${R8152_KERNELDIR:-/opt/kernel}"
  mkdir -p "$out"

  [ -f "$kdir/Makefile" ] || { echo "error: no kernel tree at $kdir (build-env image wrong?)" >&2; return 1; }
  # ARCH must match the build or kconfig re-evaluates the host arch and
  # (arm trees on x86 runners) poisons the value with a '64BIT [Y/n?]' prompt
  local krel; krel="$(make -s -C "$kdir" kernelrelease ${arch:+ARCH=$arch} </dev/null 2>/dev/null)"
  local want; want="$("$PY" -c 'import json,sys;print(json.load(open(sys.argv[1]))["kernelrelease"])' "$row")"
  echo "kernel tree kernelrelease: $krel (matrix wants: $want)"
  [ "$krel" = "$want" ] || { echo "error: image kernel '$krel' != matrix kernelrelease '$want'" >&2; return 1; }

  local cmd=(make "-C$kdir" "M=$src" "-j$(nproc)")
  [ -n "$arch" ] && cmd+=("ARCH=$arch")
  if [ -n "$xcc" ]; then
    command -v "${xcc}gcc" >/dev/null 2>&1 || xcc="/opt/toolchain/bin/${xcc}"
    cmd+=("CROSS_COMPILE=$xcc")
  fi
  [ -n "$xcflags" ] && cmd+=("EXTRA_CFLAGS=$xcflags")
  cmd+=("CONFIG_CTAP_SHORT=$ctap")
  for e in ${extra[*]+"${extra[@]}"}; do [ -n "$e" ] && cmd+=("$e"); done

  echo "build: ${cmd[*]}"
  "${cmd[@]}" || return 1

  [ -f "$src/r8152.ko" ] || { echo "error: build finished without r8152.ko" >&2; return 1; }
  cp "$src/r8152.ko" "$out/"
  cp "$src/modules.order" "$out/" 2>/dev/null || true
  "$PY" - "$out" "$ID" "$kdir" "$krel" <<'PYEOF'
import json, subprocess, sys, os, hashlib
out, tid, kdir, krel = sys.argv[1:5]
def sh(cmd):
    # py3.4-safe (jessie image): Popen + PIPE instead of subprocess.run
    p = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                         universal_newlines=True)
    o = p.communicate()[0]
    return p.returncode, (o or "")
ko = os.path.join(out, "r8152.ko")
def modinfo(field):
    rc, o = sh(["modinfo", "-F", field, ko])
    return o.strip() if rc == 0 else None
with open(ko, "rb") as fh:
    h = hashlib.sha256()
    for c in iter(lambda: fh.read(1 << 20), b""):
        h.update(c)
env = {}
try:
    env = json.load(open("/opt/build-env.json", encoding="utf-8"))
except Exception:
    pass
info = {
    "target": tid, "kernelrelease": krel,
    "vermagic": modinfo("vermagic"), "modversion": modinfo("version"),
    "srcversion": modinfo("srcversion"),
    "name": modinfo("name"), "filename": "r8152.ko",
    "sha256": h.hexdigest(),
    "buildEnv": env or {"note": "/opt/build-env.json missing - image built without metadata?"},
    "toolchain": sh(["uname", "-srvmo"])[1].strip(),
}
with open(os.path.join(out, "build-info.json"), "w") as fh:
    json.dump(info, fh, indent=2); fh.write("\n")
with open(os.path.join(out, "sha256sums.txt"), "w") as fh:
    fh.write("%s  r8152.ko\n" % info["sha256"])
print("  vermagic: %s" % (info["vermagic"] or "??"))
print("  version : %s" % info["modversion"])
print("  srcversion: %s" % info["srcversion"])
PYEOF
  cp "$ROOT/driver/50-usb-realtek-net.rules" "$out/" 2>/dev/null || true
  echo "  -> $out/r8152.ko"
}

if [ "$native" -eq 1 ]; then
  build_native
  exit $?
fi

# ---------------- host: docker wrapper ----------------------------------------
command -v docker >/dev/null 2>&1 || { echo "error: docker required (or run with --native inside the image)" >&2; exit 2; }
echo "=== build-target: $ID via $image ==="
mkdir -p "$ROOT/out/$ID"
docker run --rm \
  -v "$ROOT:/src" \
  -e R8152_OUT=/src/out -e R8152_SRC=/src/driver \
  "$image" \
  /src/scripts/build-target.sh "$ID" --native
