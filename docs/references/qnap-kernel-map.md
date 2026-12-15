# Which QNAP firmware runs which kernel

Rows in `matrix.json` are keyed by `kernelrelease` + ABI, not by product name, so
deciding *which row to cut next* needs a model → firmware → kernel map. QNAP
publishes exactly one such map, and it is not complete. This page records what is
proven, what is inferred, and what is only a community capture, so the next person
does not re-derive it - or repeat the mistake this page exists because of.

Grades used below: **A** = QNAP's own published page or GPL source; **B** = QNAP
source that proves a build, not a boot; **C** = community `uname -r` capture,
model and firmware named by the poster.

## The map

| Hardware (internal platform code) | Firmware | Kernel | Grade | Basis |
| --- | --- | --- | --- | --- |
| ARM - Alpine / Armada / Realtek SoC boxes (platform configs TS-X41, QB-103, TS-X31X, TS-X31P2, TS-X35, TS-531P, TS-X28A, TS-X32, TS-X35A …) | QTS 5.x | `4.2.8` (armv7 4 KB and 32 KB, arm64 4 KB and 64 KB) | A | QNAP kernel list (ARM row) + QTS 5.2.3 GPL `kernel_cfg` + this repo's device capture (TS-431P, `4.2.8` armv7 4 KB, `verified-on-device`) |
| x86_64 2016-2021 - TS-251/451(+), TS-x53A/B/D, TS-x53BU, TS-x73/73A, TS-x83, TVS-x71/x72/x88, TS-472XT, TS-h973AX | QTS 4.5.x / QuTS hero h4.5.x | `4.14.24-qnap` | C | `uname` captures: TS-473A on 4.5.2.1566 (forum.qnapclub.de), TS-873A on hero h4.5.3.1698 (wiki.simon.tf), TVS-472XT (tvheadend thread, 2022), TS-451+ (Plex forum, 2022) |
| the same models, updated | QTS 5.0.x → 5.2.x | `5.10.42-qnap` → `5.10.60-qnap` | A/C | QNAP announced QTS 5.0 as "upgraded kernel"; the qnapclub.de firmware diary captures the three steps with build numbers (4.5.2.1566 → 5.0.0.1716 → 5.0.0 release) |
| x86_64 2022+ - TS-x53E (TS-253E, TS-453E), TS-x64 (TS-262/264/364/462/464/564/664, HS-264, TBS-464), TS-x64U (TS-464U, TS-464U-RP, TS-1264U-RP, TS-464eU, TS-864eU) | QTS 5.x; QTS 6.1 public beta | `5.10.60-qnap` | A | QNAP kernel list names all of these under 5.10.60; QNAP's update XML maps that SKU list to `modelName TS-X64`; field captures on N5105 and on TS-464 under hero h5.2.10 agree (grade C) |
| x86_64 on QuTS hero h6.0.0 / QTS 6.1 | h6.0.0 / 6.1 | `6.6.32-qnap` / `6.6.129-qnap` | A (h6.0.0 GPL tree in this repo) / C (community capture for 6.6.129) | GPL tree read directly; QNAP's kernel list does not show 6.6 at all |

## Proven, inferred, open

**Proven from GPL source (grade A, read from the archives, not from memory).** In
the QTS 5.2.3 drop (`QTS_Kernel_5.2.3.20250218.0/.1.tar.gz`, 246,472 entries),
`linux-4.14-x86_64.config` exists for exactly **two** x86_64 platforms - TS-X53E
and TS-X64 - with header `# Linux/x86_64 4.14.24 Kernel Configuration`,
`CONFIG_X86_64=y`, `CONFIG_LOCALVERSION="-qnap"`, so `4.14.24-qnap` is a genuine
x86_64 kernelrelease. Both of those platforms *also* ship
`linux-5.10-x86_64.config`, and 26 further x86_64 platforms (TS-X51, X55U, X72,
X73, X77, X80, X82, X85, X90, XA51, XA82, QGD-\*, Mustang-200) carry only the
legacy-named `linux-4.14.cfg` from the QTS 4.5.x era. arm64 4.14 exists for TR-XX
only. The QTS 5.0.0 drop predates TS-X53E/TS-X64 and shows the same pattern.

**Inferred, and withdrawn.** "TS-X53E and TS-X64 boot `4.14.24-qnap`, therefore
cut an `x86_64-4.14.24-qnap` row" was an inference from a config file to a booting
kernel. QNAP's kernel list puts those platforms on `5.10.60-qnap`, and no capture
shows one on 4.14.24. The config proves QNAP still *builds* the kernel; it does not
prove any shipping box *boots* it. The candidate row is re-justified in
`matrix.json` as a **legacy-firmware** row (QTS 4.5.x / hero h4.5.x era) instead.

**Open.** Which shipping firmware, if any, boots `4.14.24-qnap` on x53E/x64
hardware. If someone captures `uname -r` plus `/proc/config.gz` from one with
`scripts/capture-device-profile.sh`, that settles it in either direction.

## Traps, all of them hit at least once

- **A GPL config is build evidence, not boot evidence.** This is the one that
  cost a candidate row its justification.
- **Config headers lag shipped kernels.** TS-X53E's own `linux-5.10-x86_64.config`
  header says 5.10.39, not the 5.10.60 it boots. Never key a row off a header.
- **The same platform code can change ABI between drops.** `kernel_cfg/TS-X31P2`
  is 4 KB + `HIGHMEM=y` in the 5.0.0 drop and 32 KB + `HIGHMEM=y` in 5.2.3.
- **QNAP's kernel list is not current.** It has no 6.6 rows and omits TS-564 and
  TS-472XT. "Absent from the page" is weaker than "listed under 5.10.60", and much
  weaker than a device capture.
- **Retail SKU names are not free.** There is no TS-853E or TS-1253E (the x53E line
  is 2- and 4-bay only), no plain TS-1264U or TS-864 (only `-RP` / `eU` variants),
  and no TS-1653B / TS-1653U / TS-1664XU in any QNAP source checked here. A row
  that names a SKU QNAP does not sell is a row nobody can verify.
- **`r8152` in-tree is not the same driver.** QNAP's in-tree `r8152` on both the
  4.14.24 and 5.10.60 GPL trees is a v1.x with no RTL8156 support, which is the
  entire reason this package exists on those kernels.

## Sources

- QNAP kernel ↔ model list: <https://www.qnap.com/en/release-notes/kernel> (read 2026-12-15)
- QTS 5.2.1 release note, QuTS hero switch for x53E/x64: <https://static.myqnapcloud.com/qts_release_note/5.2.1.2901/qts_note.html>
- QNAP update XML mapping the x64 SKU list to platform code `TS-X64`: <https://update.qnap.com/QTS_FW_5.1.0.xml>
- QTS 5.0 as an "upgraded kernel" (announcement): <https://qnap.com/en/news/2021/qnap-officially-releases-qts-5-0-featuring-an-upgraded-kernel-improved-security-wireguard-vpn-free-exfat-support-and-more>
- `4.14.24-qnap` → `5.10.42-qnap` → `5.10.60-qnap` migration with build numbers (TS-473A diary): <https://forum.qnapclub.de/blog/entry/560-firmware-qts-5-0-eine-firmware-odyssee-2021>
- `4.14.24-qnap` on TS-873A under QuTS hero h4.5.3: <https://wiki.simon.tf/hardware/TS873A/>
- `5.10.60-qnap` on TS-464 under QuTS hero h5.2.10: <https://github.com/tailscale/tailscale/issues/21856>
- `6.6.129-qnap` on QTS 6.1 (community, 2026-09-13): <https://forum.qnap.net.pl/llms/guidelines.md>
- GPL drops: `QTS_Kernel_5.2.3.20250218.0/.1.tar.gz` and the QTS 5.0.0 drop, read locally from `.import/` (pinned sha256 in `matrix.json`)
