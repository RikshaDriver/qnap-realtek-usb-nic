# Testing a build on a real NAS

Status ladder in `matrix.json`: a row only leaves `built-only` with evidence
recorded in its `deviceEvidence`. This is the evidence pipeline.

## 1. Capture the device profile

Copy `scripts/capture-device-profile.sh` to the NAS and run it:

```sh
scp scripts/capture-device-profile.sh admin@nas:/tmp/
ssh admin@nas 'sh /tmp/capture-device-profile.sh' > capture-$(date +%F).txt
```

Minimal one-liner if you just want the essentials (busybox-safe, works on the
TS-431P):

```sh
uname -r; cat /proc/version; \
find /lib/modules/$(uname -r) -name 'r8152.ko*' -exec strings {} \; | grep -E '^(vermagic|srcversion|version)='
```

Feed back into the matrix: `vermagic` (pin it — the gate goes strict), the gcc
string from `/proc/version` (confirms/overrules the row's toolchain),
`/etc/platform.conf` + platform strings (arch bucket sanity), and
`/proc/config.gz` if present (QTS ≤5.x: real config replaces any provisional
`configTweaks`; QTS 6 has none).

## 2. Test the module drop-in (fastest loop)

From a release zip (or `out/<id>/`), for a kernel where nothing is loaded yet:

```sh
uname -r                     # must equal the module's directory/kernelrelease
strings r8152.ko | grep '^vermagic='   # must start with uname -r
insmod r8152.ko
cat /sys/module/r8152/srcversion && strings r8152.ko | grep '^srcversion='  # must match
lsusb; ip link                # NIC appears (unplug/replug if already plugged in)
rmmod r8152                   # clean exit proves it is ours + unloaded
```

If the stock r8152 is loaded and carrying traffic, unplug the Realtek NIC
first — `rmmod` refuses a busy module, and forcing it drops the network.

## 3. Test the QPKG

App Center → *Install Manual* → upload `RealtekUSBNIC_*.qpkg`. If blocked,
enable **"Allow installation of applications without a valid digital
signature"** (App Center settings) first — we ship unsigned.

```sh
/share/CACHEDEV1_DATA/.qpkg/RealtekUSBNIC/RealtekUSBNIC.sh status
tail -20 /share/CACHEDEV1_DATA/.qpkg/RealtekUSBNIC/RealtekUSBNIC.log
cat /sys/module/r8152/srcversion    # must equal the shipped module's srcversion
reboot; ssh nas 'cat /sys/module/r8152/srcversion'   # boot persistence (rcS link)
```

Edge cases worth testing deliberately:

- **unsupported kernel** (delete/rename `modules/<uname -r>` or install on a
  foreign model): install must succeed, log must say why nothing loaded,
  stock driver must still be there.
- **disable in App Center → reboot**: service script must NOT load (Enable
  gate). Re-enable → loads at next boot.
- **uninstall**: r8152 unloaded (if ours), stock module restored/loaded,
  `/etc/udev/rules.d/50-usb-realtek-net.rules` gone if it was written.

## 4. Record the evidence

Open a PR that (a) pins `vermagic`, (b) appends to the row's
`deviceEvidence[]` (`captured`, `device`, `uname`, `procVersion`,
`matches`/`notes`), (c) raises `status` one rung. Paste the capture output in
the PR body. `python3 scripts/matrix.py check` + CI must stay green — the
vermagic gate now *enforces* what you pinned.
