#!/usr/bin/env bash
# Assemble + build the .qpkg with the official QDK container, then assert the
# artefact (docs/references/qdk-notes.md §6).
#
#   scripts/qpkg-build.sh [build-number] [--require-all] [--host-python <exe>]
#
# - version: matrix.json driver.version (QPKG_VER, <= 10 chars by design)
# - build-number: arg, else $GITHUB_RUN_NUMBER, else 1  -> QPKG_RELEASE,
#   shows up in the .qpkg filename as -<number>
# - payload: package/shared/modules/<kernelrelease>/r8152.ko assembled from
#   out/<id>/ (run scripts/build-target.sh first). Rows without artifacts are
#   skipped unless --require-all (release.yml uses it; ci.yml smoke does not).
# - outputs in dist/:
#     RealtekUSBNIC_<ver>-<n>.qpkg          generic (all archs/kernels)
#     r8152_v<ver>_<releaseLabel>.zip       per-kernel drop-ins (gist naming)
#     build-info.txt  SHA256SUMS.txt
#
# exit 0 built + all assertions green · exit 1 missing input / assertion fail
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT" || exit 2
BUILD_NUMBER="${1:-${GITHUB_RUN_NUMBER:-1}}"; shift || true
case "$BUILD_NUMBER" in ''|*[!0-9]*) echo "error: build number must be numeric (got '$BUILD_NUMBER')" >&2; exit 1 ;; esac
require_all=0
for a in "$@"; do
  case "$a" in
    --require-all) require_all=1 ;;
    *) echo "unknown option: $a" >&2; exit 1 ;;
  esac
done

PY=""
for cand in python3 python; do
  command -v "$cand" >/dev/null 2>&1 && "$cand" -c 'pass' >/dev/null 2>&1 && { PY="$cand"; break; }
done
[ -n "$PY" ] || { echo "error: python3 required (matrix.json + assertions)" >&2; exit 1; }
command -v docker >/dev/null 2>&1 || { echo "error: docker required (QDK runs in openeuler/qdk)" >&2; exit 1; }

VER="$("$PY" -c 'import json;print(json.load(open("matrix.json"))["driver"]["version"])')"
QDK_IMAGE="$("$PY" -c 'import json;print(json.load(open("matrix.json"))["package"]["qdkImage"])')"
NAME="$("$PY" -c 'import json;print(json.load(open("matrix.json"))["package"]["name"])')"
[ ${#NAME} -le 20 ] || { echo "error: QPKG_NAME '$NAME' exceeds 20-byte tail field" >&2; exit 1; }
[ ${#VER} -le 10 ] || { echo "error: QPKG_VER '$VER' exceeds 10-byte tail field" >&2; exit 1; }

echo "=== qpkg-build: $NAME v$VER release-$BUILD_NUMBER ==="

# ---- 1. assemble payload ------------------------------------------------------
mapfile -t ids < <("$PY" scripts/matrix.py ids)
built=()
for id in "${ids[@]}"; do
  krel="$("$PY" scripts/matrix.py row "$id" | "$PY" -c 'import json,sys;print(json.load(sys.stdin)["kernelrelease"])')"
  if [ -f "out/$id/r8152.ko" ]; then
    built+=("$id:$krel")
  elif [ "$require_all" -eq 1 ]; then
    echo "error: --require-all but out/$id/r8152.ko missing" >&2; exit 1
  else
    echo "  skip    $id (no artifacts)"
  fi
done
[ ${#built[@]} -gt 0 ] || { echo "error: nothing to package - run scripts/build-target.sh first" >&2; exit 1; }

# shared/ = the TRACKED service script (package/shared/RealtekUSBNIC.sh,
# wired as QPKG_SERVICE_PROGRAM) plus generated payload. Wipe ONLY the
# generated part: `rm -rf package/shared` once shipped a .qpkg with no
# service script at all (v2.22.1-r1), and boot-time loading died quietly.
rm -rf package/shared/modules
mkdir -p package/shared
for pair in "${built[@]}"; do
  id="${pair%%:*}"; krel="${pair##*:}"
  mkdir -p "package/shared/modules/$krel"
  cp "out/$id/r8152.ko" "package/shared/modules/$krel/"
  for f in build-info.json sha256sums.txt; do
    [ -f "out/$id/$f" ] && cp "out/$id/$f" "package/shared/modules/$krel/"
  done
done
cp driver/50-usb-realtek-net.rules package/shared/
[ -f LICENSE ] && cp LICENSE package/shared/LICENSE
# service program named in qpkg.cfg must be present in the assembled payload
svc="$("$PY" -c 'import re,sys
m = re.search(r"QPKG_SERVICE_PROGRAM=\"([^\"]+)\"", open("package/qpkg.cfg", encoding="utf-8").read())
print(m.group(1) if m else "")')"
[ -n "$svc" ] || { echo "error: no QPKG_SERVICE_PROGRAM in package/qpkg.cfg" >&2; exit 1; }
[ -f "package/shared/$svc" ] || { echo "error: service program package/shared/$svc missing (tracked file - do not let builds wipe it)" >&2; exit 1; }

# icons (QTS expects three GIFs; see qdk-notes §5.1)
missing_icon=0
for ic in "$NAME.gif" "$NAME"_gray.gif "$NAME"_80.gif; do
  [ -f "package/icons/$ic" ] || missing_icon=1
done
if [ "$missing_icon" -eq 1 ]; then
  if "$PY" scripts/make-icons.py 2>/dev/null; then :; else
    echo "error: package/icons/{${NAME}.gif,${NAME}_gray.gif,${NAME}_80.gif} missing and make-icons.py failed (needs Pillow)" >&2
    exit 1
  fi
fi

# CRLF guard: everything shipped to a NAS must be LF (hooyao runs dos2unix for
# exactly this reason; do it structurally instead).
if grep -rlq $'\r' package --include='*.sh' --include='package_routines' --include='qpkg.cfg' --include='*.rules' 2>/dev/null; then
  echo "error: CRLF found in package files (set .gitattributes + editor to LF)" >&2; exit 1
fi

# ---- 2. qbuild in the QDK container -------------------------------------------
rm -rf dist; mkdir -p dist
echo "  qbuild via $QDK_IMAGE"
docker run --rm -v "$ROOT":/workspace -w /workspace "$QDK_IMAGE" \
  sh -c "cp -a /workspace/package /tmp/pk && cd /tmp/pk \
         && qbuild --build-version '$VER' --build-number '$BUILD_NUMBER' --build-dir /workspace/dist" \
  || { echo "error: qbuild failed" >&2; exit 1; }
qdk_out="$(find dist -maxdepth 1 -name '*.qpkg' | head -n1)"
[ -n "$qdk_out" ] || { echo "error: qbuild produced no .qpkg" >&2; ls -la dist; exit 1; }
QPKG="dist/${NAME}_${VER}-${BUILD_NUMBER}.qpkg"
[ "$qdk_out" = "$QPKG" ] || mv "$qdk_out" "$QPKG"
# md5 sidecar follows the renamed file
[ -f "$qdk_out.qpkg.md5" ] && mv "$qdk_out.qpkg.md5" "$QPKG.md5"
docker run --rm -v "$ROOT":/workspace -w /workspace "$QDK_IMAGE" \
  sh -c "chown -R $(id -u 2>/dev/null || echo 0):$(id -g 2>/dev/null || echo 0) /workspace/dist" 2>/dev/null || true

# ---- 3. assertions (qdk-notes §6.2) -------------------------------------------
"$PY" - "$QPKG" "$NAME" "$VER" <<'PYEOF'
import sys
path, name, ver = sys.argv[1:4]
data = open(path, "rb").read()
def fail(m):
    print("FAIL  %s" % m); sys.exit(1)
if not data.startswith(b"#!/"):
    fail("qpkg does not start with a shebang script header")
if len(data) < 4096:
    fail("qpkg suspiciously small (%d bytes)" % len(data))
tail = data[-100:]
got_name = tail[60:80].decode("ascii", "replace").rstrip()
got_ver = tail[80:90].decode("ascii", "replace").rstrip()
got_flag = tail[90:100].decode("ascii", "replace")
if got_name != name:
    fail("tail name field %r != %r" % (got_name, name))
if got_ver != ver:
    fail("tail version field %r != %r" % (got_ver, ver))
if not got_flag.startswith("QNAPQPKG"):
    fail("tail flag field %r does not start with QNAPQPKG" % got_flag)
print("ok    tail: name=%r version=%r flag=%r" % (got_name, got_ver, got_flag.strip()))
# open the real payload: a .qpkg is shebang header + gzip'd tar layer(s) + tail
import io, tarfile
offs, p = [], 0
while True:
    o = data.find(b"\x1f\x8b\x08", p)
    if o < 0: break
    offs.append(o); p = o + 1
members = set()
for o in offs:
    try:
        tf = tarfile.open(fileobj=io.BytesIO(data[o:]), mode="r:gz")
        members |= {m.name for m in tf.getmembers() if m.isfile()}
    except Exception:
        pass
if not members:
    fail("no readable tar.gz layer inside the qpkg")
for req in ("./%s.sh" % name, "./50-usb-realtek-net.rules"):
    if req not in members:
        fail("payload missing %s" % req)
kos = sorted(m for m in members if m.startswith("./modules/") and m.endswith("/r8152.ko"))
if not kos:
    fail("payload has no modules/<kernelrelease>/r8152.ko")
print("ok    payload: service program + udev rule + %d kernel module(s)" % len(kos))
PYEOF
[ $? -eq 0 ] || exit 1

# ---- 4. per-kernel zips (gist-compatible drop-ins) -----------------------------
"$PY" - "$VER" "$BUILD_NUMBER" <<'PYEOF'
import json, os, sys, zipfile
ver, num = sys.argv[1:3]
m = json.load(open("matrix.json", encoding="utf-8"))
readme = (
    "r8152 v%s (qpkg release %s)\n\n"
    "Standalone module for one kernel, for people who prefer loading it by hand\n"
    "over installing the QPKG. These zips keep the shape of the original manual\n"
    "compile guide, \"Compiling Realtek RTL8152/8156 drivers for QNAP\":\n"
    "  https://gist.github.com/RikshaDriver/0388ba3f38f89eb975ebb0b915860ec2\n\n"
    "This zip holds exactly the module the QPKG ships, for exactly one kernel.\n\n"
    "  1. Check:  uname -r   must equal the kernelrelease in the directory name.\n"
    "  2. insmod modules/<uname -r>/r8152.ko   (see build-info.json for provenance)\n"
    "  3. Optional boot autoload: call insmod from /etc/init.d/autorun.sh or the\n"
    "     RealtekUSBNIC QPKG service script (which also restores the stock module).\n\n"
    "Loading requires an empty r8152 slot (rmmod the stock one first; unplug the\n"
    "NIC if it is carrying traffic).\n" % (ver, num))
os.makedirs("dist", exist_ok=True)
for row in m["targets"]:
    tid, krel = row["id"], row["kernelrelease"]
    src = "out/%s/r8152.ko" % tid
    if not os.path.exists(src):
        continue
    out = "dist/r8152_v%s_%s.zip" % (ver, row["releaseLabel"])
    with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED) as z:
        z.write(src, "modules/%s/r8152.ko" % krel)
        for f in ("build-info.json", "sha256sums.txt"):
            p = "out/%s/%s" % (tid, f)
            if os.path.exists(p):
                z.write(p, "modules/%s/%s" % (krel, f))
        z.write("driver/50-usb-realtek-net.rules", "50-usb-realtek-net.rules")
        z.writestr("README-install.txt", readme)
    print("  zip     %s" % out)
PYEOF
[ $? -eq 0 ] || exit 1

# ---- 5. build-info.txt + SHA256SUMS.txt ----------------------------------------
{
  echo "$NAME v$VER release-$BUILD_NUMBER"
  echo "generated: $(date -u '+%Y-%m-%dT%H:%M:%SZ')"
  echo "git:       $(git rev-parse --short HEAD 2>/dev/null || echo unknown)$(git rev-parse --abbrev-ref HEAD 2>/dev/null | sed 's/^/ @/')"
  echo "driver upstream: $( "$PY" -c 'import json;d=json.load(open("matrix.json"))["driver"];print(d["upstreamRepo"]+" "+d["trackedRef"])' )"
  echo
  for pair in "${built[@]}"; do
    id="${pair%%:*}"
    "$PY" - "$id" "$VER" <<'PYEOF'
import json, sys
tid, ver = sys.argv[1:3]
m = json.load(open("matrix.json", encoding="utf-8"))
row = next(r for r in m["targets"] if r["id"] == tid)
try:
    bi = json.load(open("out/%s/build-info.json" % tid, encoding="utf-8"))
except FileNotFoundError:
    bi = {}
print("target %s" % tid)
print("  driver      v%s  (tracked %s)" % (ver, m["driver"]["trackedRef"]))
print("  kernel      %s  (vermagic %s)" % (row["kernelrelease"], bi.get("vermagic") or "??"))
print("  ko sha256   %s" % (bi.get("sha256") or "??"))
print("  srcversion  %s" % (bi.get("srcversion") or "??"))
print("  build env   %s" % json.dumps(bi.get("buildEnv", {})))
print("  row status  %s%s" % (row["status"], "  [PROVISIONAL]" if row.get("gate") == "advisory" else ""))
print()
PYEOF
  done
} > dist/build-info.txt
( cd dist && find . -maxdepth 1 -type f ! -name SHA256SUMS.txt -exec sha256sum {} + | sed 's|\./||' | sort > SHA256SUMS.txt )

echo "=== done ==="
ls -la dist/
