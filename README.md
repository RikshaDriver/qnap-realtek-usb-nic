# Realtek USB NIC driver (r8152) for QNAP NAS

Per-kernel builds of the latest Realtek `r8152` USB Ethernet driver
(RTL8152/RTL8153/RTL8154/RTL8156/RTL8157/RTL8159), packaged as a QNAP QPKG and released on
every driver update — fully automated, provenance-first.

**Install:** download the `.qpkg` from [Releases](../../releases), App Center →
*Install Manual*. Unsigned — enable *"Allow installation of applications
without a valid digital signature"* in App Center settings first.

## Supported kernels

One generic package: at load time it selects
`modules/$(uname -r)/<abi>/r8152.ko`, where `<abi>` is the box's arch plus its
**kernel page size** (`armv7-4k`, `armv7-32k`, `aarch64-64k`, `x86_64-4k`), and refuses —
logged warning, stock driver kept — on anything it was not built for. Two keys,
because one is not enough:

- **Kernel** (`uname -r`): one kernel serves a whole firmware range, so QTS
  versions are ranges in [`matrix.json`](matrix.json), not rows.
- **ABI** (arch + kernel page size): `4.2.8` ships as armv7/4 KB *and*
  armv7/32 KB, and as arm64/4 KB *and* arm64/64 KB. vermagic names the arch on
  those old kernels (`ARMv7 p2v8` / `aarch64`) but never the page size, and
  arch/arm64 dropped even the arch token by 5.10 — a `5.10.60-qnap` arm64 module
  and an x86_64 one share a vermagic string exactly. Page size decides
  `MAX_SKB_FRAGS` and therefore `skb_shared_info`'s size, so the wrong one loads
  **silently** and misparses packets; the payload path states both halves
  instead of leaving either one implied.

| Kernel | ABI | Covers | Status |
| --- | --- | --- | --- |
| `4.2.8` | `armv7-4k` | Alpine armv7 with 4 KB pages — TS-431P (the verified box); same ABI: platform configs QB-103, TS-X41 | verified-on-device¹ |
| `4.2.8` | `armv7-32k` | Alpine armv7 with 32 KB pages and `HIGHMEM=y` — platform configs TS-X31X, TS-X31P2, TS-X35, TS-531P (the TS-431P2 / TS-231P2 class); built, no box in the lab | built-only¹ |
| `4.2.8` | `aarch64-4k` | arm64 on 4 KB pages — platform configs TS-X28A, TS-XA28A | built-only¹ |
| `4.2.8` | `aarch64-64k` | arm64 on 64 KB pages — TS-X32 (Alpine AL324 class; QNAP documents the TS-932PX as running with 64 KB pages and it is the only SKU this row claims), TS-X35A | built-only¹ |
| `4.14.24-qnap` | `aarch64-64k` | the arm64 4.14 line — platform config TR-XX | built-only¹ |
| `5.10.60-qnap` | `aarch64-4k` | arm64 QTS 5.x on 4 KB pages — TS-X16, TS-X33, TS-X42 | built-only¹ |
| `5.10.60-qnap` | `aarch64-64k` | arm64 QTS 5.x on 64 KB pages — TS-X35EU | built-only¹ |
| `5.10.60-qnap` | `x86_64-4k` | x86_64 QTS 5.x — 41 platform configs in the QTS 5.2.3 GPL drop (TS-X51/X51A/X53*/XA* class, TS-x64, TS-x64U, TS-x73U and TS-x78U families, HS-251, Mustang-200, QGD switches) | built-only¹ |
| `6.6.32-qnap` | `x86_64-4k` | QuTS hero h6.0.0 x86_64 | built-only¹ |

¹ Read the row's `status` + `deviceEvidence` in [`matrix.json`](matrix.json) —
`untested` = the row is keyed from QNAP's published platform configs and has not
been built or loaded yet; `built-only` = compiles and passes the gates, never
loaded on a NAS yet; `verified-on-device` = tested on real hardware. Check before
trusting.

A box whose kernel+ABI has no row is a gap in the table above, not a broken
install: it gets `no r8152 build for this box: kernel … abi …` in the log and
keeps the stock driver — never a wrong module, never an unrecoverable boot.
One row has real hardware behind it (`armv7-4k`, a TS-431P); the other eight are
CI-built and their `status` says so — `armv7-32k` among them, built against a
config the build itself measured as 32 KB + `HIGHMEM=y`, but never booted, because
no 32 KB-page armv7 box is in the lab. What that last row does buy is the silent
case: a family whose members (platform configs TS-X31X, TS-X31P2, TS-X35, TS-531P)
take the 4 KB module happily — vermagic passes, insmod succeeds — and then misparse
packets, now gets a module built against a config that says 32 KB and `HIGHMEM=y`.
The rows worth cutting next, and what each `abi` block has to pin, are listed in
the armv7 row's `_todo`.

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
[`docs/testing-on-device.md`](docs/testing-on-device.md); what a 2.5 GbE
adapter actually pushes on a two-core NAS and why:
[`docs/performance.md`](docs/performance.md); the automation loop:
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
