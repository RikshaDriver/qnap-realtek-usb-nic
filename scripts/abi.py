#!/usr/bin/env python3
"""The module ABI key: derive it, pin it, and refuse when they disagree.

  scripts/abi.py config <path>          print the abiKey of a kernel .config
  scripts/abi.py row <target-id>        print the abiKey pinned in matrix.json
  scripts/abi.py flags <path>           print the ABI-deciding CONFIG_ values
  scripts/abi.py gate <id> <config>     exit 1 unless <config>'s abiKey == the pin

Why this exists. vermagic does not encode the page size, and neither does
`uname -r`, yet page size decides struct layouts a module compiles against:
in linux-4.2 include/linux/skbuff.h,

    #if (65536/PAGE_SIZE + 1) < 16
    #define MAX_SKB_FRAGS 16UL                    -> 32 KB pages: 16
    #else
    #define MAX_SKB_FRAGS (65536/PAGE_SIZE + 1)   ->  4 KB pages: 17

so sizeof(struct skb_shared_info) differs, and skb_shinfo() is an address
computed from it: a module built for one page size and loaded on the other
reads nr_frags/gso_size/tx_flags from the wrong offset - no error, just wrong
packets. CONFIG_HIGHMEM travels with page size on QNAP's Alpine configs and
that half fails loudly instead ("r8152: Unknown symbol page_address", r14).
QTS kernels have no CONFIG_MODVERSIONS and the GPL drops ship no
Module.symvers for linux-4.2, so nothing on the build side sees this except a
deliberate gate: this one.

The key is the string a NAS can recompute at runtime:

    <uname -m normalised>-<kernel page size in kB>     e.g. armv7-4k

and the payload path carries it: modules/<kernelrelease>/<abiKey>/r8152.ko.
On the device the same key comes from `uname -m` plus the KernelPageSize line
of /proc/self/smaps (QTS busybox has no getconf) - see
package/shared/RealtekUSBNIC.sh, which must agree with abi.py exactly.
"""
import json
import os
import re
import sys

# uname -m on a running box -> the abiKey arch token. Anything not listed keeps
# its own name so an unknown arch simply finds no payload instead of guessing.
UNAME_M = {"armv7": "armv7l", "aarch64": "aarch64", "x86_64": "x86_64"}
PAGE_SIZES = (4, 16, 32, 64)

# CONFIG_ switches that decide which symbols and layouts a module compiles
# against. Printed by `flags` and `gate` so the evidence is in the build log.
SENSITIVE = ("HIGHMEM", "ARM_LPAE", "SMP", "PREEMPT_NONE", "PREEMPT_VOLUNTARY",
             "PREEMPT", "MODVERSIONS", "MODULE_UNLOAD", "AEABI", "THUMB2_KERNEL",
             "ARM_PAGE_SIZE_4KB", "ARM_PAGE_SIZE_16KB", "ARM_PAGE_SIZE_32KB",
             "ARM_PAGE_SIZE_LARGE_SHIFT", "ARM64_4K_PAGES", "ARM64_16K_PAGES",
             "ARM64_64K_PAGES", "PAGE_OFFSET", "LOCALVERSION", "GCC_VERSION", "HZ")


def load_config(path):
    """Parse a kernel .config into {CONFIG_X: 'y'|'n'|value}. 'n' means 'is not set'."""
    cfg = {}
    with open(path, encoding="utf-8", errors="replace") as fh:
        for line in fh:
            line = line.strip()
            m = re.match(r"^(CONFIG_[A-Za-z0-9_]+)=(.*)$", line)
            if m:
                cfg[m.group(1)] = m.group(2).strip('"')
                continue
            m = re.match(r"^# (CONFIG_[A-Za-z0-9_]+) is not set$", line)
            if m:
                cfg[m.group(1)] = "n"
    return cfg


def on(cfg, key):
    """True only when the symbol is really enabled ('n'/'' mean NOT set)."""
    return cfg.get(key) not in (None, "n", "")


def arch_of(cfg):
    hits = [a for a, sym in (("aarch64", "CONFIG_ARM64"), ("armv7", "CONFIG_ARM"),
                             ("x86_64", "CONFIG_X86_64")) if on(cfg, sym)]
    if len(hits) != 1:
        raise ValueError("cannot decide arch from .config (found: %s)" % (hits or "none"))
    return hits[0]


PAGE_SYMBOLS = {
    "armv7": (("CONFIG_ARM_PAGE_SIZE_4KB", 4), ("CONFIG_ARM_PAGE_SIZE_16KB", 16),
              ("CONFIG_ARM_PAGE_SIZE_32KB", 32)),
    "aarch64": (("CONFIG_ARM64_4K_PAGES", 4), ("CONFIG_ARM64_16K_PAGES", 16),
                ("CONFIG_ARM64_64K_PAGES", 64)),
    # x86_64 has no selectable kernel page size: always 4 kB.
    "x86_64": (),
}


def page_kb_of(cfg, arch):
    """Kernel page size in kB. No symbol set means the arch default: 4 kB
    (vanilla ARM has no choice; arm64 without an explicit ARM64_*_PAGES is 4 kB)."""
    for sym, kb in PAGE_SYMBOLS[arch]:
        if on(cfg, sym):
            return kb
    return 4


def key_of_config(cfg):
    arch = arch_of(cfg)
    return "%s-%dk" % (arch, page_kb_of(cfg, arch))


def key_of_config_file(path):
    return key_of_config(load_config(path))


def flags_of(cfg):
    out = {}
    for c in SENSITIVE:
        v = cfg.get("CONFIG_" + c)
        if v is not None:
            out[c] = v
    return out


def split(abi_key):
    """'armv7-4k' -> ('armv7', 4). Raises on anything else."""
    m = re.match(r"^([a-z0-9_]+)-([0-9]+)k$", abi_key or "")
    if not m:
        raise ValueError("abiKey must look like <arch>-<kB>k, got %r" % abi_key)
    return m.group(1), int(m.group(2))


def validate(abi):
    """Check a matrix row's abi block. Returns a list of problems ([] = fine)."""
    problems = []
    if not isinstance(abi, dict):
        return ["must be an object with arch, pageSizeKb, unameM, payloadKey"]
    for k in ("arch", "pageSizeKb", "unameM", "payloadKey"):
        if k not in abi:
            problems.append("missing %s" % k)
    if problems:
        return problems
    arch, page, um, key = abi["arch"], abi["pageSizeKb"], abi["unameM"], abi["payloadKey"]
    if arch not in UNAME_M:
        problems.append("arch %r not one of %s" % (arch, ", ".join(sorted(UNAME_M))))
    if page not in PAGE_SIZES:
        problems.append("pageSizeKb %r not one of %s" % (page, ", ".join(str(p) for p in PAGE_SIZES)))
    if not isinstance(key, str) or not re.match(r"^[a-z0-9_]+-[0-9]+k$", key):
        problems.append("payloadKey %r must look like <arch>-<kB>k" % (key,))
    elif arch in UNAME_M and page in PAGE_SIZES and key != "%s-%dk" % (arch, page):
        problems.append("payloadKey %r != %s-%dk implied by arch/pageSizeKb" % (key, arch, page))
    if arch in UNAME_M and um != UNAME_M[arch]:
        problems.append("unameM %r must be %r (what uname -m prints for this arch)" % (um, UNAME_M[arch]))
    return problems


def pinned(target_id):
    """The abiKey pinned for a matrix row, validated."""
    sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
    matrix_mod = __import__("matrix")
    row = matrix_mod.find(matrix_mod.load(), target_id)
    abi = row.get("abi")
    problems = validate(abi)
    if problems:
        raise SystemExit("abi: row %s has a bad abi block: %s" % (target_id, "; ".join(problems)))
    return abi["payloadKey"], row


def main(argv):
    cmd = argv[1] if len(argv) > 1 else ""
    if cmd == "config":
        print(key_of_config_file(argv[2]))
    elif cmd == "flags":
        print(json.dumps(flags_of(load_config(argv[2])), indent=2, sort_keys=True))
    elif cmd == "row":
        print(pinned(argv[2])[0])
    elif cmd == "gate":
        tid, path = argv[2], argv[3]
        want, row = pinned(tid)
        try:
            got = key_of_config_file(path)
        except ValueError as exc:
            raise SystemExit("abi: %s: %s: %s" % (tid, path, exc))
        src = ((row.get("kernel") or {}).get("cfg") or {}).get("path")
        print("  abi     %s -> %s (matrix pin for %s)" % (os.path.basename(path), got, tid))
        print("  flags   %s" % json.dumps(flags_of(load_config(path)), sort_keys=True))
        if got != want:
            print("error: %s is %s but matrix row %s is pinned to %s" % (path, got, tid, want),
                  file=sys.stderr)
            if src:
                print("       (row %s builds from kernel config %s)" % (tid, src), file=sys.stderr)
            print("       Arch or page size disagree, and vermagic will not catch that at insmod",
                  file=sys.stderr)
            print("       time. Fix the row (kernel.cfg.path and the abi block) from a device",
                  file=sys.stderr)
            print("       capture - scripts/capture-device-profile.sh prints KernelPageSize and",
                  file=sys.stderr)
            print("       the matching /proc/config.gz flags. Do not fix it by editing the config:",
                  file=sys.stderr)
            print("       a GPL platform config is a starting point, not the device's config.",
                  file=sys.stderr)
            return 1
        print("  abiKey  %s == matrix pin %s" % (got, want))
    else:
        raise SystemExit(__doc__)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
