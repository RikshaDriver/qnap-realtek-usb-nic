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
else
  echo "  config  cp $CONF .config"
  [ -f "$CONF" ] || { echo "error: $CONF missing" >&2; exit 1; }
  cp "$CONF" "$KDIR/.config"
fi

# matrix-listed tweaks (each line = args for scripts/config). They apply to
# BOTH config sources: a GPL model config is a starting point, not the device's
# config - a device capture can prove it wrong on a CONFIG_ that decides which
# symbols exist at all. CONFIG_HIGHMEM is the case that bit us: with =y
# page_address() is an exported function (mm/highmem.c, HASHED_PAGE_VIRTUAL),
# with =n it is a macro (include/linux/mm.h -> lowmem_page_address), so a
# module built against a =y tree will not load on a =n kernel and vermagic
# cannot catch it. scripts/config edits .config in its CWD, so run it from
# inside the kernel tree.
while read -r tweak; do
  [ -n "$tweak" ] || continue
  echo "  tweak   (cd $KDIR && scripts/config $tweak)"
  # shellcheck disable=SC2086
  ( cd "$KDIR" && ./scripts/config $tweak )
done < <("$PY" -c 'import json,sys;print("\n".join(json.load(open(sys.argv[1]))["kernel"].get("configTweaks",[])))' "$row")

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
# What this tree will and will not export, recorded for the artefact metadata:
# these are the CONFIG_ values that change which symbols exist at all, so a
# mismatch with the device is an insmod failure vermagic never sees.
for c in HIGHMEM ARM_LPAE SMP PREEMPT MODVERSIONS MODULE_UNLOAD; do
  if grep -q "^CONFIG_$c=y" "$KDIR/.config"; then
    echo "  cfgflag CONFIG_$c=y"
  elif grep -q "^# CONFIG_$c is not set" "$KDIR/.config"; then
    echo "  cfgflag CONFIG_$c is not set"
  fi
done

# ABI gate, before the expensive modules_prepare: the row's abi block pins arch
# + kernel page size, i.e. exactly what vermagic does not encode. The kernel_cfg
# a GPL drop ships for a platform is a starting point, not the device's config
# (picking kernel_cfg/TS-X31X for a 4KB TS-X41 box is what produced r14's
# 'Unknown symbol page_address'), and a wrong page size would not even fail - it
# loads and misparses skbs. Failing the image bake is the whole point: the
# artifact that could carry a silent ABI mismatch never gets built.
"$PY" "$(cd "$(dirname "$0")" && pwd)/abi.py" gate "$ID" "$KDIR/.config" \
  || { echo "error: prepared config disagrees with matrix row $ID - do not proceed" >&2; exit 1; }
echo "  modules_prepare -j$(nproc)"
make -C "$KDIR" "${MAKE_X[@]}" -j"$(nproc)" modules_prepare

krel="$(make -s -C "$KDIR" "${MAKE_X[@]}" kernelrelease)"
echo "  kernelrelease: $krel (matrix wants: $want)"
[ "$krel" = "$want" ] || { echo "error: kernelrelease mismatch - do not proceed" >&2; exit 1; }

# Module.symvers: two different problems look identical here.
#   - the tree ships none at all (linux-4.2, linux-4.14, kernel.org trees): modpost
#     flags every kernel symbol as undefined, but on those old kernels it only
#     *warns*, so the build still produces a loadable module;
#   - the tree ships one for a DIFFERENT ARCH: QNAP's linux-5.10 ships a 14482-line
#     Module.symvers built for x86_64 (it has copy_user_generic_unrolled and no
#     __arch_copy_to_user, no vabits_actual, no __stack_chk_guard). Configure that
#     tree for arm64 and modpost still reads the x86_64 list - and 5.10's modpost
#     errors instead of warning, so the arm64 build dies on symbols the arm64
#     kernel does export. A plausible file describing another architecture is the
#     same class of trap as a wrong kernel page size, so the row says what the
#     shipped file really is (kernel.symversArch) and it gets moved aside here
#     rather than trusted.
# matrix make.buildVmlinux=true then bakes a one-time vmlinux build into the image
# (~10-20 min) to generate the export list for THIS config and arch.
symvers_arch="$("$PY" -c 'import json,sys;print(json.load(open(sys.argv[1]))["kernel"].get("symversArch") or "")' "$row")"
if [ -n "$symvers_arch" ] && [ -s "$KDIR/Module.symvers" ] && [ "$symvers_arch" != "$arch" ]; then
  mv "$KDIR/Module.symvers" "$KDIR/Module.symvers.$symvers_arch"
  echo "  symvers shipped Module.symvers describes ARCH=$symvers_arch, not $arch - not trusted"
  echo "          moved to Module.symvers.$symvers_arch ($(wc -l < "$KDIR/Module.symvers.$symvers_arch") entries)"
fi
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
# Which symbols this tree can export is decided by these; recorded so
# out/<id>/build-info.json (and the release build-info.txt) carry the proof of
# what the module was linked against. See matrix.json armv7 configNote.
SENSITIVE = ("HIGHMEM", "ARM_LPAE", "SMP", "PREEMPT", "MODVERSIONS", "MODULE_UNLOAD")
cfg = {}
try:
    for line in open(os.path.join(kdir, ".config"), encoding="utf-8", errors="replace"):
        line = line.strip()
        for c in SENSITIVE:
            if line == "CONFIG_%s=y" % c:
                cfg[c] = "y"
            elif line == "# CONFIG_%s is not set" % c:
                cfg[c] = "n"
except Exception:
    pass
def _sibling(name):
    # Import scripts/<name>.py (cwd is the repo root for this script).
    # py3.4-safe (jessie): importlib.util.module_from_spec is 3.5+, so put the
    # directory on sys.path and use import_module, which exists in 3.4.
    import importlib
    d = os.path.join(os.getcwd(), "scripts")
    if d not in sys.path:
        sys.path.insert(0, d)
    return importlib.import_module(name)

# The same ABI key the QPKG loader computes on the box, derived here from the
# config we just prepared. The gate above already proved it equals the row's
# pin; recording it means out/<id>/build-info.json (and dist/build-info.txt)
# prove which ABI the module is instead of implying it from a directory name.
abi_derived, abi_flags = None, {}
try:
    _abi = _sibling("abi")
    _cfg = _abi.load_config(os.path.join(kdir, ".config"))
    abi_derived = _abi.key_of_config(_cfg)
    abi_flags = _abi.flags_of(_cfg)
except Exception as exc:
    print("  abi     not recorded (%s)" % exc)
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
       "host": sh(["uname", "-srvmo"])[1].strip(),
       # What the module gets symbol-checked against. `entries` is the export list
       # of the prepared tree as it now stands; `shippedForArch`/`shippedMovedAside`
       # say whether QNAP's own Module.symvers described this arch or another one
       # (linux-5.10 ships the x86_64 one; see matrix kernel.symversNote). With
       # MODVERSIONS off this is a name-level check only, which is exactly why the
       # abiKey and the insmod gate exist alongside it.
       "moduleSymvers": {
           "entries": (sum(1 for _ in open(os.path.join(kdir, "Module.symvers"),
                                           encoding="utf-8", errors="replace"))
                       if os.path.exists(os.path.join(kdir, "Module.symvers")) else 0),
           "buildArch": row["make"].get("arch"),
           "shippedForArch": row["kernel"].get("symversArch"),
           "shippedMovedAside": bool(row["kernel"].get("symversArch")
                                     and row["kernel"].get("symversArch") != row["make"].get("arch")
                                     and os.path.exists(os.path.join(
                                         kdir, "Module.symvers." + row["kernel"]["symversArch"]))),
           "modversions": cfg.get("MODVERSIONS") == "y"},
       "kernelConfig": {"source": (row["kernel"].get("cfg") or {}).get("path"),
                        "tweaks": row["kernel"].get("configTweaks", []),
                        "flags": cfg, "abi": row.get("abi"),
                        "abiDerived": abi_derived, "abiFlags": abi_flags}}
os.makedirs(os.path.dirname(jout) or ".", exist_ok=True)
with open(jout, "w", encoding="utf-8") as fh:
    json.dump(env, fh, indent=2); fh.write("\n")
print("  wrote   %s" % jout)
PYEOF
echo "=== prepared: $ID ==="
