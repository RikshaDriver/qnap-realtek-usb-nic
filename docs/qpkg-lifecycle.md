# QPKG lifecycle & design decisions

What the package does across its whole life on a NAS, and why it is shaped
this way. QDK facts cited here are verified against QDK 2.5.4 sources — see
[references/qdk-notes.md](references/qdk-notes.md).

## Decision: generic package, kernel is the key

QDK packages select payload by **CPU arch directory** (`arm-x41/`,
`x86_64/`, ...). But a module is bound to its **kernel** (vermagic), and arch
does not determine kernel: TS-431P on QTS 5.2 runs 4.2.8 while a TS-x64 on the
same QTS runs 5.10.60. Conversely one kernel serves many arches (6.6.32-qnap
on any QuTS-hero-h6.0.0 x86_64 model). QDK's buckets cannot express this, and
`QPKG_KERNEL_DEP` does not exist in QDK at all.

So we ship **one generic (shared-only) .qpkg** containing
`modules/<kernelrelease>/r8152.ko` for every matrix row, and the service
script selects by `uname -r` at start:

- no build for this kernel → log + stock driver stays (install still succeeds;
  better to have loaded nothing than to have loaded something wrong);
- vermagic mismatch → refuse, warn, keep stock;
- match → back up stock `.ko` to `backup/<kernelrelease>/`, `rmmod` (unless
  busy → instruct and exit), `insmod` from the QPKG dir (`/lib/modules` is
  read-only squashfs on QTS), verify `/sys/module/r8152/srcversion` equals the
  file's srcversion.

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
flow and this setting are stable across QTS 4.3.5→6.x. If signing matters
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
