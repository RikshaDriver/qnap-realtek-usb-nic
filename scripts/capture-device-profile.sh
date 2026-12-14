#!/bin/sh
# capture-device-profile.sh - run ON A QNAP NAS (busybox-sh safe):
#
#   sh capture-device-profile.sh > realtek-capture-$(uname -m).txt
#
# Prints everything the build matrix needs to pin a target: kernel identity,
# toolchain that built it, vermagic of the *loaded* r8152, module paths,
# platform strings and (if present) /proc/config.gz for a real .config.
# Paste the output into a matrix.json row PR (scripts/matrix.py +
# docs/testing-on-device.md explain what each line feeds).
uname -a
echo "--- /proc/version"
cat /proc/version 2>/dev/null
echo "--- qpkg.conf (this package, if installed)"
/sbin/getcfg RealtekUSBNIC Install_Path -f /etc/config/qpkg.conf 2>/dev/null
echo "--- platform strings"
getcfg System "Linux_Platform" -f /etc/config/uLinux.conf 2>/dev/null
getcfg System "Platform Name" -f /etc/config/uLinux.conf 2>/dev/null
getcfg System "Firmware_ver" -f /etc/config/uLinux.conf 2>/dev/null
getcfg System "Firmware_Build_Code" -f /etc/config/uLinux.conf 2>/dev/null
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
done
echo "--- module load state"
grep -E '^r8152 ' /proc/modules 2>/dev/null
echo "--- usb network devices"
for d in /sys/bus/usb/devices/*/idVendor; do
  dir=${d%/idVendor}
  printf '%s %s:%s %s\n' "$(basename "$dir")" "$(cat "$d" 2>/dev/null)" \
    "$(cat "$dir/idProduct" 2>/dev/null)" "$(cat "$dir/product" 2>/dev/null)"
done
echo "--- kernel config"
if [ -f /proc/config.gz ]; then
  echo "/proc/config.gz present - attach it to the PR:"
  echo "  gzip -c /dev/null >/dev/null && (zcat /proc/config.gz | base64 | head -n 1 >/dev/null && echo 'base64 below')"
  zcat /proc/config.gz 2>/dev/null | grep -E '^(CONFIG_LOCALVERSION|CONFIG_MODVERSIONS|CONFIG_SMP|CONFIG_PREEMPT(=|_)|CONFIG_ARM_V7|CONFIG_X86_64)' 
  echo "(full config: copy /proc/config.gz off the device)"
else
  echo "no /proc/config.gz (typical on QTS 6)"
fi
echo "--- toolchains present on device (context only)"
ls /usr/local/bin 2>/dev/null | grep -i gcc | head -n 3
exit 0
