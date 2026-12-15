# AGENTS.md

Instructions for AI agents (and humans) working in this repository.

## What this repo is

Realtek's out-of-tree `r8152` USB Ethernet driver, carried with a small
registry of local fixes, compiled per **QNAP kernel** and shipped as a QNAP
NAS package (QPKG). Upstream: `wget/realtek-r8152-linux` (itself Realtek
vendor drops). The repo automates the whole loop: watch upstream → import →
re-apply fixes → build matrix → package → GitHub Release.

## Layout

| Path | Owner | Notes |
| --- | --- | --- |
| `driver/` | vendor | Drop files (r8152.c, ...) + `driver/local-fixes/` (ours). Scripts `cd driver/` (fix root); paths inside `fixes.json` are relative to it. |
| `matrix.json` | ours | THE contract for builds: kernels, URLs+checksums, toolchains, vermagics, statuses. Read it via `scripts/matrix.py`. |
| `scripts/` | ours | bash tooling: import/apply/check/refresh, fetch/prepare/build/verify, qpkg build/lint, device capture. |
| `docker/build-env/` | ours | Per-target build images (prepared kernel + toolchain). OS only; pins from matrix.json. |
| `package/` | ours | QPKG scaffold: `qpkg.cfg`, `package_routines`, `shared/RealtekUSBNIC.sh`, `icons/`. Busybox-sh, LF, no bashisms. |
| `out/`, `dist/` | generated | Build artifacts (`out/<target>/r8152.ko` + `build-info.json`), release files. Never committed. |
| `.github/` | ours | CI workflows, Copilot agent + skills + path instructions. |
| `docs/` | ours | manual-build, testing-on-device, qpkg-lifecycle, upstream-sync, `references/qdk-notes.md` (QDK contract, read before touching `package/`), `references/qnap-kernel-map.md` (model → firmware → kernel, with evidence grades — read before cutting a row). |

## The two gates

1. `bash scripts/check-local-fixes.sh` — every fix registered in
   `driver/local-fixes/fixes.json` is present in `driver/`.
2. `bash scripts/verify-artifacts.sh` — built modules match their matrix row
   (`kernelrelease` always, `vermagic` once pinned).

Both run in CI; both must be green before anything is tagged.

## Commands agents actually need

```sh
python3 scripts/matrix.py check                    # matrix sanity gate
python3 scripts/matrix.py abi <id>                 # that row's payload ABI key
python3 scripts/abi.py config <path>               # abiKey of a kernel .config
python3 scripts/abi.py gate <id> <config>          # config vs the row's pinned abi
bash scripts/check-local-fixes.sh                  # fix registry gate (--json for machines)
bash scripts/build-target.sh <id>                  # docker build for one matrix row -> out/<id>/
bash scripts/build-all-targets.sh                  # all rows + verify
bash scripts/check-package.sh RealtekUSBNIC <ver>  # QPKG contract lint
bash scripts/qpkg-build.sh [N]                     # dist/ via QDK container (needs out/<id>/ artifacts)
bash scripts/import-upstream.sh <drop-dir-or-tgz> <ref>   # sync; keeps fixes, prints next steps
bash scripts/refresh-patches.sh <ABSOLUTE pristine drop>  # rebuild patch context (absolute path!)
```

## Hard rules

- **Vendor files (`driver/*` except `local-fixes/`) change only through an
  import or a registered fix.** Never drive-by edits, never reformat.
- New local fix → registry entry with defensible `expect` strings +
  `refresh-patches.sh` + idempotency check, in the same PR.
- **No `__has_include()` anywhere in `driver/`.** The pinned toolchains are
  Linaro GCC 4.8 (armv7) and 5.3-2016.02 (arm64): 4.8 cannot parse the predicate
  inside an `#if` (`missing binary operator before token "("`, and a
  `defined(__has_include)` disjunct does not save you because the expression is
  parsed anyway). 5.3 *does* implement it - the GCC 5 release notes add
  `__has_include` and `__has_include_next` - so the arm64 4.14.24 half of that
  first attempt was not a missing predicate, and the log that showed what it
  actually was (CI run 49235701063) has since been deleted, so do not relitigate
  it from memory. Probe header presence through the
  kernel header's own include guard instead - see fix
  `linkmode-bitops-kernel-header-provided`. A desktop gcc gets this wrong in both
  directions: only a matrix build catches it.
- A `Module.symvers` that *exists* is not one that is *for this arch*. QNAP's
  linux-5.10 ships the x86_64 one (14,482 entries, `copy_user_generic_unrolled`,
  no `vabits_actual`); modpost reads it for an arm64 build too, and 5.10 modpost
  errors on what it cannot resolve (4.2/4.14 only warn). Rows declare
  `kernel.symversArch`, `prepare-kernel-tree.sh` moves a wrong-arch file aside,
  and `make.buildVmlinux` regenerates the export list from the row's own config —
  prefer that over `make.modpostWarn`, which only hides the check. Both are
  recorded in `build-info.json` (`buildEnv.moduleSymvers`, `modpostWarn`).
- arm64 rows build with QNAP's own published "Cross Toolchain SDK (arm64)"
  (`aarch64-QNAP-linux-gnu-`, banner measured as Linaro GCC 5.3-2016.02). Its
  sha256 came off a CI fetch (this host's SourceForge egress 403s); re-measure or
  re-host it with the `toolchain-hash` workflow rather than editing the pin by
  hand. Its `CONFIG_CC_VERSION_TEXT` matches the drop's TS-X35EU config exactly —
  that match is the toolchain evidence, so do not swap the SDK for a distro gcc.
- matrix.json holds every pin. `status` reflects evidence, not hope:
  `untested` < `built-only` < `toolchain-verified` < `device-verified` <
  `verified-on-device`. A row keyed only from GPL configs, never built, is
  `untested` - do not let a green-looking table outrun the evidence.
  Unpinned `vermagic` means "recorded, not gated yet".
- Build key is (kernel, **abi**, toolchain, config) — QTS versions are ranges in
  `firmware.qts`, not rows. `uname -r` is *not* the ABI: 4.2.8 arm exists as
  4KB/HIGHMEM=n and 32KB/HIGHMEM=y, 4.2.8 arm64 as 4KB and 64KB, and vermagic
  encodes no page size at all (its arch token is there on the 4.2/4.14 trees and
  gone from 5.10 on, so it cannot be leaned on either). Every row therefore pins
  an `abi` block (`arch`, `pageSizeKb`, `unameM`, `payloadKey` = `<arch>-<kB>k`);
  `matrix.py check` rejects a row without one, an inconsistent one, and two rows
  sharing one (kernelrelease, abiKey). `python3 scripts/abi.py gate <id> <config>`
  derives the key from a `.config` and compares it to the row — that is what makes
  a wrong `kernel_cfg` choice fail the image bake instead of the NAS.
- Payload path inside the QPKG is `modules/<kernelrelease>/<abiKey>/r8152.ko`
  (plus `build-info.json` beside it, carrying `abiKey`/`payloadPath`). The
  service script recomputes the key on the box (`uname -m` + `KernelPageSize`
  from `/proc/self/smaps`; no `getconf` on QTS busybox) and refuses rather than
  guess. Per-kernel release zips stay flat (`modules/<kernelrelease>/`, one ABI
  per zip) because they are hand-drop-ins.
- **One row, one build-env image, and the tag must equal the row id.** Both
  consumers read `image` from the row - `build-env.yml` bakes and pushes it,
  `build-target.sh` pulls it - so a borrowed tag builds against the wrong kernel
  *and* overwrites the other row's image. `matrix.py check` enforces the tag;
  `build-target.sh` aborts if the tree's `abiDerived` disagrees with the row's
  `abiKey`, and `verify-artifacts.sh` re-checks the artifact against its build
  tree, because the label and the row agree by construction. Not theoretical: the
  `armv7-32k` row's first build ran in the 4 KB image, produced a module
  byte-identical to the 4 KB one (same sha256, same srcversion), shipped it under
  `modules/4.2.8/armv7-32k/` with every gate green, and the only trace was a
  `WARNING` line - which is all that check used to be.
- Pick the `kernel_cfg` config by the device's own `/proc/config.gz` and page
  size (`scripts/capture-device-profile.sh`), never by the SKU name — and never
  by a previous GPL drop either (TS-X31P2 changed page size between 5.0.0 and
  5.2.3).
- NAS-side shell (`package/**`) = POSIX sh + LF + busybox-safe; never fail an
  install over an unsupported kernel; `stop` keeps the driver loaded.
- `/lib/modules` is read-only on QTS; load modules from the QPKG dir after a
  vermagic check against `uname -r`.
- Workflows: `gh api`, never `curl api.github.com`.
- `.qpkg` naming: `RealtekUSBNIC_<driver-version>-<N>.qpkg` (N = tag `rN` /
  run number); per-kernel zips keep gist naming `r8152_v<ver>_<releaseLabel>.zip`.
  `releaseLabel` starts with the firmware line the module is built for
  (`QTS-<major>.x`, `QuTS-hero-h<major>.<minor>`), so a module for a QTS 6
  kernel is authored as `QTS-6.x_...` in matrix.json rather than shipped under
  a 5.x label it does not belong to.
- **No lab identifying data in committed files.** Real LAN addresses, burned-in
  MACs, hostnames, serials, local paths: the repo is public. Docs and evidence
  use a different private range (`10.0.1.0/24`, last octets stable: `.10` NAS
  management, `.101` NIC under test, `.20` peer) and a locally-administered MAC
  (`02:00:00:00:00:01`). `QPKG_AUTHOR` is the one deliberate personal string.
- Do not commit: `out/`, `dist/`, `*.ko`, `Module.symvers`, toolchain/kernel
  downloads (`driver/*.o` from native builds too).

## Releases

Tag `v<driver.version>-r<N>` (must match `matrix.json driver.version`). CI
builds all rows, runs `qpkg-build.sh <N> --require-all`, and publishes a
GitHub Release with the `.qpkg`, per-kernel zips, `build-info.txt` and
`SHA256SUMS.txt`. Packages are unsigned; users enable "Allow installation of
applications without a valid digital signature".

## Syncing upstream

Follow `.github/skills/realtek-upstream-sync/SKILL.md` (also implemented by
the `realtek-upstream-sync` Copilot agent, triggered by the daily watch
workflow). After a merged sync: CI green → tag a release.
