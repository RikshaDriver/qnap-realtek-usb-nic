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
  local arch xcc out src kdir extra ctap xcflags modpost_warn
  arch="$("$PY" -c 'import json,sys;print(json.load(open(sys.argv[1]))["make"]["arch"] or "")' "$row")"
  xcc="$("$PY" -c 'import json,sys;v=json.load(open(sys.argv[1]))["make"].get("crossCompile");print(v or "")' "$row")"
  ctap="$("$PY" -c 'import json,sys;print(json.load(open(sys.argv[1]))["flags"].get("ctapShort","ON"))' "$row")"
  xcflags="$("$PY" -c 'import json,sys;print(json.load(open(sys.argv[1]))["flags"].get("extraCflags",""))' "$row")"
  modpost_warn="$("$PY" -c 'import json,sys;print(1 if json.load(open(sys.argv[1]))["make"].get("modpostWarn") else 0)' "$row")"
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
  # KBUILD_MODPOST_WARN=1 turns modpost's "undefined symbol" from a hard error
  # into a warning. Only a row whose matrix note explains why may set it
  # (make.modpostWarn): it is the escape hatch for a tree that ships no
  # Module.symvers for this arch, and it weakens the build, so the alternative -
  # make.buildVmlinux in prepare-kernel-tree.sh, which generates the real export
  # list - is the one that keeps a symbol-level check. Recorded in build-info.json
  # either way, so an artifact built with the weaker gate says so.
  [ "$modpost_warn" = 1 ] && cmd+=("KBUILD_MODPOST_WARN=1")
  for e in ${extra[*]+"${extra[@]}"}; do [ -n "$e" ] && cmd+=("$e"); done

  echo "build: ${cmd[*]}"
  "${cmd[@]}" || return 1

  [ -f "$src/r8152.ko" ] || { echo "error: build finished without r8152.ko" >&2; return 1; }
  cp "$src/r8152.ko" "$out/"
  cp "$src/modules.order" "$out/" 2>/dev/null || true
  "$PY" - "$out" "$ID" "$kdir" "$krel" "$row" <<'PYEOF'
import json, subprocess, sys, os, hashlib
out, tid, kdir, krel, rowpath = sys.argv[1:6]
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
# The ABI key is what the payload path and the loader run on, so it goes into
# the artifact next to sha256/vermagic: RealtekUSBNIC.sh compares the key it
# computes on the box against this string before it will insmod.
abi = {}
rowj = {}
try:
    rowj = json.load(open(rowpath, encoding="utf-8"))
except Exception:
    pass
abi = rowj.get("abi") or {}
abi_key = abi.get("payloadKey")
derived = (env.get("kernelConfig") or {}).get("abiDerived")
if abi_key and derived and derived != abi_key:
    # Fatal, and it earned that. This was a warning for exactly one commit, while
    # the armv7-32k row still pointed at the 4 KB image: CI printed this line,
    # went green, and uploaded a module byte-identical to the armv7-4k build
    # (same sha256, same srcversion) under a modules/4.2.8/armv7-32k/ payload
    # path. The label comes from the matrix row and the tree comes from the
    # image, so a disagreement means the image is not this row's - which is the
    # precise silent failure the payload path exists to prevent: a 32 KB box would
    # have insmod'ed a 4 KB module and misparsed skbs, quietly.
    sys.stderr.write(
        "error: kernel tree in this image is %s but matrix row %s pins %s - that image is not "
        "this row's build-env (fix the row's image field, or bake it with build-env.yml)\n"
        % (derived, tid, abi_key))
    raise SystemExit(1)
elif abi_key and not derived:
    print("  WARNING: image metadata has no abiDerived - tree vs row ABI not cross-checked")
ci_commit = os.environ.get("SRC_COMMIT") or os.environ.get("GITHUB_SHA") or ""
def probe(cmd):
    # sh() lets FileNotFoundError escape, and a build-env image is minimal: it
    # has no git (all eight CI builds died on that when this was first written,
    # on python 3.4, 3.8 and 3.12 alike). A tool that is not installed is a
    # missing answer, not a build failure.
    try:
        return sh(cmd)
    except OSError:
        return 127, ""
commit = ci_commit
if not commit:
    commit = probe(["git", "rev-parse", "HEAD"])[1].strip()
rc = probe(["git", "diff", "--quiet"])[0]
source = {
    "commit": commit or None,
    "ref": os.environ.get("SRC_REF") or os.environ.get("GITHUB_REF_NAME") or None,
    # None means git could not be asked at all (no git in the image, or a mounted
    # tree it refuses to trust), so the commit is uncorroborated rather than
    # known-clean.
    "dirty": False if rc == 0 else (True if rc == 1 else None),
    "namedBy": "env" if ci_commit else ("git" if commit else "unknown"),
}
info = {
    "target": tid, "kernelrelease": krel,
    "abiKey": abi_key,
    "payloadPath": ("modules/%s/%s/r8152.ko" % (krel, abi_key)) if abi_key else None,
    # Which source produced this module. Without it the only way from a .ko on a
    # NAS back to a commit is srcversion, which is a hash of one translation unit
    # and moves for reasons unrelated to intent. CI's runner already carries
    # GITHUB_SHA/GITHUB_REF_NAME; a local build is asked to name itself by git.
    # A null commit means the module cannot name its source (out/ copied about,
    # or built in an image with no .git and no CI env) - and a row's
    # device-verified claim then rests on srcversion alone.
    "source": source,
    "vermagic": modinfo("vermagic"), "modversion": modinfo("version"),
    "srcversion": modinfo("srcversion"),
    "name": modinfo("name"), "filename": "r8152.ko",
    "sha256": h.hexdigest(),
    "abi": abi or None,
    # if modpost's undefined-symbol check was downgraded for this row, say so in
    # the artifact: the module then carries less build-side proof than others.
    "modpostWarn": bool((rowj.get("make") or {}).get("modpostWarn")),
    "buildEnv": env or {"note": "/opt/build-env.json missing - image built without metadata?"},
    "toolchain": sh(["uname", "-srvmo"])[1].strip(),
}
with open(os.path.join(out, "build-info.json"), "w") as fh:
    json.dump(info, fh, indent=2); fh.write("\n")
with open(os.path.join(out, "sha256sums.txt"), "w") as fh:
    fh.write("%s  r8152.ko\n" % info["sha256"])
print("  abiKey  : %s -> %s" % (abi_key or "??", info["payloadPath"] or "??"))
print("  vermagic: %s" % (info["vermagic"] or "??"))
print("  version : %s" % info["modversion"])
print("  srcversion: %s" % info["srcversion"])
src = info["source"]
print("  source    : %s via %s%s" % (src["commit"] or "unknown", src["namedBy"],
                                     " [dirty tree]" if src["dirty"] else ""))
PYEOF
  # No `set -e` here (the file runs `set -uo pipefail`), so the ABI/kernelrelease
  # cross-check above has to be collected or its exit status is swallowed by the
  # cp and echo that follow it - which is how a fatal ABI mismatch would go back
  # to being a printed line nobody acts on.
  rc=$?
  [ "$rc" -eq 0 ] || { echo "error: build-info write / ABI cross-check failed for $ID (exit $rc)" >&2; return "$rc"; }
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
  -e SRC_COMMIT -e SRC_REF \
  "$image" \
  /src/scripts/build-target.sh "$ID" --native
