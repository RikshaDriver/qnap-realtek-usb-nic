#!/usr/bin/env bash
# Configure + modules_prepare a fetched kernel tree for one matrix target,
# then gate that `make kernelrelease` matches matrix.json.
#
#   scripts/prepare-kernel-tree.sh <target-id> [kdir] [config] [jsonout]
#     defaults: kdir=/opt/kernel  config=/opt/kernel.config  jsonout=/opt/build-env.json
#
# Handles both QTS trees (.config shipped in kernel_cfg) and the kernel.org
# provisional row (defconfig + matrix kernel.configTweaks via scripts/config).
# Single implementation shared by docker/build-env images and manual builds
# (docs/manual-build.md) - humans and CI prepare the tree identically.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT" || exit 2
ID="${1:-}"; KDIR="${2:-/opt/kernel}"; CONF="${3:-/opt/kernel.config}"; JOUT="${4:-/opt/build-env.json}"
[ -n "$ID" ] || { echo "usage: $(basename "$0") <target-id> [kdir] [config] [jsonout]" >&2; exit 2; }

PY=""
for cand in python3 python; do
  command -v "$cand" >/dev/null 2>&1 && "$cand" -c 'pass' >/dev/null 2>&1 && { PY="$cand"; break; }
done
[ -n "$PY" ] || { echo "error: python3 required" >&2; exit 2; }
[ -d "$KDIR" ] || { echo "error: kernel tree $KDIR missing - run scripts/fetch-target-artifacts.sh first" >&2; exit 2; }

row="$(mktemp)"; trap 'rm -f "$row"' EXIT
"$PY" "$(cd "$(dirname "$0")" && pwd)/matrix.py" row "$ID" > "$row" || exit 2

arch="$("$PY" -c 'import json,sys;print(json.load(open(sys.argv[1]))["make"]["arch"] or "")' "$row")"
xcc="$("$PY" -c 'import json,sys;v=json.load(open(sys.argv[1]))["make"].get("crossCompile");print(v or "")' "$row")"
want="$("$PY" -c 'import json,sys;print(json.load(open(sys.argv[1]))["kernelrelease"])' "$row")"
MAKE_X=()
if [ -n "$xcc" ]; then
  # cross gcc: PATH (apt-installed, e.g. jessie gcc-arm-linux-gnueabihf)
  # or unpacked at /opt/toolchain by the image build
  if ! command -v "${xcc}gcc" >/dev/null 2>&1 && [ -x "/opt/toolchain/bin/${xcc}gcc" ]; then
    xcc="/opt/toolchain/bin/${xcc}"
  fi
  command -v "${xcc}gcc" >/dev/null 2>&1 || { echo "error: cross compiler ${xcc}gcc not found" >&2; exit 1; }
  MAKE_X+=("CROSS_COMPILE=$xcc")
fi
[ -n "$arch" ] && MAKE_X+=("ARCH=$arch")

echo "=== prepare-kernel-tree: $ID ($KDIR -> $want) ==="
if [ -f "$CONF" ] && grep -q '^defconfig:' "$CONF"; then
  target="$(cut -d: -f2 "$CONF")"
  echo "  config  make $target"
  make -C "$KDIR" "${MAKE_X[@]}" "$target"
  # matrix-listed tweaks (each line = args for scripts/config). scripts/config
  # edits .config in its CWD, so run it from inside the kernel tree.
  while read -r tweak; do
    [ -n "$tweak" ] || continue
    echo "  tweak   (cd $KDIR && scripts/config $tweak)"
    # shellcheck disable=SC2086
    ( cd "$KDIR" && ./scripts/config $tweak )
  done < <("$PY" -c 'import json,sys;print("\n".join(json.load(open(sys.argv[1]))["kernel"].get("configTweaks",[])))' "$row")
else
  echo "  config  cp $CONF .config"
  [ -f "$CONF" ] || { echo "error: $CONF missing" >&2; exit 1; }
  cp "$CONF" "$KDIR/.config"
fi

# QNAP's h6.0.0 tree ships drivers/qnap/Kconfig with
# `source "$(QND_PATH)/Kconfig"`. QND_PATH is an environment variable only
# QNAP's own build host exports (the QND source tree is not in the GPL drop),
# so kconfig expands it to "" and olddefconfig dies on can't open "/Kconfig".
# Neutralise the line in the prepared tree: olddefconfig then drops the
# CONFIG_QND_* entries, which only gate QNAP's built-in drivers - vermagic,
# Module.symvers and external-module building are untouched.
if grep -q 'source "\$(QND_PATH)/Kconfig"' "$KDIR/drivers/qnap/Kconfig" 2>/dev/null; then
  echo "  fixup   drivers/qnap/Kconfig: drop unresolvable \$(QND_PATH) source"
  sed -i 's|^source "\$(QND_PATH)/Kconfig"$|# source "$(QND_PATH)/Kconfig" (QND tree not in GPL drop)|' "$KDIR/drivers/qnap/Kconfig"
fi

echo "  olddefconfig"
make -C "$KDIR" "${MAKE_X[@]}" olddefconfig
echo "  modules_prepare -j$(nproc)"
make -C "$KDIR" "${MAKE_X[@]}" -j"$(nproc)" modules_prepare

krel="$(make -s -C "$KDIR" "${MAKE_X[@]}" kernelrelease)"
echo "  kernelrelease: $krel (matrix wants: $want)"
[ "$krel" = "$want" ] || { echo "error: kernelrelease mismatch - do not proceed" >&2; exit 1; }

# Module.symvers: QNAP's GPL trees ship one; a kernel.org tree does not, and
# without it modpost flags every kernel symbol as undefined when building an
# external module. matrix make.buildVmlinux=true bakes a one-time vmlinux
# build into the image (~10-15 min) to generate the real export list.
if [ ! -s "$KDIR/Module.symvers" ] && [ "$("$PY" -c 'import json,sys;print(1 if json.load(open(sys.argv[1]))["make"].get("buildVmlinux") else 0)' "$row")" = 1 ]; then
  echo "  vmlinux  building to generate Module.symvers (one-time image cost)"
  make -C "$KDIR" "${MAKE_X[@]}" -j"$(nproc)" vmlinux
  echo "  Module.symvers: $(wc -l < "$KDIR/Module.symvers" 2>/dev/null || echo 0) entries"
fi

# symvers gate: a prepared tree must export symbol versions
# when the kernel has MODVERSIONS; rows without it (5.10.60-qnap) are exempt.
modv="$(sed -n 's/^CONFIG_MODVERSIONS=//p' "$KDIR/.config" || true)"
if [ "$modv" = "y" ]; then
  if [ -s "$KDIR/Module.symvers" ]; then
    echo "  Module.symvers: $(wc -l < "$KDIR/Module.symvers") entries"
  else
    echo "error: MODVERSIONS=y but Module.symvers missing/empty" >&2; exit 1
  fi
else
  echo "  MODVERSIONS off on this kernel - symvers not enforced"
fi

"$PY" - "$ID" "$KDIR" "$krel" "$JOUT" <<'PYEOF'
import json, subprocess, sys, os
tid, kdir, krel, jout = sys.argv[1:5]
def sh(cmd):
    # py3.4-safe (jessie): check_output exists since 3.1, capture_output/text
    # are 3.7+, so run Popen with explicit PIPE + universal_newlines.
    p = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                         universal_newlines=True)
    out = p.communicate()[0]
    return p.returncode, (out or "")
fetched = {}
for cand in (os.path.join(os.path.dirname(kdir.rstrip("/")), "fetched.json"), "/opt/fetched.json"):
    if os.path.exists(cand):
        fetched = json.load(open(cand, encoding="utf-8")); break
def first_version(path):
    rc, out = sh([path, "--version"])
    lines = out.splitlines()
    return lines[0] if rc == 0 and lines else None
row = next(r for r in json.load(open("matrix.json", encoding="utf-8"))["targets"] if r["id"] == tid)
cc = row["make"].get("crossCompile")
ccpath = None
if cc:
    cands = [cc + "gcc",
             os.path.join(kdir, "..", "toolchain", "bin", cc + "gcc"),
             "/opt/toolchain/bin/%sgcc" % cc]
    for cand in cands:
        if os.path.sep in cand:
            if os.path.exists(cand):
                ccpath = cand; break
        elif sh(["which", cand])[0] == 0:
            ccpath = cand; break
env = {"target": tid, "kernelrelease": krel, "fetched": fetched,
       "compiler": first_version(ccpath) if ccpath else first_version("gcc"),
       "host": sh(["uname", "-srvmo"])[1].strip()}
os.makedirs(os.path.dirname(jout) or ".", exist_ok=True)
with open(jout, "w", encoding="utf-8") as fh:
    json.dump(env, fh, indent=2); fh.write("\n")
print("  wrote   %s" % jout)
PYEOF
echo "=== prepared: $ID ==="
