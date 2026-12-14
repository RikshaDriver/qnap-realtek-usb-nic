#!/usr/bin/env bash
# Assemble + build the .qpkg with the official QDK container, then assert the
# artefact (docs/references/qdk-notes.md §6).
#
#   scripts/qpkg-build.sh [build-number] [--require-all] [--host-python <exe>]
#
# - version: matrix.json driver.version (QPKG_VER, <= 10 chars by design)
# - build-number: arg, else $GITHUB_RUN_NUMBER, else 1  -> QPKG_RELEASE,
#   shows up in the .qpkg filename as -<number>
# - payload: package/shared/modules/<kernelrelease>/<abiKey>/r8152.ko assembled
#   from out/<id>/ (run scripts/build-target.sh first). The abiKey (arch + kernel
#   page size, e.g. armv7-4k) is pinned in the matrix row because one
#   kernelrelease can carry several ABIs and vermagic cannot tell them apart.
#   Rows without artifacts are skipped unless --require-all (release.yml uses it;
#   ci.yml smoke does not).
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
  abi="$("$PY" scripts/matrix.py abi "$id")" || exit 1
  dest="package/shared/modules/$krel/$abi"
  case "$(ls "$dest" 2>/dev/null)" in *r8152.ko*) echo "error: two rows write $dest" >&2; exit 1 ;; esac
  mkdir -p "$dest"
  cp "out/$id/r8152.ko" "$dest/"
  for f in build-info.json sha256sums.txt; do
    [ -f "out/$id/$f" ] && cp "out/$id/$f" "$dest/"
  done
  echo "  payload modules/$krel/$abi/r8152.ko"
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
import io, json, tarfile
offs, p = [], 0
while True:
    o = data.find(b"\x1f\x8b\x08", p)
    if o < 0: break
    offs.append(o); p = o + 1
members = set()
abiinfo = {}
for o in offs:
    try:
        tf = tarfile.open(fileobj=io.BytesIO(data[o:]), mode="r:gz")
    except Exception:
        continue
    for m in tf.getmembers():
        if not m.isfile():
            continue
        members.add(m.name)
        if m.name.endswith("/build-info.json") and 0 < m.size < 200000:
            try:
                abiinfo[m.name] = json.load(tf.extractfile(m))
            except Exception:
                abiinfo[m.name] = None
if not members:
    fail("no readable tar.gz layer inside the qpkg")
for req in ("./%s.sh" % name, "./50-usb-realtek-net.rules"):
    if req not in members:
        fail("payload missing %s" % req)
# Payload layout is modules/<kernelrelease>/<abiKey>/r8152.ko. The abiKey is the
# string the service script recomputes on the NAS (uname -m + KernelPageSize from
# /proc/self/smaps), so every module directory must be named by an abiKey, sit
# under its kernelrelease, and carry a build-info.json saying the same thing.
# A payload sorted wrongly then fails here instead of loading a wrong module on
# a box where the mistake would be silent (page size is not in vermagic).
import json, posixpath
kos = sorted(m for m in members if m.startswith("./modules/") and m.endswith("/r8152.ko"))
if not kos:
    fail("payload has no modules/<kernelrelease>/<abiKey>/r8152.ko")
bad = [k for k in kos if len(k.split("/")) != 5]
if bad:
    fail("module(s) not under modules/<kernelrelease>/<abiKey>/: %s" % ", ".join(bad))
for ko in kos:
    parts = ko.split("/")
    krel, abidir = parts[2], parts[3]
    bi = abiinfo.get("%s/build-info.json" % posixpath.dirname(ko))
    if bi is None:
        fail("%s has no readable build-info.json next to it" % ko)
    if bi.get("abiKey") != abidir:
        fail("%s: build-info abiKey %r != directory %r" % (ko, bi.get("abiKey"), abidir))
    if bi.get("kernelrelease") != krel:
        fail("%s: build-info kernelrelease %r != directory %r" % (ko, bi.get("kernelrelease"), krel))
    print("ok    modules/%s/%s  sha256 %s" % (krel, abidir, (bi.get("sha256") or "?")[:16]))
print("ok    payload: service program + udev rule + %d module(s) across %d ABI(s)"
      % (len(kos), len({(k.split('/')[2], k.split('/')[3]) for k in kos})))
PYEOF
[ $? -eq 0 ] || exit 1

# ---- 4. per-kernel zips (gist-compatible drop-ins) -----------------------------
"$PY" - "$VER" "$BUILD_NUMBER" <<'PYEOF'
import json, os, sys, zipfile
ver, num = sys.argv[1:3]
m = json.load(open("matrix.json", encoding="utf-8"))
readme = (
    "r8152 v%s (qpkg release %s)\n\n"
    "Standalone module for one kernel AND ONE KERNEL ABI, for people who prefer\n"
    "loading it by hand over installing the QPKG. These zips keep the shape of the\n"
    "original manual compile guide, \"Compiling Realtek RTL8152/8156 drivers for QNAP\":\n"
    "  https://gist.github.com/RikshaDriver/0388ba3f38f89eb975ebb0b915860ec2\n\n"
    "This zip holds exactly the module the QPKG ships, for exactly one kernel.\n"
    "build-info.json says which ABI: \"abiKey\" (arch + kernel page size).\n\n"
    "  1. Check:  uname -r   must equal the kernelrelease in the directory name.\n"
    "     Check:  awk '/^KernelPageSize:/{print $2; exit}' /proc/self/smaps\n"
    "             must equal the page size in that abiKey. vermagic does NOT carry\n"
    "             page size and QTS busybox has no getconf; a module built for the\n"
    "             wrong page size loads and misparses packets instead of failing.\n"
    "  2. insmod modules/<uname -r>/r8152.ko   (see build-info.json for provenance)\n"
    "  3. Optional boot autoload: call insmod from /etc/init.d/autorun.sh or the\n"
    "     RealtekUSBNIC QPKG service script (which picks the ABI itself and also\n"
    "     restores the stock module).\n\n"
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
    # name the ABI on the line humans read: releaseLabel carries it for the arm
    # rows (..._arm64_4k) but not for x86_64, and the zip's own layout is flat, so
    # this is the only place the page size is stated outside build-info.json.
    print("  zip     %s  (kernel %s, abi %s)"
          % (out, krel, (row.get("abi") or {}).get("payloadKey", "unpinned")))
PYEOF
[ $? -eq 0 ] || exit 1

# ---- 5. build-info.txt + SHA256SUMS.txt ----------------------------------------
{
  echo "$NAME v$VER release-$BUILD_NUMBER"
  echo "generated: $(date -u '+%Y-%m-%dT%H:%M:%SZ')"
  # On a CI runner HEAD is detached, so `abbrev-ref` would report the literal
  # "HEAD"; the ref that triggered the run is the honest name (and is empty in a
  # local build, where the checked-out branch is what we have).
  echo "git:       $(git rev-parse --short HEAD 2>/dev/null || echo unknown) @${GITHUB_REF_NAME:-$(git rev-parse --abbrev-ref HEAD 2>/dev/null || echo unknown)}"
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
print("  abi         %s  (payload %s)" % (
    bi.get("abiKey") or (row.get("abi") or {}).get("payloadKey") or "??",
    bi.get("payloadPath") or "??"))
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
