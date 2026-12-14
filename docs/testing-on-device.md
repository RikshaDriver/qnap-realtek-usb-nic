# Testing a build on a real NAS

Status ladder in `matrix.json`: a row only leaves `built-only` with evidence
recorded in its `deviceEvidence`. This is the evidence pipeline.

## 1. Capture the device profile

Copy `scripts/capture-device-profile.sh` to the NAS and run it:

```sh
scp scripts/capture-device-profile.sh admin@nas:/tmp/
ssh admin@nas 'sh /tmp/capture-device-profile.sh' > capture-$(date +%F).txt
```

Minimal one-liner if you just want the essentials (busybox-safe, works on the
TS-431P):

```sh
uname -r; cat /proc/version; \
find /lib/modules/$(uname -r) -name 'r8152.ko*' -exec strings {} \; | grep -E '^(vermagic|srcversion|version)='
```

Feed back into the matrix: `vermagic` (pin it — the gate goes strict), the gcc
string from `/proc/version` (confirms/overrules the row's toolchain),
`/etc/platform.conf` + platform strings (arch bucket sanity), and
`/proc/config.gz` if present (QTS ≤5.x: real config replaces any provisional
`configTweaks`; QTS 6 has none).

## 1b. `Unknown symbol` at insmod: config mismatch, not a source bug

```
[  611.185537] r8152: Unknown symbol page_address (err 0)
```

`err 0` means "this kernel has no such export" (a CRC/version problem prints a
negative err, and a wrong arch/vermagic fails earlier with `-ENOEXEC`, so the
module would never reach symbol resolution at all). The build and the device
agree on `uname -r` and on vermagic - they disagree on the **kernel config**,
which is invisible to both gates we normally have: QTS kernels are built without
`CONFIG_MODVERSIONS`, and the linux-4.2 GPL drop ships no `Module.symvers`.

`page_address` is the textbook case: `CONFIG_HIGHMEM=y` → function exported from
`mm/highmem.c`; `CONFIG_HIGHMEM=n` → macro (`include/linux/mm.h` →
`lowmem_page_address`). Two kernels with identical vermagic, one with the symbol
and one without it. `r8152.c` (`rx_agg->buffer = page_address(rx_agg->page)`)
and `compatibility.h` (`skb_frag_address` compat) both call it.

Confirm it on the device (busybox-safe, ~2 min):

```sh
uname -r; grep MemTotal /proc/meminfo
grep -w page_address /proc/kallsyms || echo "absent: this kernel is CONFIG_HIGHMEM=n"
grep -E '^CONFIG_(HIGHMEM|ARM_LPAE|MODVERSIONS)' <(zcat /proc/config.gz 2>/dev/null) || echo "no /proc/config.gz"
# the strongest proof: QNAP's own module for this kernel - does it link page_address?
for f in $(find /lib/modules/$(uname -r) -name 'r8152.ko*'); do
  echo "$f"; strings "$f" | grep -cx page_address
done
```

Fix it in the matrix row, not in the driver: `kernel.configTweaks`
(`["-d CONFIG_HIGHMEM"]`), which `scripts/prepare-kernel-tree.sh` applies to
the GPL config before `olddefconfig` - then `out/<id>/build-info.json`
(`buildEnv.kernelConfig`) records which way the tree went. Do **not** patch
`page_address` out of `driver/`: a `#ifdef CONFIG_HIGHMEM` shim keys off *our*
build config, so it cannot fix a mismatch, and an unconditional
`page_to_virt()` would be wrong on a HIGHMEM kernel that legitimately lacks the
export. `package/shared/RealtekUSBNIC.sh` pre-flights these symbols against
`/proc/kallsyms` so a mismatch is a log line instead of a `rmmod` of the driver
carrying the network.

Two things this case taught about the armv7 4.2.8 line, both recorded in the
row:

- `uname -r` is not the ABI. The same 4.2.8 exists as 4KB-page/HIGHMEM=n
  (`kernel_cfg/TS-X41`, `QB-103`) and 32KB-page/HIGHMEM=y (`TS-X31X`,
  `TS-X31P2`, `TS-X35`, `TS-531P`) - all of them `CONFIG_ARCH_ALPINE=y`, so
  the SoC does not decide it either. Pick the config from the ABI block of
  `scripts/capture-device-profile.sh` (page size, memory zones, and whether
  the stock module for that kernel references `page_address`), then confirm
  against the device's own `/proc/config.gz` **flag by flag** - QTS trims
  IKCONFIG, so a raw diff of the files is noise (130+ lines either way).
  And do not read the SKU: `MODEL` in `/etc/model.conf` (TS-431P, the retail
  name) is not a `kernel_cfg` name, the internal model code in
  `uLinux.conf` (TS-X41) is the one that matches those directories, and the
  QDK platform id in `/etc/platform.conf` (ARM_AL) is a third thing again.
  A 32KB build on a 4KB kernel fails loudly here; the reverse loads and runs
  with the wrong page size, which is the dangerous direction.
- `srcversion` cannot tell two builds apart (it hashes the source, not the
  config), and neither can `vermagic`. The sha256 in `build-info.json` is the
  only thing that identifies an artifact.

### How to class a box: page size first

QNAP does not publish page size anywhere in the specs - they only answered it
for one model in a FAQ dated 2026-12-07 ([What Is the Kernel Page Size of the
TS-932PX (aarch64) on QTS 5.2.11?](https://www.qnap.com/en/how-to/faq/article/what-is-the-kernel-page-size-of-the-ts-932px-aarch64-on-qts-5-2-11),
which states 64 KB and says "the hardware specification pages do not list this
value"). Read out of the GPL configs themselves, page size splits *inside* one
kernel+arch:

| GPL config generation | 4 KB | 16 KB | 32 KB | 64 KB |
| --- | --- | --- | --- | --- |
| `linux-4.2-arm.config` | `TS-X41`, `QB-103` | | `TS-X31X`, `TS-X31P2`, `TS-X35`, `TS-531P` | |
| `linux-4.2-arm64.config` | `TS-X28A`, `TS-XA28A` | | | `TS-X32`, `TS-X35A` |
| `linux-5.10-arm64.config` | `TS-X16`, `TS-X33`, `TS-X42` | | | `TS-X35EU` |
| `linux-4.14-arm64.config` | | | | `TR-XX` |
| `linux-5.10-x86_64.config` (41 platforms) | all (x86 has no choice) | | | |

`TS-X32` is the TS-932PX the FAQ is about: `CONFIG_ARM64_64K_PAGES=y`, matching
QNAP's answer independently. So `uname -r` `4.2.8` alone covers at least four
ABIs - armv7/4KB, armv7/32KB, arm64/64KB and x86_64/4KB - and only the arch
part of that fails loudly (`Exec format error`); page size does not.

Ask the box, do not guess. QTS busybox has no `getconf` and no `od`, but
QNAP's own documented probe works (verified on a 4KB TS-431P):

```sh
awk '/^KernelPageSize:/{print; exit}' /proc/self/smaps   # -> KernelPageSize: 4 kB
zcat /proc/config.gz | grep -E '^CONFIG_(ARM|ARM64)_(PAGE_SIZE|64K|16K|4K)'
awk '/MemTotal/{mt=$2} /present/{p+=$2} END{printf "%.0f bytes/page\n", mt*1024/p}' /proc/meminfo /proc/zoneinfo
grep -cw page_address /proc/kallsyms                     # 0 => HIGHMEM=n (arm only)
```

Compare the page-size symbol (`CONFIG_ARM64_64K_PAGES` /
`CONFIG_ARM_PAGE_SIZE_32KB`), not `CONFIG_ARM64_PAGE_SHIFT`: some saved 5.10
arm64 configs carry `PAGE_SHIFT=12` next to `ARM64_64K_PAGES=y`, so the shift
line can be stale in a checked-in `.config`.

## 2. Test the module drop-in (fastest loop)

From a release zip (or `out/<id>/`), for a kernel where nothing is loaded yet:

```sh
uname -r                     # must equal the module's directory/kernelrelease
awk '/^KernelPageSize:/{print $2; exit}' /proc/self/smaps
                             # must equal the page size in the zip's abiKey
strings r8152.ko | grep '^vermagic='   # must start with uname -r
insmod r8152.ko
cat /sys/module/r8152/srcversion && strings r8152.ko | grep '^srcversion='  # must match
lsusb; ip link                # NIC appears (unplug/replug if already plugged in)
rmmod r8152                   # clean exit proves it is ours + unloaded
```

`vermagic` matching proves arch and kernel, **not** page size — so the second
line is not decoration. Each release zip carries the `abiKey` (arch + kB) it was
built for in `README-install.txt` and `build-info.json`; a hand-load on a box
with a different page size succeeds and then corrupts packets, which no log line
will show. QTS busybox has no `getconf` (measured), hence `/proc/self/smaps`.

If the stock r8152 is loaded and carrying traffic, unplug the Realtek NIC
first — `rmmod` refuses a busy module, and forcing it drops the network.

## 3. Test the QPKG

App Center → *Install Manual* → upload `RealtekUSBNIC_*.qpkg`. If blocked,
enable **"Allow installation of applications without a valid digital
signature"** (App Center settings) first — we ship unsigned.

```sh
/share/CACHEDEV1_DATA/.qpkg/RealtekUSBNIC/RealtekUSBNIC.sh status
tail -20 /share/CACHEDEV1_DATA/.qpkg/RealtekUSBNIC/RealtekUSBNIC.log
cat /sys/module/r8152/srcversion    # must equal the shipped module's srcversion
reboot; ssh nas 'cat /sys/module/r8152/srcversion'   # boot persistence (rcS link)
```

Edge cases worth testing deliberately:

- **unsupported kernel** (delete/rename `modules/<uname -r>` or install on a
  foreign model): install must succeed, log must say why nothing loaded,
  stock driver must still be there.
- **disable in App Center → reboot**: service script must NOT load (Enable
  gate). Re-enable → loads at next boot.
- **uninstall**: r8152 unloaded (if ours), stock module restored/loaded,
  `/etc/udev/rules.d/50-usb-realtek-net.rules` gone if it was written.

## 4. Record the evidence

Open a PR that (a) pins `vermagic`, (b) appends to the row's
`deviceEvidence[]` (`captured`, `device`, `uname`, `procVersion`,
`matches`/`notes`), (c) raises `status` one rung. Paste the capture output in
the PR body. `python3 scripts/matrix.py check` + CI must stay green — the
vermagic gate now *enforces* what you pinned.
