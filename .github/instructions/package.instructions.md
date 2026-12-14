---
applyTo: "package/**,scripts/qpkg-build.sh,scripts/check-package.sh"
---

# QPKG scaffold (`package/`)

Everything here ships to a QNAP NAS. The targets are busybox `sh` on firmware
from 4.5 to 6.x - assume no bash, no modinfo, no write access to `/`.

## Contract facts (verified against QDK 2.5.4; details in docs/references/qdk-notes.md)

- `QPKG_NAME` ≤ 20 bytes and `QPKG_VER` ≤ 10 bytes (the .qpkg tail block stores
  them at bytes 61-80 / 81-90 of the last 100 bytes; `qpkg-build.sh` asserts it).
- Keys that do **not** exist in QDK 2.5.4: `QPKG_ARCH`, `QPKG_KERNEL_DEP`,
  `QPKG_DIR_TOTAL_SIZE`, `QPKG_DEPEND` — `check-package.sh` fails on them.
- Runtime variables you may rely on: `SYS_QPKG_DIR`, `CMD_*` (install side).
  `QPKG_SHARE_DIR`-era variables do not exist in QDK QTS - at service-script
  time derive everything from
  `getcfg "$NAME" Install_Path -f /etc/config/qpkg.conf`.
- Boot: qinstall symlinks the service script into `rcS.d/QS<RC_NUM><Name>`;
  **the script must honour the `Enable` flag itself** or a "disabled" app still
  starts at boot. On uninstall QTS calls `<script> stop` then `<script> remove`.
- This is a **generic package** (shared payload, no arch dirs): the same .qpkg
  installs on every architecture; the kernel is chosen at start from
  `modules/$(uname -r)/r8152.ko`. QDK arch buckets cannot express kernel
  generations - do not "fix" this by adding arch directories.

## Editing rules

- `shared/*.sh`, `package_routines`, `qpkg.cfg`: POSIX sh, LF endings, no
  bashisms (no arrays, `[[`, `local` chains, `$RANDOM`). CI checks with
  `sh -n` (dash) + `check-package.sh` pattern greps.
- Never fail an install over a kernel mismatch: warn, log to
  `$QPKG_ROOT/RealtekUSBNIC.log`, keep the stock driver. An install that
  bricks network access is worse than no driver update.
- `stop` deliberately keeps the module loaded (it may carry the management
  network). Unload + restore-the-stock happens in `remove` only.
- `pkg_post_install` calls `RealtekUSBNIC.sh start || true` — install must not
  die if the first insmod fails.
- Icons: `icons/<NAME>.gif` + `_gray.gif` (64×64) + `_80.gif` (80×80), GIF
  guaranteed; regenerate with `python scripts/make-icons.py` (Pillow).
- The QPKG is **unsigned**: users must enable "Allow installation of
  applications without a valid digital signature". Never add QNAP signing
  keys to this repo.

## Verify without a NAS

```sh
bash scripts/check-package.sh RealtekUSBNIC $(python3 -c 'import json;print(json.load(open("matrix.json"))["driver"]["version"])')
bash scripts/qpkg-build.sh 1            # docker + QDK, asserts the tail fields
sh -n package/shared/RealtekUSBNIC.sh   # and, if you have busybox locally:
busybox sh -n package/shared/RealtekUSBNIC.sh
```
