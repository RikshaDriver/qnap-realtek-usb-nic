# Manual build (no CI)

Everything `ci.yml` does, step by step, on your workstation. Needs: docker,
python3, bash, git. (For the pre-repo manual recipe this replaced — Linaro tar
hand-extracted, kernel tarballs `cat`ed by hand — see the original gist:
<https://gist.github.com/RikshaDriver/0388ba3f38f89eb975ebb0b915860ec2>.)

## One target

```sh
# 1. build the environment (kernel download + verify + modules_prepare)
docker build -f docker/build-env/Dockerfile.armv7-4.2.8-alpine \
             -t build-env:armv7-4.2.8-alpine .

# 2. build the module in it
./scripts/build-target.sh armv7-4.2.8-alpine --image build-env:armv7-4.2.8-alpine
#    -> out/armv7-4.2.8-alpine/{r8152.ko,build-info.json,sha256sums.txt}

# 3. gate it (vermagic/kernelrelease/sha256)
./scripts/verify-artifacts.sh armv7-4.2.8-alpine
```

`build-info.json` shows exactly what produced the module (kernel archive
sha256, toolchain version string, vermagic) — that file is what makes a
support conversation short.

## All targets + the QPKG

```sh
./scripts/build-all-targets.sh          # every matrix row + verify
./scripts/qpkg-build.sh 1               # dist/*.qpkg + gist-named per-kernel zips
```

`qpkg-build.sh` runs the official QDK (`openeuler/qdk:2.5.4`) in docker, so no
QNAP tooling is installed locally. Output naming and tail-field assertions are
the ones `ci.yml`/`release.yml` use.

## Without docker (just the kernel you're running)

```sh
sudo apt install build-essential bc bison flex libssl-dev libelf-dev \
                 "linux-headers-$(uname -r)"
./scripts/build-driver.sh               # native build in driver/ -> driver/r8152.ko
```

This proves the **modern** kernel branch only. The `strlcpy` fix (pre-4.3
branch) is compiled solely by the `armv7-4.2.8-alpine` target — a native build
says nothing about the 4.2.8 QNAP kernels.

## Fetching artifacts by hand

```sh
./scripts/fetch-target-artifacts.sh armv7-4.2.8-alpine /tmp/arm7 --keep-archives
./scripts/prepare-kernel-tree.sh armv7-4.2.8-alpine /tmp/arm7/kernel /tmp/arm7/kernel.config /tmp/arm7/env.json
make -C /tmp/arm7/kernel M="$PWD/driver" ARCH=arm \
     CROSS_COMPILE=/tmp/arm7/toolchain/bin/arm-linux-gnueabihf- \
     EXTRA_CFLAGS=-O2 CONFIG_CTAP_SHORT=ON -j"$(nproc)" modules
```

All URLs/checksums/pins live in `matrix.json`; the scripts read it — if a pin
is wrong, fix it there (and its `shaProvenance`), never in a script.
