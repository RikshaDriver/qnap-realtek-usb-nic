---
applyTo: "matrix.json,scripts/matrix.py"
---

# matrix.json — the build/release contract

Every kernel version, download URL, checksum, toolchain, vermagic and build
image reference lives **only** here. Scripts consume it through
`python3 scripts/matrix.py` (`ids`, `row <id>`, `emit`, `check`, `summary`);
Dockerfiles fetch through `scripts/fetch-target-artifacts.sh`. If you find
yourself hardcoding a version outside matrix.json, stop.

## Row rules

- **The key is (kernel, toolchain, config), never a QTS version.** QTS
  5.0/5.1/5.2 on one platform share a kernel (the TS-431P runs 4.2.8 under
  5.2.x); one row covers a whole firmware range listed in `firmware.qts`.
- `kernelrelease` must equal what the NAS prints from `uname -r` - the module
  loads only when it matches (vermagic). `make kernelrelease` on the prepared
  tree is gated against it in `scripts/prepare-kernel-tree.sh`.
- `vermagic: null` means *unpinned*: `verify-artifacts.sh` records the actual
  string in `out/<id>/build-info.json` and CI prints it; pin it only from a
  device capture (`scripts/capture-device-profile.sh`), then the gate goes
  strict.
- `status` ladder: `built-only` → `toolchain-verified` (compiler string
  confirmed from a device `/proc/version`) → `device-verified` (module loaded
  and passed on a real NAS) → `verified-on-device` (vermagic pinned + evidence
  recorded). Never advertise a row above its status; `release.yml` prints the
  ladder into release notes.
- Checksums carry a `shaProvenance` string (where/when verified). SourceForge
  publishes SHA-256 per file on each `/download` page - take it from there,
  never from a mirror listing. Multipart QTS kernel tarballs (`mode: tarballs`)
  are verified **per part**, then concatenated; extraction must see the whole
  stream.
- `configTweaks` (defconfig rows) are provisional by definition; replace them
  with a device-captured config before raising status. `CONFIG_MODVERSIONS`
  and `CONFIG_LOCALVERSION` affect vermagic - they are load gates, not style.
- `releaseLabel` keeps the gist-era user-facing zip naming
  (`r8152_v<ver>_<releaseLabel>.zip`); change it only with a user note.

## Changing the matrix

1. Edit the row; run `python3 scripts/matrix.py check`.
2. Any change to matrix.json/docker/fetch scripts triggers
   `build-env.yml` - the images rebuild with the new pins (kernel download +
   `modules_prepare` + kernelrelease gate happen there, not in CI build jobs).
3. `vermagic` gates are evaluated against `out/<id>/build-info.json` in
   `verify-artifacts.sh`; keep `make.crossCompile`/`make.arch` and
   `flags.extraCflags` in sync with what the row's image actually provides.
