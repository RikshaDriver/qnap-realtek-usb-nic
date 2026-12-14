#!/bin/sh
# capture-device-profile.sh - run ON A QNAP NAS (busybox-sh safe):
#
#   sh capture-device-profile.sh > realtek-capture-$(uname -m).txt
#
# Prints everything the build matrix needs to pin a target: kernel identity,
# toolchain that built it, vermagic of the *loaded* r8152, module paths,
# platform strings, the kernel ABI (page size / highmem / LPAE / FLATMEM) and
# (if present) /proc/config.gz for a real .config.
# The retail name (MODEL in /etc/model.conf, e.g. TS-431P) is NOT a GPL
# kernel_cfg name: pick the config by the SoC line plus the ABI block, because
# one kernelrelease ships in more than one ABI family (4.2.8 arm exists as
# 4KB/HIGHMEM=n and as 32KB/HIGHMEM=y).
# Paste the output into a matrix.json row PR (scripts/matrix.py +
# docs/testing-on-device.md explain what each line feeds).
uname -a
echo "--- /proc/version"
cat /proc/version 2>/dev/null
echo "--- qpkg.conf (this package, if installed)"
/sbin/getcfg RealtekUSBNIC Install_Path -f /etc/config/qpkg.conf 2>/dev/null
echo "--- platform strings"
getcfg System Model -f /etc/config/uLinux.conf 2>/dev/null
getcfg System "Internal Model" -f /etc/config/uLinux.conf 2>/dev/null
getcfg System "Linux_Platform" -f /etc/config/uLinux.conf 2>/dev/null
getcfg System "Platform Name" -f /etc/config/uLinux.conf 2>/dev/null
getcfg System "Firmware_ver" -f /etc/config/uLinux.conf 2>/dev/null
getcfg System "Firmware_Build_Code" -f /etc/config/uLinux.conf 2>/dev/null
echo "MODEL from /etc/model.conf (retail name, NOT a GPL kernel_cfg name):"
grep -i '^MODEL' /etc/model.conf 2>/dev/null
echo "SoC (pick the kernel_cfg directory by THIS and by the ABI block below, never by the retail name):"
grep -E '^(Hardware|model name|CPU part)' /proc/cpuinfo 2>/dev/null | sort -u
cat /etc/platform.conf 2>/dev/null | head -n 5
echo "--- loaded r8152"
cat /sys/module/r8152/srcversion 2>/dev/null
cat /sys/module/r8152/version 2>/dev/null
echo "--- stock r8152.ko file(s)"
for f in $(find /lib/modules/$(uname -r) -name 'r8152.ko*' 2>/dev/null); do
  echo "$f:"
  if command -v modinfo >/dev/null 2>&1; then
    modinfo -F vermagic "$f" 2>/dev/null
    modinfo -F srcversion "$f" 2>/dev/null
    modinfo -F version "$f" 2>/dev/null
  else
    strings "$f" 2>/dev/null | sed -n 's/^\(vermagic\|srcversion\|version\)=/  \1=/p' | head -n 3
  fi
  # Most useful single line on an armv7 4.2 box: QNAP built this module against
  # this kernel's own config, so the symbols it links tell you that config.
  # page_address is exported only when CONFIG_HIGHMEM=y, so "0" here means the
  # kernel is HIGHMEM=n - and a module built against a HIGHMEM=y config will
  # die at insmod with 'Unknown symbol page_address (err 0)'.
  echo "  references page_address: $(strings "$f" 2>/dev/null | grep -cx page_address)"
done
echo "--- module load state"
grep -E '^r8152 ' /proc/modules 2>/dev/null
echo "--- usb network devices"
for d in /sys/bus/usb/devices/*/idVendor; do
  dir=${d%/idVendor}
  printf '%s %s:%s %s\n' "$(basename "$dir")" "$(cat "$d" 2>/dev/null)" \
    "$(cat "$dir/idProduct" 2>/dev/null)" "$(cat "$dir/product" 2>/dev/null)"
done
echo "--- kernel ABI (this, not the model name, picks the kernel_cfg directory)"
echo "  kernel page size (QNAP's own documented method - QTS busybox usually has"
echo "  no getconf and no od, but /proc/self/smaps is there):"
ps_kb=$(awk '/^KernelPageSize:/{print $2; exit}' /proc/self/smaps 2>/dev/null)
if [ -n "$ps_kb" ]; then echo "    KernelPageSize: $ps_kb kB"; else echo "    no /proc/self/smaps (fall back to the ratio below)"; fi
if command -v getconf >/dev/null 2>&1; then echo "    getconf PAGE_SIZE: $(getconf PAGE_SIZE 2>/dev/null)"; fi
awk '/MemTotal/{mt=$2} /present/{p+=$2} END{if (p>0) printf "    cross-check MemTotal/present_pages = %.0f bytes (4K and 32K/64K are 8x+ apart, easy to class)\n", mt*1024/p}' /proc/meminfo /proc/zoneinfo 2>/dev/null
echo "  memory zones (a HIGHMEM=y arm kernel lists a ZONE_HIGHMEM here):"
grep -E "^Node [0-9]+, zone" /proc/zoneinfo 2>/dev/null | sed 's/^/    /'
if [ -f /proc/config.gz ]; then
  zcat /proc/config.gz 2>/dev/null | grep -E '^(CONFIG_LOCALVERSION|CONFIG_MODVERSIONS|CONFIG_SMP|CONFIG_PREEMPT(=|_)|CONFIG_HIGHMEM|CONFIG_ARM_LPAE|CONFIG_ARM_PAGE_SIZE_[0-9]+KB|CONFIG_ARM_PAGE_SIZE_LARGE_SHIFT|CONFIG_PAGE_OFFSET|CONFIG_FLATMEM|CONFIG_SPARSEMEM|CONFIG_DISCONTIGMEM|CONFIG_ARM_V7|CONFIG_ARCH_ALPINE|CONFIG_X86_64)'
  zcat /proc/config.gz 2>/dev/null | grep -E '^# CONFIG_(HIGHMEM|MODVERSIONS) is not set'
  echo "  /proc/config.gz is present - attach the file to the PR, but compare it"
  echo "  flag by flag against the GPL candidate: QTS trims IKCONFIG, so the"
  echo "  number of differing lines is noise (130+) while only the ABI flags"
  echo "  above decide whether a module built from that config will load."
else
  echo "  no /proc/config.gz (typical on QTS 6): fall back to the zone list here"
  echo "  plus the page_address reference count of a module QNAP shipped for this"
  echo "  kernel - those two together class HIGHMEM and the page size."
fi
echo "--- toolchains present on device (context only)"
ls /usr/local/bin 2>/dev/null | grep -i gcc | head -n 3
exit 0
