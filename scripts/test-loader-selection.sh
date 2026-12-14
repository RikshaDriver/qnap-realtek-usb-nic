#!/usr/bin/env bash
# Payload-selection tests for the NAS-side service script - no NAS required.
#
#   scripts/test-loader-selection.sh
#
# Feeds package/shared/RealtekUSBNIC.sh a synthetic box (`uname -m`, `uname -r`,
# KernelPageSize) and a synthetic modules/ tree, then asserts:
#   - it picks modules/<kernelrelease>/<abiKey>/ for the box's own ABI,
#   - it refuses a build whose build-info.json names a different ABI,
#   - it refuses when the box's ABI has no directory, and says what it has,
#   - the pre-ABI flat layout still loads (hand-drop), and says its abi check
#     was skipped,
#   - when the page size cannot be probed it takes a lone build and refuses
#     between two,
#   - one kernelrelease with four sibling directories (arm64 64k / arm64 4k /
#     x86_64 4k / another kernel's armv7) resolves to exactly the box's own, and
#     an arm64 box never falls back to the other page size of its own kernel,
#   - and, over every refusal, that the stock module was never rmmod'ed -
#     the one rule the loader may not break: never drop a carrying network.
#
# The kernel modules are stubs; insmod/rmmod/depmod/dmesg are stubbed too, so
# this runs on any POSIX sh with awk/sed and needs no root, no NAS and no .ko.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC="$ROOT/package/shared/RealtekUSBNIC.sh"
[ -f "$SRC" ] || { echo "error: $SRC missing" >&2; exit 2; }

T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin" "$T/box"
CALLS="$T/calls"; : > "$CALLS"

# --- stubs: a NAS-shaped world in $T/bin ---------------------------------------
cat > "$T/bin/uname" <<'EOF'
#!/bin/sh
case "$1" in
  -m) printf '%s\n' "$FAKE_ARCH" ;;
  -r) printf '%s\n' "$FAKE_KREL" ;;
  *)  printf 'stub\n' ;;
esac
EOF
cat > "$T/bin/getcfg" <<'EOF'
#!/bin/sh
# getcfg <name> <key> ... - we only answer the two keys the script asks for.
case "$*" in
  *Install_Path*) printf '%s\n' "$FAKE_ROOT" ;;
  *Enable*)       printf 'TRUE\n' ;;
  *)              printf '\n' ;;
esac
EOF
for c in insmod rmmod modprobe depmod dmesg lsmod udevadm; do
  printf '#!/bin/sh\nprintf "%%s\\n" "%s $*" >> "$CALLS"\nexit 0\n' "$c" > "$T/bin/$c"
done
chmod +x "$T/bin"/*
PATH="$T/bin:$PATH"; CALLS="$CALLS"; export PATH CALLS

# The script calls /sbin/getcfg by absolute path; rewrite only that on the copy
# under test so the stub on PATH gets used. Everything else is byte-identical.
sed 's|/sbin/getcfg|getcfg|' "$SRC" > "$T/box/RealtekUSBNIC.sh"

fails=0
ok()   { printf '  ok    %s\n' "$1"; }
bad()  { printf '  FAIL  %s\n     %s\n' "$1" "$2"; fails=$((fails + 1)); }
has()  { case "$2" in *"$1"*) return 0 ;; *) return 1 ;; esac; }

# box <arch> <kernelrelease> <pagekB|none> -> exports FAKE_* and SMAPS_PROBE
box() {
  FAKE_ARCH="$1"; FAKE_KREL="$2"
  case "$3" in
    none) : > "$T/smaps" ;;
    *)  printf '00400000-00421000 rw-p 00000000 00:00 0\nSize:              132 kB\nKernelPageSize:    %s kB\nMMUPageSize:       %s kB\n' "$3" "$3" > "$T/smaps" ;;
  esac
  SMAPS_PROBE="$T/smaps"
  export FAKE_ARCH FAKE_KREL SMAPS_PROBE
}

# payload_add <kernelrelease> <abiKey> [abiKey-to-write-into-build-info]
payload_add() {
  d="$FAKE_ROOT/modules/$1/$2"
  mkdir -p "$d"
  printf 'vermagic=%s SMP mod_unload ARMv7 p2v8\nsrcversion=AAAA BBBB CCCC DDDD\n' "$1" > "$d/r8152.ko"
  printf '{\n  "target": "t",\n  "kernelrelease": "%s",\n  "abiKey": "%s",\n  "sha256": "x"\n}\n' \
    "$1" "${3:-$2}" > "$d/build-info.json"
}
payload_flat() { # <kernelrelease> - pre-ABI hand-drop layout
  d="$FAKE_ROOT/modules/$1"
  mkdir -p "$d"
  printf 'vermagic=%s SMP mod_unload ARMv7 p2v8\nsrcversion=EEEE FFFF 0000 1111\n' "$1" > "$d/r8152.ko"
}
fresh_root() { FAKE_ROOT="$T/root"; rm -rf "$FAKE_ROOT"; mkdir -p "$FAKE_ROOT"; export FAKE_ROOT; }
run() { : > "$CALLS"; sh "$T/box/RealtekUSBNIC.sh" "$@" 2>&1; }

echo "=== loader selection: $SRC ==="

# 1. two ABIs for the same kernelrelease: 4 kB box must get the 4 kB build
fresh_root; box armv7l 4.2.8 4
payload_add 4.2.8 armv7-4k
payload_add 4.2.8 armv7-32k
out="$(run status)"
if has "$FAKE_ROOT/modules/4.2.8/armv7-4k/r8152.ko: present" "$out"; then
  ok "4 kB armv7 box picks modules/4.2.8/armv7-4k/"
else
  bad "4 kB selection" "$out"
fi
has "abi:       armv7-4k (uname -m armv7l, page 4 kB)" "$out" \
  && ok "status prints the box's own abiKey" || bad "abi line" "$out"
has "abi in build: armv7-4k" "$out" \
  && ok "status cross-checks build-info.json abiKey" || bad "abi in build" "$out"

# 2. the 32 kB sibling of the same kernelrelease
box armv7l 4.2.8 32
out="$(run status)"
if has "$FAKE_ROOT/modules/4.2.8/armv7-32k/r8152.ko: present" "$out"; then
  ok "32 kB armv7 box picks modules/4.2.8/armv7-32k/"
else
  bad "32 kB selection" "$out"
fi

# 3. arm64 box, armv7-only payload: refuse and list what exists
box aarch64 4.2.8 64
out="$(run start)"
if has "no r8152 build for this box: kernel '4.2.8' abi 'aarch64-64k'" "$out" \
   && has "armv7-32k" "$out"; then
  ok "arm64 box on an armv7 payload refuses and names what it has"
else
  bad "missing-abi refusal" "$out"
fi
grep -q '^rmmod' "$CALLS" && bad "refusal touched the network" "$(cat "$CALLS")" \
  || ok "refusal happened before any rmmod"

# 4. build-info.json contradicts the directory: the silent-direction guard
fresh_root; box armv7l 4.2.8 4
payload_add 4.2.8 armv7-4k armv7-32k
out="$(run start)"
if has "built for abi 'armv7-32k' but this kernel is 'armv7-4k'" "$out"; then
  ok "build-info abiKey mismatch refuses before insmod"
else
  bad "build-info mismatch refusal" "$out"
fi
grep -Eq '^(rmmod|insmod)' "$CALLS" && bad "abi mismatch touched the network" "$(cat "$CALLS")" \
  || ok "no rmmod/insmod on an ABI mismatch"

# 5. pre-ABI flat layout still works (hand-dropped .ko)
fresh_root; box armv7l 4.2.8 4
payload_flat 4.2.8
out="$(run status)"
if has "$FAKE_ROOT/modules/4.2.8/r8152.ko: present" "$out"; then
  ok "flat modules/<kernelrelease>/ layout still selected"
else
  bad "flat layout" "$out"
fi
out="$(run start)"
has "no build-info.json beside" "$out" \
  && ok "flat layout says the abi cross-check was skipped" || bad "flat note" "$out"

# 6. page size unprovable: one build = take it, two builds = do not guess
fresh_root; box armv7l 4.2.8 none
payload_add 4.2.8 armv7-4k
out="$(run status)"
if has "$FAKE_ROOT/modules/4.2.8/armv7-4k/r8152.ko: present" "$out"; then
  ok "unknown page size + single build -> that build"
else
  bad "lone build with unknown page size" "$out"
fi
payload_add 4.2.8 armv7-32k
out="$(run status)"
if has "our build: none" "$out"; then
  ok "unknown page size + two builds -> refuses to guess"
else
  bad "ambiguous build with unknown page size" "$out"
fi

# 7. kernel not in the payload at all
fresh_root; box armv7l 5.10.60-qnap 4
payload_add 4.2.8 armv7-4k
out="$(run start)"
has "no r8152 build for this box: kernel '5.10.60-qnap' abi 'armv7-4k'" "$out" \
  && ok "unknown kernel refuses, stock driver untouched" || bad "unknown kernel" "$out"

# 8. arm64 boxes: one kernelrelease, three ABIs in the payload, no cross-picking
fresh_root; box aarch64 5.10.60-qnap 64
payload_add 5.10.60-qnap aarch64-64k
payload_add 5.10.60-qnap aarch64-4k
payload_add 5.10.60-qnap x86_64-4k
payload_add 4.2.8 armv7-4k
out="$(run status)"
if has "$FAKE_ROOT/modules/5.10.60-qnap/aarch64-64k/r8152.ko: present" "$out"; then
  ok "arm64 64 KB box picks aarch64-64k out of four sibling directories"
else
  bad "arm64 64k selection" "$out"
fi
box aarch64 5.10.60-qnap 4
out="$(run status)"
has "$FAKE_ROOT/modules/5.10.60-qnap/aarch64-4k/r8152.ko: present" "$out" \
  && ok "same kernelrelease, 4 KB page size -> the 4k directory" || bad "arm64 4k selection" "$out"
rm -rf "$FAKE_ROOT/modules/5.10.60-qnap/aarch64-4k"
out="$(run start)"
if has "no r8152 build for this box: kernel '5.10.60-qnap' abi 'aarch64-4k'" "$out" \
   && ! has "insmod" "$out"; then
  ok "arm64 4 KB box will not fall back to the 64k build of the same kernel"
else
  bad "arm64 4k missing -> must not take 64k" "$out"
fi
grep -q '^rmmod' "$CALLS" && bad "page-size refusal touched the network" "$(cat "$CALLS")" \
  || ok "no rmmod before a page-size decision"

echo "=== loader selection: $([ "$fails" -eq 0 ] && echo 'all green' || echo "$fails FAILED") ==="
[ "$fails" -eq 0 ] || exit 1
