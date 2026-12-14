# Repository instructions

This repository turns Realtek's out-of-tree `r8152` USB Ethernet driver into
**QNAP NAS packages**: a vendor drop lands in `driver/`, a small registry of
local fixes is re-applied on top of it, and a build matrix compiles it per
QNAP kernel (not per QTS version - one kernel serves a whole firmware range).
Two contracts gate everything: `driver/local-fixes/fixes.json` (what we carry)
and `matrix.json` (what we build and ship).

## Ownership of files

| Path | Who owns it | Rule |
| --- | --- | --- |
| `driver/*` (r8152.c, compatibility.h, Makefile, 50-usb-realtek-net.rules, ReadMe.txt, LICENSE) | Realtek (vendor drop) | Replace wholesale on import. Edit only inside a version guard or a registered fix. |
| `driver/local-fixes/` | us | Registry + replayable patches. Paths inside fixes.json are relative to `driver/` - never "fix" them. |
| `matrix.json` | us | The build/release contract: kernels, pins, vermagics, statuses. Single source of truth. |
| `scripts/` | us | Import / replay / build / package tooling. Scripts must read matrix.json via `scripts/matrix.py`, never re-hardcode facts from it. |
| `docker/build-env/` | us | Per-target build images; OS + deps only, pins live in matrix.json. |
| `package/` | us | QPKG scaffold (qpkg.cfg, package_routines, shared service script, icons). |
| `out/`, `dist/`, `.cache/`, `.import/` | generated | Never committed. |
| `.github/`, `docs/` | us | Automation and documentation. |

## Commands

```sh
# fixes
bash scripts/check-local-fixes.sh                    # registry gate (CI)
bash scripts/apply-local-fixes.sh                    # idempotent replay
bash scripts/import-upstream.sh <drop> <ref>         # vendor drop in, fixes back on
bash scripts/refresh-patches.sh <ABSOLUTE-drop-dir>  # rebuild patch context (abs path!)
# matrix + build
python3 scripts/matrix.py check                      # matrix structural gate
bash scripts/build-target.sh <target-id>             # docker build, writes out/<id>/
bash scripts/build-all-targets.sh                    # everything + verify
bash scripts/verify-artifacts.sh [ids]               # vermagic/kernelrelease gates
# package
bash scripts/check-package.sh RealtekUSBNIC <ver>    # QPKG contract lint (no docker)
bash scripts/qpkg-build.sh [N] [--require-all]       # dist/ artifacts via QDK container
# release
git tag v<driver.version>-r<N> && git push --tags    # GitHub Release
```

## The sync procedure

Use the `realtek-upstream-sync` skill
(`.github/skills/realtek-upstream-sync/SKILL.md`) whenever the task is "update
to a new Realtek version", "sync with upstream", or "check-local-fixes.sh is
red". Adding/refreshing a build target: `.github/skills/qnap-build-matrix/SKILL.md`.

## Hard rules

1. **Never drop a registered fix.** A patch that fails to apply means upstream
   moved the code, not that the fix is obsolete. Re-apply it by hand.
2. **Do not reformat vendor code.** A sync diff of 5000 lines is fine; 5000
   lines of *style* noise makes the next sync unreviewable.
3. Compat style: `#if LINUX_VERSION_CODE < KERNEL_VERSION(x,y,z)` (no spaces
   inside the macro) with a `/* >= x.y: reason */` comment on the newest
   branch; keep the upstream call byte-identical inside the guard.
4. **matrix.json is the only place a kernel, URL, checksum, toolchain or
   vermagic is written.** Scripts and Dockerfiles read it; CI reads it. Never
   bump a row's `status` past its evidence (`built-only` → `toolchain-verified`
   → `device-verified` → `verified-on-device`), never advertise a row above its
   status in release notes.
5. The build key is **(kernel, toolchain, config)** - not the QTS version.
   QTS 5.0/5.1/5.2 on a platform share one kernel; add rows for kernels, not
   marketing versions.
6. **`/lib/modules` is read-only on QTS.** Anything shipped for the NAS loads
   from the QPKG dir and must verify `vermagic` against `uname -r` before
   `insmod`; a mismatch is a warning + stock driver retained, never a panic.
7. Files shipped to the NAS (`package/**`) are POSIX `sh`, LF endings,
   busybox-safe. Build scripts (`scripts/*.sh`) are bash. Both classes are
   syntax-checked in CI accordingly.
8. Build artefacts (`*.o`, `*.ko` outside `out/`, `Module.symvers`,
   `modules.order`, `out/`, `dist/`) stay out of commits.
9. Update `driver/local-fixes/fixes.json` **and** `matrix.json` in the same
   commit as a vendor import.
10. In workflows, use `gh api` for GitHub API calls (never `curl
    api.github.com` - the runner token is not exported for curl).

## Line endings

The repository stores LF (`.gitattributes`). On Windows `core.autocrlf` may
check the tree out as CRLF; patches apply with `--ignore-space-change` so that
is fine, but never commit CRLF into anything under `package/`.

## Report style for a sync pull request

State, per fix id in `fixes.json`: `replayed by patch` / `re-applied by hand
(reason)` / `now carried by upstream (evidence)` / `needs a decision (what)`.
Then the matrix status of every row after CI. Keep it factual and short.
