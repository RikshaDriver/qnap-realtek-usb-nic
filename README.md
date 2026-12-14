# Realtek USB NIC driver (r8152) for QNAP NAS

Per-kernel builds of the latest Realtek `r8152` USB Ethernet driver
(RTL8152/RTL8153/RTL8154/RTL8156/RTL8157/RTL8159), packaged as a QNAP QPKG and released on
every driver update — fully automated, provenance-first.

**Install:** download the `.qpkg` from [Releases](../../releases), App Center →
*Install Manual*. Unsigned — enable *"Allow installation of applications
without a valid digital signature"* in App Center settings first.

## Supported kernels

One generic package: it selects `modules/$(uname -r)/r8152.ko` at load time and
refuses (with a logged warning, keeping the stock driver) on anything it wasn't
built for. The build key is the **kernel**, not the QTS version — one kernel
serves a whole firmware range.

| Kernel | Covers (firmware range) | Status |
| --- | --- | --- |
| `4.2.8` (Alpine/Intel 32-bit arm) | TS-x31P / TS-x31P2 family, TS-251, … on QTS 4.5–5.2 | toolchain-verified¹ |
| `5.10.60-qnap` | TS-x64 / TS-x64U / TS-x73U / TS-x78U on QTS 5.x | built-only¹ |
| `6.6.32-qnap` | QuTS hero h6.0.0 x86_64 | built-only¹ |

¹ See the row's `status` + `deviceEvidence` in [`matrix.json`](matrix.json) —
`built-only` = compiles + passes gates, never loaded on a NAS yet;
`verified-on-device` = tested on real hardware. Check before trusting.

Old **x86_64** models that still run 4.2.8 under QTS 5.x are not yet a matrix
row — the installer tells you your kernel is unsupported rather than loading a
wrong module.

## Why this repo exists

- `uname -r` on a NAS ≠ what the vendor website offers: QNAP ships patched
  kernels and *read-only* `/lib/modules`, so you need per-kernel modules
  loaded from a QPKG — the shape of this package.
- Realtek/wget's upstream driver doesn't build on the old 4.2.8 QNAP kernel
  (`strscpy` doesn't exist < 4.3) and drops community device entries each drop.
  Those fixes live in a [registry](driver/local-fixes/fixes.json) that CI
  re-verifies on every import — fixes cannot silently die anymore.
- New driver versions appear on <https://github.com/wget/realtek-r8152-linux>
  (and Realtek's site); a daily workflow opens a sync issue, the Copilot agent
  runs the import + fix replay + matrix bump, CI gates it, a tag publishes it.

## Releases contain

| File | What |
| --- | --- |
| `RealtekUSBNIC_<ver>-<N>.qpkg` | the package (all kernels inside; picks at boot) |
| `r8152_v<ver>_<kernel-label>.zip` | one kernel's `r8152.ko` alone, for loading by hand (`insmod`) instead of installing the QPKG — filename keeps the layout of the manual compile guide this repo automates (see Credits) |
| `build-info.txt` / `out/…/build-info.json` | kernel archive sha256, toolchain string, vermagic — full provenance per module |
| `SHA256SUMS.txt` | for the paranoid |

## Manual build in three commands

```sh
docker build -f docker/build-env/Dockerfile.armv7-4.2.8-alpine -t be:arm7 .
./scripts/build-target.sh armv7-4.2.8-alpine --image be:arm7
./scripts/verify-artifacts.sh armv7-4.2.8-alpine
```

Everything real is in [`docs/manual-build.md`](docs/manual-build.md); package
lifecycle (what happens on install/boot/upgrade/uninstall and why) is in
[`docs/qpkg-lifecycle.md`](docs/qpkg-lifecycle.md); testing on hardware:
[`docs/testing-on-device.md`](docs/testing-on-device.md); the automation loop:
[`docs/upstream-sync.md`](docs/upstream-sync.md).

## Repository layout

```
driver/                  vendor drop + local-fixes/ (registry + patches)  [fix root]
matrix.json              THE build contract: kernels, pins, vermagics, statuses
scripts/                 import/replay/build/verify/package tooling (bash)
docker/build-env/        per-target build images (QNAP GPL kernel prepared + toolchain)
package/                 QPKG scaffold (busybox-safe service script, QDK layout)
.github/                 CI + release + watch workflows, Copilot agent & skills
docs/                    guides + references/qdk-notes.md (verified QDK 2.5.4 facts)
```

Agent entry point: [`AGENTS.md`](AGENTS.md).

## Credits

- Realtek — vendor driver; [wget/realtek-r8152-linux](https://github.com/wget/realtek-r8152-linux) — maintained drops (our upstream)
- [QNAP GPL releases](https://sourceforge.net/projects/qosgpl/) — kernel sources that make vermagic-matched modules possible
- [hooyao/qnap-rtl8159-driver](https://github.com/hooyao/qnap-rtl8159-driver) — proof of the QPKG module pattern on QNAP
- [QDK](https://github.com/qnap-dev/QDK) — packaging tooling (used via the official container)
- this repo's predecessor: the [manual compile recipe (GitHub gist)](https://gist.github.com/RikshaDriver/0388ba3f38f89eb975ebb0b915860ec2) — how these modules were built by hand before this repo automated it

Driver code GPL-2.0 (as upstream); repo tooling and packaging GPL-2.0
([LICENSE](LICENSE)). The QPKG is not affiliated with or endorsed by QNAP or
Realtek.
