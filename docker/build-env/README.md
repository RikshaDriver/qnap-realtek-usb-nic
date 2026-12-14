# build-env images

One image per matrix target, published to GHCR by `.github/workflows/build-env.yml`:

```
ghcr.io/<owner>/qnap-realtek-usb-nic/build-env:<target-id>        (mutable, what CI pulls)
ghcr.io/<owner>/qnap-realtek-usb-nic/build-env:<target-id>-<sha>  (immutable provenance)
```

Each image contains, under `/opt`: the fetched kernel tree **configured +
`modules_prepare`d** (`/opt/kernel`), the kernel's `.config`
(`/opt/kernel.config`), the cross toolchain if any (`/opt/toolchain`), and
metadata (`/opt/build-env.json`, `/opt/fetched.json`). All downloads and
verification are driven by `matrix.json` through
`scripts/fetch-target-artifacts.sh` + `scripts/prepare-kernel-tree.sh` -
the Dockerfiles themselves contain no pins, only the base OS + apt deps.

Why bake: the 4.2.8 GPL kernel is a 773 MB download with a full
`modules_prepare`; the 5.10 release is two ~400 MB parts. Re-downloading that
per CI build job is slow and hammers SourceForge; a human preparing the tree
runs the *same* two scripts (`docs/manual-build.md`).

## Rebuilding locally

```sh
# from the repo root (build context matters: the Dockerfile COPYs matrix.json + scripts/)
docker build -f docker/build-env/Dockerfile.armv7-4.2.8-alpine \
             -t build-env:armv7-4.2.8-alpine .
# then build the module against it (the CI wrapper runs --native inside):
./scripts/build-target.sh armv7-4.2.8-alpine --image build-env:armv7-4.2.8-alpine
```

## Bootstrap order on a fresh fork

1. Push `main` → run `build-env.yml` manually (workflow_dispatch) - the images
   don't exist yet and the first CI run will build them inline as a fallback
   (slow, but never red *because* of a missing image).
2. CI `build` jobs then pull from GHCR; if an image is ever missing they fall
   back to building it from this directory again.

Notes: images are ~1.5-2.5 GB; GHCR free tier for a personal account is plenty
for three. The armv7 image runs the real Linaro 4.8-2013.10 cross compiler
(the exact generation the device kernel was built with; ELF32 host binaries,
hence i386 multiarch in the image). Its `.tar.bz2` is re-hosted as this repo's
`toolchain-assets` GitHub Release because releases.linaro.org is dead and
Launchpad 403s scripted GETs; matrix.json pins its measured sha256. Every
kernel sha256 in matrix.json is measured from the actual download stream
(QNAP GPL drops on SourceForge, verified byte-for-byte locally), so trust
comes from the hash, not TLS. Downloads use curl's default User-Agent on
purpose - SourceForge's mirror returns a 403/HTML interstitial to spoofed
browser UAs but streams the real file to plain curl.
