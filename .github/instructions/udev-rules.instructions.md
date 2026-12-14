---
applyTo: "**/50-usb-realtek-net.rules"
---

# 50-usb-realtek-net.rules

udev rules that put Realtek USB Ethernet adapters into the right USB
configuration (`REALTEK_MODE1` / `REALTEK_MODE2`) at plug-in time. The file is
part of the vendor drop (lives in `driver/`), so **every vendor entry we added
is erased on each import** - that is why it is registered in
`driver/local-fixes/fixes.json`.

On the NAS this file ships inside the QPKG; the service script copies it to
`/etc/udev/rules.d/` only if that directory is writable (rootfs is usually
read-only - the driver still works without it for single-config devices).

## Adding or restoring a vendor entry

- One block per device, appended above `LABEL="usb_realtek_net_end"`, separated
  by a single blank line:

  ```
  # ASUS
  ATTR{idVendor}=="0b05", ATTR{idProduct}=="1976", ATTR{bConfigurationValue}!="$env{REALTEK_MODE1}", ATTR{bConfigurationValue}="$env{REALTEK_MODE1}"
  ```

- Vendor/product names come from the upstream device report or `lsusb`; use the
  real product name as the comment, never a customer name.
- `idVendor`/`idProduct` are lower-case hex, four digits, quoted.
- The `!="$env{...}"` guard before the assignment must be kept — without it
  udev re-triggers in a loop.
- LF line endings, no tabs, no trailing whitespace, file still ends with the
  `LABEL="usb_realtek_net_end"` line.
- Prefer `REALTEK_MODE1` unless the device is known to need `REALTEK_MODE2`.

## Verify

```sh
udevadm verify driver/50-usb-realtek-net.rules   # systemd >= 254 (ubuntu-latest runner)
grep -c 'ATTR{idVendor}' driver/50-usb-realtek-net.rules
bash scripts/check-local-fixes.sh               # the registered ASUS entry survived
```

Afterwards, register a new device as a fix entry (`kind: device-support`) with
the exact rule line as its `expect` string, and open an upstream PR against
`wget/realtek-r8152-linux` so future drops may carry it for us.
