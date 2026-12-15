# QPKG lifecycle & design decisions

What the package does across its whole life on a NAS, and why it is shaped
this way. QDK facts cited here are verified against QDK 2.5.4 sources — see
[references/qdk-notes.md](references/qdk-notes.md).

## Decision: generic package — kernel + arch + page size is the key

QDK packages select payload by **CPU arch directory** (`arm-x41/`,
`x86_64/`, ...). But a module is bound to its **kernel** (vermagic), and arch
does not determine kernel: TS-431P on QTS 5.2 runs 4.2.8 while a TS-x64 on the
same QTS runs 5.10.60. Conversely one kernel serves many arches (6.6.32-qnap
on any QuTS-hero-h6.0.0 x86_64 model). QDK's buckets cannot express this, and
`QPKG_KERNEL_DEP` does not exist in QDK at all.

Arch is not the end of the story either, so the payload path carries three
things: **`modules/<kernelrelease>/<abiKey>/r8152.ko`**, where
`abiKey = <arch>-<kernel page size in kB>` (`armv7-4k`). QDK's bucket is arch;
`uname -r` is the kernelrelease; neither is the ABI. Inside one kernelrelease
QNAP ships more than one ABI — the QTS 5.2.3 GPL drop's 58 platform configs span
13 distinct ABIs over 6 kernelreleases, and `4.2.8` alone appears as armv7/4 KB,
armv7/32 KB, arm64/4 KB and arm64/64 KB.

So we ship **one generic (shared-only) .qpkg** containing
`modules/<kernelrelease>/<abiKey>/` for every matrix row, and the service script
picks by `uname -r` + its own ABI probe (`uname -m`, plus `KernelPageSize` from
`/proc/self/smaps` — QTS busybox has no `getconf`) at start. Today that is 9
modules over 4 kernelreleases and 5 distinct abiKeys (`armv7-4k`, `armv7-32k`,
`aarch64-4k`, `aarch64-64k`, `x86_64-4k`); `python3 scripts/matrix.py summary`
prints the current set and each row's status:

- no build for this kernel+ABI → log + stock driver stays (install still succeeds;
  better to have loaded nothing than to have loaded something wrong);
- build's `build-info.json` names a different `abiKey` than the box computes →
  refuse, warn, keep stock (the page-size half is the check nothing else can do:
  vermagic never shows page size, and from 5.10 on arm64 it does not show the
  arch either — see the vermagic note in each row);
- vermagic mismatch → refuse, warn, keep stock;
- a config-sensitive symbol the kernel does not export (`page_address` and
  friends) → refuse *before* the stock module is rmmod'ed, keep stock;
- match → back up stock `.ko` to `backup/<kernelrelease>/`, `rmmod` (unless
  busy → instruct and exit), `insmod` from the QPKG dir (`/lib/modules` is
  read-only squashfs on QTS), verify `/sys/module/r8152/srcversion` equals the
  file's srcversion.

The ABI gate exists in three places so a mistake has nowhere to hide:
`scripts/abi.py gate` runs inside `prepare-kernel-tree.sh` (the image bake fails
if the chosen `kernel_cfg` disagrees with the row's pinned `abi`), the
`abiKey`/`payloadPath` land in each `build-info.json`, and
`scripts/qpkg-build.sh` refuses a payload whose directory names and
`build-info.json` do not agree. History: release r14 failed on a real box with
`r8152: Unknown symbol page_address` because the row was keyed to a platform
config 32 KB/HIGHMEM=y while the box was 4 KB/HIGHMEM=n — a config choice vermagic
could not catch. That direction fails loudly; the opposite direction (4 KB build
on a 32 KB box) fails **silently**, which is why a guess is not acceptable here.

The same trap exists one layer down, inside the build. A kernel tree resolves an
external module's symbols against `Module.symvers`, and that a file is *present*
does not make it correct: QNAP's `linux-5.10` ships a 14,482-entry
`Module.symvers` built for **x86_64** (it has `copy_user_generic_unrolled` and no
`__arch_copy_to_user`, no `vabits_actual`, no `__stack_chk_guard`). Configure the
same tree for arm64 and modpost still reads the x86_64 list — and 5.10's modpost
makes an unresolved symbol an error where 4.2/4.14 only warn, so the first arm64
5.10 build died listing symbols the arm64 kernel does export. A plausible file
describing another architecture is the same mistake as a wrong page size, so the
row now says what the shipped file really describes (`kernel.symversArch`),
`prepare-kernel-tree.sh` moves a wrong-arch one aside instead of trusting it, and
`make.buildVmlinux` regenerates the export list from *this* config during the image
bake. What the module was actually checked against is recorded in every
`build-info.json` under `buildEnv.moduleSymvers` (entry count, build arch, whether
the shipped file had to be moved aside); `make.modpostWarn` is the only way to
downgrade the check and it is recorded as `modpostWarn` in the artifact, because an
escape hatch should admit that it weakened the proof.

A hand-dropped flat `modules/<kernelrelease>/r8152.ko` (the pre-ABI layout, and
the shape of the per-kernel zips) is still accepted — and still goes through the
build-info, vermagic and symbol checks.

Consequence: every QTS upgrade that changes the kernel just makes `start` print
"no build for kernel X" — visible, recoverable, no half-loaded state.

## Naming & versions

- `QPKG_NAME=RealtekUSBNIC` (13 B ≤ 20 B tail field), `QPKG_VER` = driver
  version only (≤ 10 B; "2.22.1" fits, "v2.22.1" wastes a byte) and
  `--build-number N` from the release tag `v<ver>-rN` →
  `RealtekUSBNIC_2.22.1-1.qpkg`.
- The per-kernel zips keep the names used by the original manual compile
  guide (`r8152_v2.22.1_QTS-5.x_linux-4.2_arm7_32.zip`) as extra release
  assets, so users of that guide find what they already know.

## Install / boot / upgrade / remove

- Install (App Center manual or running the .qpkg over ssh): QDK's qinstall
  extracts to `<volume>/.qpkg/RealtekUSBNIC`, symlinks the service script to
  `/etc/init.d/` + `rcS.d/QS101RealtekUSBNIC` (+ `rcK.d/QK899...`), registers
  in `/etc/config/qpkg.conf`, runs `pkg_post_install` → first `start` (which
  can't fail the install: `|| true`).
- Boot: rcS runs `start`; the script checks the **Enable flag itself** (QDK
  never checks it for you).
- Upgrade: re-install the newer .qpkg (over-install; no catalog entry, so App
  Center won't offer it — re-download from GitHub Releases). The running
  module stays; the new one loads on next start/reboot.
- Stop/shutdown: **keeps the driver loaded by design** — r8152 may carry the
  management network; shutdown ordering must never unlink it.
- Remove: `stop` then `remove`: unload ours (srcversion-checked), restore the
  backup over the stock `/lib/modules` path if writable (rootfs is normally
  read-only, so usually nothing was ever overwritten and `modprobe r8152`
  simply re-arms the stock one), drop our udev rule copy, done.

## Unsigned

v1 ships **unsigned**: community QPKGs cannot get a QNAP cert without the
signing service. Users must enable "Allow installation of applications without
a valid digital signature" (App Center → settings). The `install/manual install`
flow and this setting are the install contract the package declares: QTS_MINI_VERSION 4.5.0 to QTS_MAX_VERSION 6.9.9 in package/qpkg.cfg. 4.3.5 has never been tested here. If signing matters
later, `qbuild` already leaves space for a signature in its QDK area — the
change is keys + CI, not layout.

## udev rules

The vendor `50-usb-realtek-net.rules` ships in the package; `start` copies it
to `/etc/udev/rules.d/` **only if writable** and reloads udev; on read-only
rootfs the step is skipped silently. Multi-config adapters (some RTL8156
combos) need the rule to switch USB configuration; plain r8152 devices bind
without it.

## What QTS may do that we cannot prevent

- QTS upgrades rewrite `/etc/config/qpkg.conf` but keep package sections → our
  registration survives.
- Firmware upgrades replace the kernel under us → covered above (warn + stock).
- App Center "disable" only flips the Enable flag → honoured by our script.
- Volume migration moves `.qpkg` → path is always re-derived via `getcfg
  Install_Path`, never cached.
