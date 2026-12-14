---
name: qnap-build-matrix
description: Add, refresh, or promote a build target in matrix.json - new QNAP kernel, new platform, refreshed GPL source, device capture, or vermagic pinning. Use when a new QTS/QuTS kernel appears, a SourceForge pin 404s, a NAS needs to be onboarded, or before raising a row's status.
---

# QNAP build-matrix maintenance

`matrix.json` is the only place kernels, pins and vermagics live
(`.github/instructions/matrix.instructions.md` has the full rules). This skill
is the procedure for changing it safely.

## A. Research a new kernel row

QNAP publishes GPL kernel sources on SourceForge (`qosgpl`). Browse pages 403
non-browser fetchers - use the RSS feed instead:

```sh
curl -fsSL -A 'Mozilla/5.0' 'https://sourceforge.net/projects/qosgpl/rss?path=/<QNAP%20NAS%20GPL%20Source or QuTS%20Hero%20GPL%20Source>' | grep -oE '<title>[^<]*'
```

Facts you must capture **from the project pages**, never guessed:

- exact filenames + **SHA-256 from each file's `/download` page** (QNAP
  publishes them there);
- multipart split (`...0.tar.gz`, `...1.tar.gz`, concatenate with `cat`) -
  QTS 5.1+ kernel releases are split;
- inside the tarball: `GPL_QTS/src/linux-<x.y>/` + the device family config at
  `GPL_QTS/kernel_cfg/<FAMILY>/linux-<x.y>-<arch>.config`;
- `uname -r` of the target firmware (`kernelrelease` must equal it, vermagic
  starts with it). Community captures (hooyao, forum.qnap.net.pl kernel table)
  are starting points, not proofs.

Fill a row: `id` = `<arch>-<kernelrelease>`; `kernel.mode` = `tarball` (QTS ≤5.0
single file), `tarballs` (multipart), or `kernel-org` (provisional - stock
kernel.org + `configTweaks` when QNAP hasn't published GPL yet);
`toolchain.mode` = `tarball` only for the 4.8-era Linaro cross (32-bit host
binaries → i386 libs in the image), else `none` + host gcc justified in
`toolchain.hostNotes` with the evidence string (device `/proc/version`).
Proven pairings: 4.2 → gcc-4.9 (debian:jessie) + Linaro 4.8-2013.10;
5.10.60 → Ubuntu 20.04 gcc-9; 6.6.129 → Ubuntu 24.04 gcc-13.

## B. Wire it up

1. Add the row + a `docker/build-env/Dockerfile.<id>` (copy a sibling; only the
   base image + apt deps + row id differ - all pins come from matrix.json via
   `scripts/fetch-target-artifacts.sh`).
2. `python3 scripts/matrix.py check`
3. Local smoke (needs docker):
   `docker build -f docker/build-env/Dockerfile.<id> -t tmp:<id> .`
   (this runs fetch + prepare + the kernelrelease gate; ~15-40 min, ~2 GB)
   then `scripts/build-target.sh <id> --image tmp:<id> --native`-equivalent or
   just let CI do it.
4. Push → `build-env.yml` publishes `ghcr.io/<owner>/.../build-env:<id>` →
   `ci.yml` builds + verifies the row. Fix red gates before proceeding.

## C. Device capture (rises status)

Run `scripts/capture-device-profile.sh` on the NAS and paste the output into
the PR. From it pin: `vermagic` (exact), confirm `toolchain` (the gcc string
in `/proc/version`), replace provisional `configTweaks` with the captured
config if `/proc/config.gz` exists (QTS ≤5.x) or note its absence (QTS 6).
`status` → `toolchain-verified` / `device-verified` / `verified-on-device`
only in order, with the evidence pasted. Never advertise a row above its
status.

## D. Refresh a pin (SourceForge moved/changed a file)

Verify the new SHA-256 off the file's `/download` page, update `sha256` +
`shaProvenance` (+`_evidence` URL) in the row, commit. `build-env.yml`
rebuilds the image automatically; the fetch script re-verifies per-part.
If the kernelrelease changed, that is a NEW row, not a pin refresh.

## E. Provisional rows (kernel.org + tweaks)

Rows whose config is `configTweaks` rather than a GPL/QTS config may load on
the device but must stay `status: built-only` + `gate: advisory` until a
capture. Remember `CONFIG_MODVERSIONS=y` in the module while the target kernel
has it off = vermagic mismatch = load failure; `CONFIG_LOCALVERSION` must
reproduce the `-qnap` suffix exactly.
