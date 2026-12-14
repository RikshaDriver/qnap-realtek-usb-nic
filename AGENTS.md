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
| `docs/` | ours | manual-build, testing-on-device, qpkg-lifecycle, upstream-sync, `references/qdk-notes.md` (QDK contract, read before touching `package/`). |

## The two gates

1. `bash scripts/check-local-fixes.sh` — every fix registered in
   `driver/local-fixes/fixes.json` is present in `driver/`.
2. `bash scripts/verify-artifacts.sh` — built modules match their matrix row
   (`kernelrelease` always, `vermagic` once pinned).

Both run in CI; both must be green before anything is tagged.

## Commands agents actually need

```sh
python3 scripts/matrix.py check                    # matrix sanity gate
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
- matrix.json holds every pin. `status` reflects evidence, not hope:
  `built-only` < `toolchain-verified` < `device-verified` <
  `verified-on-device`. Unpinned `vermagic` means "recorded, not gated yet".
- Build key is (kernel, toolchain, config) — QTS versions are ranges in
  `firmware.qts`, not rows.
- NAS-side shell (`package/**`) = POSIX sh + LF + busybox-safe; never fail an
  install over an unsupported kernel; `stop` keeps the driver loaded.
- `/lib/modules` is read-only on QTS; load modules from the QPKG dir after a
  vermagic check against `uname -r`.
- Workflows: `gh api`, never `curl api.github.com`.
- `.qpkg` naming: `RealtekUSBNIC_<driver-version>-<N>.qpkg` (N = tag `rN` /
  run number); per-kernel zips keep gist naming `r8152_v<ver>_<releaseLabel>.zip`.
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
