# Throughput on a real NAS

Measured, not estimated. This is what a 2.5 GbE Realtek USB NIC does on a
two-core QTS box, where the ceiling actually is, and which knobs are worth
touching. Everything below comes from one machine so the numbers are
comparable:

| | |
| --- | --- |
| NAS | TS-431P (internal model TS-X41), QTS 5.2.11.3683, `4.2.8` armv7, Annapurna **AL212** (Cortex-A15, `CPU part 0xc0f`, 1.70 GHz; four CPUs enumerated, **0–1 online, 2–3 offline**), 4 KB pages |
| NIC | RTL8156 (`0bda:8156`), driver `v2.22.1`, `bus-info: usb-0001:01:00.0-4`, behind an xHCI on `fd800000.pcie-external0`, `parent_speed=5000` |
| Peer | 10.0.1.20, iperf3 server, 2.5 GbE |
| Interface | `eth2` 10.0.1.101, MTU **4074** (eth1 jumbo 9000, eth0 1500 = management + default route) |
| Tooling | `iperf3 -c 10.0.1.20 -B 10.0.1.101 -t 8 -f g`, 3.22.1 on the NAS |

Addresses and the NIC's MAC on this page are illustrative — the repo is public,
so the lab's real LAN is not published here. The last octets are stable: `.10` is
the NAS's management interface, `.101` the USB NIC under test, `.20` the peer.

## The shape

Receive is at line rate: **2.45–2.48 Gbps**, every run, CPU unbothered
(~30–75 % busy across both cores, no softirq saturation, zero drops).

Transmit tops out at **1.53–1.94 Gbps, median ≈ 1.82**, and TX varies ±12 %
run to run while RX does not move at all. Treat any single TX number as noise;
three runs minimum.

It is not TCP, not the switch, and not loss: **0 retransmits, 0 qdisc drops, 0
`softnet` dropped/squeezed**, no conntrack in the path, and iperf3's sender
shows a **2.76 MB send queue permanently parked in the socket** — the
application is always ahead of the driver, so the limit is below the socket.

## The mechanism

`r8152` keeps very little TX data in flight, and rings the xHCI doorbell once
per completion:

- `#define RTL8152_MAX_TX 4` ([../driver/r8152.c:812](../driver/r8152.c)) —
  four TX URB slots, ever. `set_tx_qlen()`
  ([../driver/r8152.c:4298](../driver/r8152.c)) caps the software queue at
  `RTL_MAX_SG_NUM` = `MAX_SKB_FRAGS + 1` (18 here) and `rtl8152_start_xmit()`
  calls `netif_stop_queue()` past that, waking only on completion.
- `ethtool -S` `tx_submit` rises **exactly 1:1 with the xHCI interrupt count**
  (~16.5k/s under load): one completion interrupt per URB, no TX coalescing
  available (`ethtool -C eth2 tx-usecs N` is accepted and ignored; `tx-usecs`
  stays 0).
- Measured ~6 segments (~12–24 KB) per URB → roughly **48 KB in flight**,
  i.e. a ~210 µs completion round-trip budget to reach 1.8 Gbps.
- Receive is the opposite design: `RTL8152_MAX_RX 10` × 16 KB aggregation =
  **160 KB in flight**, plus GRO. That is the whole asymmetry.
- On this box the single `xhci_hcd` MSI-X vector lands on CPU1, which also
  runs every ACK: 80–100 % busy under TX load, 55–67 % of it softirq, while
  CPU0 sits around 50 %. There is no second queue to spread over (one RX
  queue), and QTS exposes no `cpufreq` or ASPM knobs (fixed-frequency SoC), so
  this is not a power-management artefact.

Run `--bidir` and the shape confirms itself: TX collapses to **1.14 Gbps**
while RX keeps **2.33 Gbps** — TX gives way first when the path is contested.

## TX is a function of free CPU on one core

The single most important thing measured, and the one that took the longest to
see because it makes every other number on this page conditional: **there is no
single TX figure for this box.** TX is what is left after whatever QTS happens to
be running shares CPU1, the core that owns the xHCI completion interrupt.

| box state | TX | RX |
| --- | --- | --- |
| quiet (1-min load ≈ 1.2, no daemon burning a core) | 1.53 – 1.94, median **1.82** | 2.45 – 2.48 |
| QTS network daemons active (`hal_daemon` 47 %, `ni_utils/API.pyc` 39 %, `manaRequest.cgi` 35 %; load 2 – 4) | **0.42 – 0.96** | 2.33 – 2.36 |

Same module, same peer, same MTU, same link (2500/full throughout). RX moves by
about 5 % between those two rows; TX loses half. That is the 4-slot / 160 KB
asymmetry showing up as a difference in latency tolerance: RX has 160 KB in
flight and can absorb a delayed completion, TX has ~48 KB and cannot.

It is not thermal: temperature was *falling* (72 → 61 °C on the SoC sensor, the
only one this box exposes — the dongle has none) while TX collapsed. It is not
the peer either — RX from that same peer stayed at 2.33+ Gbps in the contended
window.

So before tuning anything, look at `cut -d' ' -f1 /proc/loadavg` and at
`top`'s CPU1 column, and put the load average in the same table as the result. A
TX number measured on a working NAS is not comparable to one measured on an idle
one, and the difference is larger than every knob in the next section.

## When TX stops entirely

On the same box, after a day of live module swaps, TX went from slow to **dead**:
`tx_bytes` frozen at a constant value, `iperf3` hanging in `write()` with no
output, `ping -I 10.0.1.101 <peer>` returning 100 % loss — while

```
carrier = 1     speed = 2500    duplex = full    operstate = up
```

and `dmesg` showed **nothing**: no xHCI error, no r8152 error, and no
`NETDEV WATCHDOG` tx timeout. The stack believed the interface was fine.

- Three minutes of idle did not fix it (so: not a rate limiter, not heat).
- `rmmod r8152 && insmod …/r8152.ko` fixed it *instantly* (TX resumed, first run
  0.36 Gbps climbing to 1.29) — and it stalled again within about a minute.
- Only a reboot returned the box to the quiet-box numbers.

Checklist when TX is dead but the link says 2500/full:

```sh
a=$(cat /sys/class/net/eth2/statistics/tx_bytes); sleep 3
b=$(cat /sys/class/net/eth2/statistics/tx_bytes); echo "tx moved: $((b-a))B"
ping -c 3 -W 2 -I 10.0.1.101 10.0.1.20 | tail -2   # bound to the NIC's own address
```

`carrier`, `operstate` and `speed` are all read from driver state the chip may
not have been asked about recently — they are not evidence that the data path
works. A bound ping and a `tx_bytes` delta are.

## The fixes the internet agrees on, checked against this box

Two failure reports dominate this chip family, and both have an agreed cure.
Both were looked for here, and neither applies to this host — recorded because
they are the first things a search will suggest, and because one of them is a
very close look-alike of the dead-TX state above.

**`Tx status -71` / `-2`, transmit stops until the link is reset → `USB_QUIRK_NO_LPM`.**
The Arch Wiki section *Realtek RTL8153 Tx timeout* says adapters with this
controller “will often hang and stop transmit until its link is reset”, with
`Tx status -2` or `Tx status -71` in the log, and that this “can be fixed by
setting `USB_QUIRK_NO_LPM`” — at boot with `usbcore.quirks=<vid>:<pid>:k`, or
immediately with `echo <vid>:<pid>:k > /sys/module/usbcore/parameters/quirks`.
An OpenWrt thread on exactly this symptom on an x86_64 router (`Tx status -71`
repeating until the adapter is replugged) has that quirk as its accepted answer,
together with `usbcore.autosuspend=-1` and the offloads switched off; the
underlying report is kernel bugzilla 198931.

Measured on this box:

```
dmesg | grep -i lpm          -> [6.193882] usb usb2: We don't know the algorithms
                                  for LPM for this host, disabling LPM.
/sys/bus/usb/devices/2-4/power/           -> does not exist
/sys/module/usbcore/parameters/autosuspend -> not exported
/sys/module/usbcore/parameters/quirks      -> empty
dmesg | grep -ciE 'tx status'             -> 0
dmesg | grep -ciE 'NETDEV WATCHDOG'       -> 0
ethtool --show-eee eth2 -> EEE status: enabled - inactive; Tx LPI: disabled;
                           supported/advertised: 100baseT/Full 1000baseT/Full
```

So the quirk has nothing to do: this SoC's xHCI host disables LPM at boot, which
is the thing `NO_LPM` asks for. There is no autosuspend to disable either — USB
runtime PM is not built (no `power/` directory, no `autosuspend` parameter), and
the command line carries no `usbcore.*` options. And the low-power idle that
would actually stall a link, EEE's Tx LPI, is disabled and not even advertised at
2500 Mb/s (EEE here tops out at 1000). The dead-TX state above therefore looks
like that family and is not in it: it emits neither of the two log lines the cure
is keyed on. If a box *does* have LPM or autosuspend enabled, both are still
reachable from a package — `power/control` written to `on` takes effect at once,
but a quirk is matched at probe time, so it needs the device re-enumerated
(unbind/bind or a reboot), and on QTS a rebind also drops the interface and wakes
`net_event_setup.sh` and the HAL, which is its own source of noise.

**The PCIe complaints are a different driver.** The recurring “Realtek 2.5 GbE
under load” reports concern RTL8125/RTL8126 (and the newer 10 GbE part) on PCIe,
driven by `r8125`/`r8126`, where the usual suspects are PCIe ASPM, PHY-level EEE
and vendor driver quality. None of that reaches a USB device: the power path
above the chip is the xHCI link, which is the LPM switch already disabled here.
The two families' fixes get mixed together freely in search results, and only one
of them is even expressible on this hardware — so when reading a Realtek NIC
report, the first question is what transport it is about, and the second is
whether the reporter's log actually shows the error line the fix answers. One
detail from the OpenWrt bug does carry over, though: its watchdog message reads
`CPU: 1: transmit queue 0 timed out` — one queue, one CPU, which is the shape
this document spends the rest of its pages measuring.

## What moves the number, and what does not

| change | TX | verdict |
| --- | --- | --- |
| baseline, 8 repeats | 1.53 – 1.94 | median 1.82 **on a quiet box**; the spread is the box, not the driver |
| `ethtool -K eth2 tso off gso off` | **1.21** | TSO is engaged and carrying the load; ~1 packet per URB without it. Never disable offloads to "debug" this |
| MTU 9000 | **1.73** | worse on TX: TSO stops segmenting (`tx_packets` ≈ `tx_submit`), CPU1 hits **99.8 %**. RX is *best* at 9000 (2.48) |
| MTU 1500 | 1.88 | no better than 4074 |
| RPS → cpu0 + `netdev_max_backlog 4096` + `rps_flow_cnt` | 1.84 / 1.94 | within noise. It does **not** regress RX (2.45 → 2.45), so it is safe, but it does not fix TX here |
| `-Z` zero-copy, `-N`, `-l 1M`, `-w 8M`, `-P 4`, `-A 0` | 1.52 – 1.84 | no effect or worse; the socket layer is not the constraint |
| `ethtool -G eth2 rx 512`, `ethtool -C eth2 rx-usecs 100` | 1.69 | accepted by the driver, no throughput change |
| IRQ affinity (`smp_affinity` 1 / 2 / 3) | — | no measurable change **in the quiet window** — and QTS rewrites the value on the next link event, so re-read it before believing any affinity experiment (see hygiene below) |
| `ip route`, qdisc, `tcp_wmem`/`rmem_max` | — | 4 MB buffers and 16 MB `tcp_wmem` max already exceed what is in flight |

Two things worth repeating because they look like the answer and are not:
jumbo frames **hurt** TX on this chip/driver combination (they take TSO out of
the picture), and TX's run-to-run spread is larger than most tuning effects —
any measurement under three runs is measuring noise.

## The obvious lever, measured, and rejected

`RTL8152_MAX_TX 4 → 8` doubles the in-flight window for `4 × agg_buf_sz` = 64 KB
of buffers (the per-slot buffer is allocated whether or not the scatter-gather
path uses it, so 8 slots costs 64 KB on a 1 GB box). It is the change the
mechanism above points at, it compiled for all eight matrix rows then in the
matrix (the `armv7-32k` row was cut later and that branch was never rebuilt for
it), and it is
carried as the registered local fix `tx-pipeline-depth-8` on branch
`exp/tx-pipeline-depth` — **not merged, not in any release.**

Six interleaved runs on the TS-431P, each with its own CPU covariate measured
across the run itself (`A` = shipped 4 slots, `B` = 8 slots):

| run | module | TX | cpu1 busy | softirq on cpu1 | load |
| --- | --- | --- | --- | --- | --- |
| A.r1 | 4 slots | 1.28 | 99 % | 71 % | 2.65 |
| B.r1 | 8 slots | 1.31 | 99 % | 81 % | 3.02 |
| A.r2 | 4 slots | 1.24 | 99 % | 73 % | 4.10 |
| B.r2 | 8 slots | 1.32 | 99 % | 79 % | 4.02 |
| B.first (reversed) | 8 slots | 1.29 | 99 % | 70 % | 3.70 |
| A.second (reversed) | 4 slots | 1.31 | 99 % | 79 % | 3.97 |

4 slots: 1.28 / 1.24 / 1.31. 8 slots: 1.31 / 1.32 / 1.29. **The difference is
+0.03 Gbps, inside the 4-slot arm's own spread (1.24 – 1.31)**, and the reversed
order shows no position effect. Rejected: doubling the pipeline buys nothing,
because `cpu1` is at **99 % in every single run** — the URB completion path is
already using the whole core, so there is no latency left to hide behind more
slots. Deeper queuing helps a path that is *waiting*; this one is busy.

That also closes the earlier confusion. The first attempt at this A/B (before the
covariate existed) looked like 0.68 vs 0.60 Gbps "much worse", then "no worse",
and was thrown away both times because the arms were not comparable. The fix was
not to measure more carefully after the swap but to stop treating the box's
state as something you can wait out: interleave the arms so any leftover
disturbance hits both, and log `cpu1` busy% per run so a number that was taken in
a storm can be identified as one. `scripts`-side, that is the whole trick:
`/proc/stat` before and after each individual run, not `uptime`-level averages.

## The scatter-gather lever: writable, gated, and fatal on the old kernels

`tp->sg_use` selects a different transmit path, which makes it the only knob that
changes *what* the one busy thread has to do rather than how much of it it gets.
With it set, `r8152_tx_agg_sg_fill()` builds each outgoing URB as a scatter-gather
list — up to `RTL_MAX_SG_NUM` = `MAX_SKB_FRAGS + 1` = 18 entries, the table written
into the same `agg->head` buffer the copy path uses for data — instead of copying
the skb into that buffer; `set_tx_qlen()` raises the pipeline from
`RTL8152_MAX_TX` (4) to 18. And it is coupled to the stack through
`rtl_gso_check()`:

```c
	if (tp->sg_use)
		return true;
	else if ((skb->len + tp->tx_desc.size) <= agg_buf_sz)
		return true;
```

Without SG, the stack may only hand over a GSO skb that fits in **one aggregation
buffer**. So `agg_buf_sz` constrains this box twice on the old kernels — the buffer
per submission and the admission test for TSO — which is the strongest argument in
this document for why a bigger `agg_buf_sz` is the change that would matter.

**The compile-time answer.** The auto-enable in probe is guarded:

```c
#if LINUX_VERSION_CODE >= KERNEL_VERSION(5,2,3)
	if (usb_device_no_sg_constraint(udev) && !rtl_hc_support_sg(udev))
		tp->sg_use = true;
#endif
```

so on `4.2.8` and `4.14` — every armv7 row and both old arm64 rows — it is compiled
out and `sg_use` starts 0; the `5.10` and `6.6` rows can take the SG path. One
source tree, two transmit behaviours, differing by kernel: a TX number measured on
one row says nothing about another row's path, and `vermagic` will not tell you
which you have.

**The runtime answer, measured.** The flag is exposed with no version guard at
`/sys/class/net/<if>/rtl_adv/sg_en` (`DEVICE_ATTR_RW`, group `rtl_adv`, alongside
`rx_copybreak`, `tx_copybreak`, `fc_pause_on/off`, `temperature`). On this box it
reads `disable`. Writing `enable` **passes its gate** — the AL212 xHCI reports no
SG support, which is what `!rtl_hc_support_sg()` wants — and reads back `enable`.
Within seconds:

```
WARNING: CPU: 1 ... net/sched/sch_generic.c:328 dev_watchdog
NETDEV WATCHDOG: eth2 (r8152): transmit queue 0 timed out
r8152 2-4:1.0 eth2: Tx timeout: back/submit = 7606138/7606141, tx queue = 0   (×5, every 5 s)
xhci_hcd 0001:01:00.0: xHCI host not responding to stop endpoint command
usb 2-4: USB disconnect, device number 2
```

Three URBs were never submitted, the queue never drained, the host controller then
stopped answering its own endpoint command, and the device left the bus: `eth2`
stopped existing. These are the first `NETDEV WATCHDOG` and `Tx timeout` lines this
box has ever produced, and the only thing that produced them was that write. A
`remove` of the xHCI PCI device plus `/sys/bus/pci/rescan` rebuilt the controller
and both USB buses, but the NIC's link did not retrain; a reboot was required, and
after it the released payload came up by itself at 363 s and measured 1.57 Gbps
again. The `#if` is load-bearing, and the sysfs gate is not a safety net for it:
the gate inspects the device and the host controller, never the kernel version.

Two details that will mislead whoever tries this next. `ethtool -k` reports
`scatter-gather: on` in **both** states, because that bit is `NETIF_F_SG` in
`netdev->features`, set unconditionally at probe and unrelated to `tp->sg_use` —
so "check whether SG is on" on this driver returns a yes that means nothing. And
`sg_en_store()` returns success for a write whose conditions failed, falling
through both branches, so the file has to be read back to know anything.
`tx_copybreak` (256 here) is inert on a kernel without SG: it feeds
`rtl_skb_check()`, which is reachable only from the SG fill path.

The A/B itself never completed: one clean arm at `sg=disable` gave 1.32 Gbps, the
usual number for a loaded box, and the first `sg=enable` arm ended in the trace
above instead of a measurement.

## Moving the application off that core does not help either

If cpu1 were saturated because the sender's own work competed with the interrupt
work, `taskset` would fix it. It does not (`irq230/smp_affinity = 2`, i.e. QTS has
already put the xHCI vector on cpu1 alone):

| placement of the iperf3 sender | TX | softirq share of cpu1 |
| --- | --- | --- |
| unpinned, 3 runs | 1.33 / 1.32 / 1.30 | 69 – 78 % |
| `taskset -c 0`, 3 runs | 1.34 / 1.34 / 1.32 | **98 %** |
| `taskset -c 1`, 1 run | 1.27 | 63 % |

The covariate did exactly what it was built to do: pinning to cpu0 pushed the
softirq share of cpu1 up to 98 % — that core was reduced to *nothing but* USB
completion work — and throughput still did not move. Being on the same core as
the softirq costs about 4 % (1.27). So the ceiling is the cost of the completion
path itself on one core of this SoC, not contention for it.

## Every arrangement of cores lands in the same place

The box is an Annapurna **AL212** — QTS's own `/proc/cpuinfo` calls it “Alpine
AL212 Dual-core ARM Cortex-A15 CPU @ 1.70 GHz” (`CPU part 0xc0f`). The kernel
enumerates four CPUs (`possible = present = 0-3`) while QTS runs `online = 0-1`,
`offline = 2-3`. From inside QTS you cannot tell what those two extra CPUs are:
the device tree gives no pairing (`thread_siblings_list` for cpu0 and cpu1
reports only the CPU itself), so they are either the SMT siblings of the two
active cores or two cores QTS switched off. **They are not reachable** — writing
`1` to `/sys/devices/system/cpu/cpu2/online` gives *Permission denied* as root
(this kernel refuses CPU hotplug), and `taskset -c 2` therefore fails outright.

So the question is only which arrangement of the two usable threads to run, and
every one of them lands in the same place:

| configuration | TX | which thread ran the softirq |
| --- | --- | --- |
| unpinned | 1.32 / 1.32 | thread 1, 99 % busy |
| `taskset -c 0` (app off the IRQ thread) | 1.33 | thread 1, 99 %, **98 % softirq** |
| `taskset -c 1` (app on the IRQ thread) | 1.28 / 1.29 | thread 1, 100 % |
| `smp_affinity = 3` (vector may use both) | 1.27 / 1.29 | **thread 0**, 99 %, 74 % softirq |
| back to QTS's `smp_affinity = 2` | 1.33 | thread 1, 99 %, 86 % softirq |

Widening the vector's affinity does not spread anything: the kernel moves the
whole job to whichever thread it picks (here cpu0, and TX followed it down to
1.27), because one network queue means one softirq context. This is a
**single-threaded** ceiling of roughly 1.3–1.9 Gbps depending on what else is
running, and the box's second thread has nothing to do with it.

(For completeness, there is no second queue to spread to either:
`ethtool -l eth2` answers *Cannot get device channel parameters: Operation not
supported* — the driver implements no channel concept at all — and
`/proc/interrupts` shows exactly one `xhci_hcd` MSI-X vector for the whole
controller.)


## What would actually have to change

Everything cheap has been measured, and none of it moves TX: queue depth, TSO
(which must stay on), MTU both ways, ring size, coalescing, socket buffers,
parallel streams, zero-copy, RPS, thread placement, IRQ affinity. Two structural
notes for anyone tempted to try more:

- **This drop has no module parameters at all** (no `module_param` in `r8152.c`),
  so `agg_buf_sz` — which sets RX aggregation and, when scatter-gather is off,
  `tx_qlen` — is compile-time. There is nothing to tune at `insmod` time.
- With `sg_use` on (the default), `set_tx_qlen()` returns `RTL_MAX_SG_NUM` =
  `MAX_SKB_FRAGS + 1`, so the TX queue-stop threshold is page-size dependent
  (17/16 frags on the 4 KB / 32 KB arm families). It is 18, while the measured
  ~6 segments per URB means it is not the binding limit here.

The lever that the numbers actually point at is **fewer, larger completions** —
the run measured ~11.7 KB per URB at ~16.5 k URB completions/s, and doubling the
slots left bytes-per-URB unchanged while the completion *rate* fell to ~7.2 k/s.
Getting more bytes into each URB would cut the per-byte cost of the thing that is
already at 98 % of a core. That is a device-side/`agg_buf_sz`-scale change, not a
queue-depth change, and it has not been tested — it is the one follow-up worth a
device session if anyone wants more than ~1.8 Gbps TX out of an RTL8156 on a
two-core box. Otherwise: RX at 2.45 Gbps and TX at 1.5–1.9 Gbps is what this box
does, and a faster box is the fix.

## Reproducing this

```sh
# on the NAS, three runs minimum per configuration
iperf3 -c 10.0.1.20 -B 10.0.1.101 -t 8 -f g              # TX
iperf3 -c 10.0.1.20 -B 10.0.1.101 -t 8 -f g -R           # RX
iperf3 -c 10.0.1.20 -B 10.0.1.101 -t 8 -f g --bidir      # contested

# the three counters that tell you which layer is limiting you
ethtool -S eth2 | grep -E 'tx_packets|tx_submit|rx_packets'      # pkts per URB
grep xhci /proc/interrupts | cut -d: -f1                         # the vector
cat /proc/interrupts                             # delta across the run window
```

Busybox/toolbox gaps on this box, all of them discovered by a script that worked
everywhere else: **`timeout` does not exist** (so `timeout 8 ethtool -S eth2`
prints nothing and looks exactly like a hung `ethtool` — it was `timeout` that
was missing); `awk` has no `strtonum` and rejects a ternary whose branch is a
string concatenation (`(v==""?"x":v" Gbps")` → *Unexpected token*, so a
measurement printed as `FAILED` that had actually succeeded); there is no `ss`,
no `tcpdump`, no `modinfo` and no `strings`; `getconf` is missing (page size
comes from `/proc/self/smaps`); and busybox `ping`'s "N packets transmitted, N
packets received, X% packet loss" line has the percentage nowhere near field 6 —
parsing `$6` there yields the literal `received,`, which is how a health check
went permanently red. When driving these over `ssh` from PowerShell,
single-quote the remote command: `awk '{print $1}'` and `tr -d '\r'` both get
mangled otherwise (the latter silently deleted every literal `r` from a script).

## Measurement hygiene on QTS, or the box lies

Everything below produced a completely believable, completely wrong measurement
on this box:

- **Swapping the driver live makes QTS re-detect the network.** `rmmod r8152`
  followed by `insmod` fires `net_event_setup.sh rename_trct_nic()`,
  `network.sh get_mirrored_port`, `hal_dev_pos --scan_all_nics` and the
  `ni_utils/API.pyc` RPC loop. That storm alone took measured TX from 1.8 Gbps to
  **0.12 Gbps** with CPU0 pinned and retransmits appearing. So log the load
  average with every run and treat a 2-core box at load 4 as not-measurable; this
  is also why the QPKG's `stop` keeps the driver loaded rather than unloading it.
- **QTS owns IRQ affinity.** After a link event,
  `/etc/init.d/init_platform.sh set_smp_affinity` runs and rewrites
  `/proc/irq/<n>/smp_affinity` to QTS's own choice (the xHCI vector ends up on
  CPU1). A hand-set affinity does not survive a driver reload or an interface
  flap, so re-read it after every change instead of assuming it persisted — and
  do not describe the value you set as "restored" without reading it back. (This
  one cost a wrong conclusion earlier in the same session, which is why it is
  written twice.)
- **State accumulated by a day of swapping does not unwind.** After enough live
  reloads the TX path went dead (previous section) and only a reboot returned the
  quiet-box numbers. A hand-added address (`ip addr add`) is not persistent, so
  note what you added before you reboot — otherwise a reboot fixes the device and
  loses your test address in the same act.
- **Nothing else using the box is free.** A QTS management CGI burning 35 % of
  one core moved TX by 2×. On a 2-core NAS, "the network is slow" is usually a
  CPU argument, and the argument is about one specific core.
