#!/bin/sh
# RealtekUSBNIC.sh - QTS service script (installed as <QPKG_DIR>/RealtekUSBNIC.sh,
# linked to /etc/init.d/ + rcS.d/QS101RealtekUSBNIC by qinstall).
#
# Contract (qinstall.sh, QDK 2.5.4):
#   start   boot/App Center/enable   - must honour the Enable flag itself
#   stop    shutdown/disable         - MUST NOT kill a carrying network: we
#                                      deliberately keep the driver loaded
#   remove  uninstall (after stop)   - restore stock module, drop udev rule
#
# Which build is ours: /lib/modules is read-only on QTS (squashfs root), so the
# module is insmod'ed from the QPKG dir - modules/<uname -r>/<abiKey>/r8152.ko.
# The kernelrelease alone is not enough: one release carries several ABIs (4.2.8
# armv7 exists with 4 KB and 32 KB kernel pages, 4.2.8 arm64 with 4 KB and 64 KB)
# and vermagic encodes neither the arch nor the page size. abiKey is therefore
# `<uname -m normalised>-<kernel page size>k` - armv7-4k, aarch64-64k, x86_64-4k -
# the same string scripts/abi.py pins in matrix.json and scripts/qpkg-build.sh
# puts in the path, and the build's own build-info.json is cross-checked against
# it before insmod.
# A kernel we have no build for, an ABI that does not match the payload, a
# vermagic mismatch, or a config-sensitive symbol this kernel does not export is
# a WARN + keep the stock driver, never a failed boot and never a dropped NIC.
# Busybox-sh safe (armv7 units have no bash, no modinfo guarantee, no getconf).

KREL=$(uname -r)

CONF=/etc/config/qpkg.conf
NAME=RealtekUSBNIC
QPKG_ROOT=$(/sbin/getcfg "$NAME" Install_Path -f "$CONF" 2>/dev/null)
# Direct invocation fallback (and pre-registration robustness).
[ -n "$QPKG_ROOT" ] && [ -d "$QPKG_ROOT" ] || QPKG_ROOT=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
export QNAP_QPKG=$NAME
LOG="$QPKG_ROOT/RealtekUSBNIC.log"
RULES_FILE=50-usb-realtek-net.rules

log() {
    printf '%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" >> "$LOG" 2>/dev/null
    echo "$NAME: $*"
}

ko_field() { # <ko-file> <field> -> value from embedded .modinfo
    # modinfo exists on x86 QTS but not reliably on busybox armv7; fall back
    # to a strings scan (the .modinfo section stores these as plain text).
    if command -v modinfo >/dev/null 2>&1; then
        modinfo -F "$2" "$1" 2>/dev/null | head -n1
        return 0
    fi
    if command -v strings >/dev/null 2>&1; then
        strings "$1" 2>/dev/null | sed -n "s/^$2=//p" | head -n1
        return 0
    fi
    tr -c '[:print:]' '\n' < "$1" 2>/dev/null | sed -n "s/^$2=//p" | head -n1
}

loaded_srcversion() { cat /sys/module/r8152/srcversion 2>/dev/null; }

stock_ko_path() {
    find "/lib/modules/$(uname -r)" -name 'r8152.ko*' 2>/dev/null | head -n1
}

# Pre-flight on config-sensitive symbols. What a kernel exports is decided by
# its .config, and a QTS kernel is built without CONFIG_MODVERSIONS, so a
# module linked against a GPL config that disagrees with the device gets no
# warning until insmod - by which time the stock driver has already been
# rmmod'ed and the NIC has dropped for a second. These are the symbols that can
# differ between two kernels sharing one vermagic (the vermagic case below
# stays the arch/SMP/PREEMPT gate); anything uncheckable is skipped, never
# treated as missing.
# Why: under CONFIG_HIGHMEM=y page_address() is a function exported from
# mm/highmem.c, under =n it is a macro - and page_address is exactly what
# killed the r14 build on a TS-431P: "r8152: Unknown symbol page_address (err 0)".
RISKY_SYMBOLS="page_address kmap_high kunmap_high totalhigh_pages flush_all_zero_pkmaps"

ko_has_symbol() { # <ko-file> <symbol> -> 0 when the module holds that name
    # An undefined reference to a kernel function sits in .strtab as a string
    # of its own. nm/modinfo are not guaranteed on busybox; strings usually is.
    if command -v strings >/dev/null 2>&1; then
        strings "$1" 2>/dev/null | grep -qx "$2"
    else
        tr -c '[:print:]' '\n' < "$1" 2>/dev/null | grep -qx "$2"
    fi
}

kallsyms_usable() { [ -r /proc/kallsyms ] && grep -qw printk /proc/kallsyms 2>/dev/null; }

missing_symbols() { # <ko-file> -> one per line; empty when all resolve or unknown
    kallsyms_usable || return 0
    for s in $RISKY_SYMBOLS; do
        ko_has_symbol "$1" "$s" || continue
        grep -qw "$s" /proc/kallsyms 2>/dev/null || echo "$s"
    done
}

# --- the box's own ABI key -------------------------------------------------
# Same derivation as scripts/abi.py, which builds enforce at image-bake time.
# Page size cannot come from getconf (absent on QTS busybox, measured on the
# TS-431P) so it comes from KernelPageSize in /proc/self/smaps - QNAP's own
# documented probe. If that read fails the key stays empty and the loader will
# only accept an unambiguous single build for this kernelrelease.
abi_arch=""
abi_pages=""
abi_key=""
abi_note=""
# Overridable so scripts/test-loader-selection.sh can feed it a synthetic page
# size; on a NAS it is always /proc/self/smaps.
SMAPS_PROBE="${SMAPS_PROBE:-/proc/self/smaps}"
abi_probe() {
    abi_arch=$(uname -m)
    case "$abi_arch" in
        armv7l|armv7|armhf|arm) abi_arch=armv7 ;;
        aarch64|arm64)          abi_arch=aarch64 ;;
        x86_64|amd64)           abi_arch=x86_64 ;;
    esac
    abi_pages=$(awk '/^KernelPageSize:/{print $2; exit}' "$SMAPS_PROBE" 2>/dev/null)
    case "$abi_pages" in
        4|16|32|64) abi_key="${abi_arch}-${abi_pages}k" ;;
        *) abi_pages=""; abi_key=""; abi_note="(page size unknown: no KernelPageSize in /proc/self/smaps) " ;;
    esac
}
abi_probe

buildinfo_key() { # <dir> -> abiKey recorded next to the .ko, empty if absent
    [ -f "$1/build-info.json" ] || return 0
    sed -n 's/.*"abiKey"[ ]*:[ ]*"\([^"]*\)".*/\1/p' "$1/build-info.json" 2>/dev/null | head -n1
}

have_builds() { # -> abiKey directory names for this kernelrelease, or none
    have=$( cd "$QPKG_ROOT/modules/$KREL" 2>/dev/null && ls 2>/dev/null | tr '\n' ' ' )
    [ -n "$have" ] || have=none
    printf '%s' "$have"
}

pick_ko() { # -> $ko = the build for this box, empty if there is none
    ko=""
    if [ -n "$abi_key" ]; then
        if [ -f "$QPKG_ROOT/modules/$KREL/$abi_key/r8152.ko" ]; then
            ko="$QPKG_ROOT/modules/$KREL/$abi_key/r8152.ko"
            return 0
        fi
    else
        # No page size: accept the build for this kernel only if there is
        # exactly one, otherwise any choice is a coin toss on skb layout.
        n=$( ( cd "$QPKG_ROOT/modules/$KREL" 2>/dev/null && ls -d */ 2>/dev/null) | wc -l)
        if [ "$n" = "1" ]; then
            d=$( ( cd "$QPKG_ROOT/modules/$KREL" 2>/dev/null && ls -d */ 2>/dev/null) | head -n1 | sed 's,/$,,')
            [ -n "$d" ] && [ -f "$QPKG_ROOT/modules/$KREL/$d/r8152.ko" ] \
                && ko="$QPKG_ROOT/modules/$KREL/$d/r8152.ko" && return 0
        fi
    fi
    # Pre-ABI payload layout (hand-dropped .ko, or a package older than this
    # script): one flat module per kernelrelease. Still gated below.
    if [ -f "$QPKG_ROOT/modules/$KREL/r8152.ko" ]; then
        ko="$QPKG_ROOT/modules/$KREL/r8152.ko"
        return 0
    fi
    ko=""
    return 0
}

load_ours() {
    pick_ko
    if [ -z "$ko" ]; then
        log "no r8152 build for this box: kernel '$KREL' abi '${abi_key:-unknown}' ${abi_note}(payload has: $(have_builds)). Stock driver untouched."
        return 0
    fi
    kodir=$(dirname "$ko")
    bkey=$(buildinfo_key "$kodir")
    if [ -n "$abi_key" ] && [ -n "$bkey" ] && [ "$bkey" != "$abi_key" ]; then
        log "WARNING: $kodir is built for abi '$bkey' but this kernel is '$abi_key' (arch or kernel page size differ; vermagic does not carry either) - refusing to load, stock driver stays"
        return 0
    fi
    if [ -z "$bkey" ]; then
        log "note: no build-info.json beside $ko, abi cross-check skipped (vermagic and symbol checks still run)"
    fi
    vm=$(ko_field "$ko" vermagic)
    case "$vm" in
        "$KREL "*) : ;;
        "") log "WARNING: cannot read vermagic of $ko - refusing to load"; return 0 ;;
        *)  log "WARNING: module vermagic '$vm' != running '$KREL' - refusing to load, stock driver stays"; return 0 ;;
    esac
    want_sv=$(ko_field "$ko" srcversion)
    if [ -n "$want_sv" ] && [ "$(loaded_srcversion)" = "$want_sv" ]; then
        log "our r8152 (srcversion $want_sv) is already loaded"
        return 0
    fi
    miss=$(missing_symbols "$ko")
    if [ -n "$miss" ]; then
        log "WARNING: this kernel does not export: $(echo $miss) - our build was made against a different kernel config; refusing to load, stock driver stays"
        return 0
    fi
    # Keep a pristine copy of the stock module before we touch anything.
    stock=$(stock_ko_path)
    if [ -n "$stock" ]; then
        bk="$QPKG_ROOT/backup/$KREL/r8152.ko"
        mkdir -p "$QPKG_ROOT/backup/$KREL" 2>/dev/null \
            && { [ -f "$bk" ] || cp "$stock" "$bk" 2>/dev/null || log "stock backup failed (continuing)"; }
    fi
    if [ -e /sys/module/r8152 ]; then
        if rmmod r8152 2>/dev/null; then
            log "unloaded previously loaded r8152"
        else
            log "a r8152 is loaded and in use - not forcing. Unplug Realtek NICs and 'sh $0 start', or reboot"
            return 0
        fi
    fi
    if insmod "$ko" 2>>"$LOG"; then
        if [ -n "$want_sv" ] && [ "$(loaded_srcversion)" = "$want_sv" ]; then
            log "loaded our r8152 for $KREL (srcversion $want_sv) from $ko"
        else
            log "insmod succeeded but srcversion is $(loaded_srcversion) (expected $want_sv)?"
        fi
    else
        log "insmod $ko failed; dmesg tail:"
        dmesg 2>/dev/null | tail -n 8 >> "$LOG" 2>/dev/null
        # give the stock driver its slot back if we removed one
        if [ -n "$stock" ]; then insmod "$stock" 2>/dev/null || true; fi
        return 0
    fi
    # udev rules for multi-config adapters: /etc is usually read-only; try and
    # skip silently (the driver itself still works for single-config devices).
    if [ -f "$QPKG_ROOT/$RULES_FILE" ] && [ -d /etc/udev/rules.d ] \
       && cp "$QPKG_ROOT/$RULES_FILE" /etc/udev/rules.d/ 2>/dev/null; then
        udevadm control --reload 2>/dev/null || udevadm trigger --subsystem-match=usb 2>/dev/null || true
        log "installed /etc/udev/rules.d/$RULES_FILE"
    fi
    depmod -a >/dev/null 2>&1 || true
    return 0
}

case "$1" in
    start)
        ENABLED=$(/sbin/getcfg "$NAME" Enable -u -d FALSE -f "$CONF" 2>/dev/null)
        if [ "$ENABLED" != "TRUE" ]; then
            echo "$NAME is disabled."
            exit 1
        fi
        load_ours
        ;;
    stop)
        # Deliberate: keep the driver loaded. r8152 may be carrying the
        # management network; rmmod at shutdown would drop it mid-boot-order.
        log "stop: driver left loaded by design"
        ;;
    restart)
        "$0" stop
        "$0" start
        ;;
    status)
        pick_ko
        echo "kernel:    $KREL"
        echo "abi:       ${abi_key:-unknown} (uname -m $(uname -m), page ${abi_pages:-?} kB)"
        echo "our build: ${ko:-none}: $([ -n "$ko" ] && [ -f "$ko" ] && echo present || echo missing)$([ -z "$ko" ] && echo " (payload has: $(have_builds))")"
        [ -n "$ko" ] && echo "abi in build: $(buildinfo_key "$(dirname "$ko")")"
        echo "loaded:    r8152 srcversion $(loaded_srcversion || echo none)"
        [ -n "$ko" ] && [ -f "$ko" ] && echo "file:      srcversion $(ko_field "$ko" srcversion), vermagic $(ko_field "$ko" vermagic)"
        if [ -n "$ko" ] && [ -f "$ko" ]; then
            miss=$(missing_symbols "$ko")
            if [ -n "$miss" ]; then
                echo "symbols:   this kernel does NOT export: $(echo $miss) -> insmod would fail"
            elif kallsyms_usable; then
                echo "symbols:   config-sensitive ones all exported by this kernel"
            else
                echo "symbols:   not checked (/proc/kallsyms unusable)"
            fi
        fi
        ;;
    remove)
        pick_ko
        if [ -n "$ko" ] && [ -f "$ko" ] && [ -n "$(loaded_srcversion)" ] \
           && [ "$(loaded_srcversion)" = "$(ko_field "$ko" srcversion)" ]; then
            rmmod r8152 2>/dev/null && log "our r8152 unloaded" || log "could not unload (in use?) - leaving"
        fi
        bk="$QPKG_ROOT/backup/$KREL/r8152.ko"
        stock=$(stock_ko_path)
        if [ -f "$bk" ] && [ -n "$stock" ] && [ ! -e /sys/module/r8152 ]; then
            if cmp -s "$bk" "$stock" 2>/dev/null; then
                log "stock module file already intact"
            elif cp "$bk" "$stock" 2>/dev/null; then
                log "restored stock $stock"
            else
                log "rootfs read-only or copy failed - stock file left as is"
            fi
            /sbin/modprobe r8152 2>/dev/null || insmod "$stock" 2>/dev/null || true
        elif [ ! -e /sys/module/r8152 ]; then
            /sbin/modprobe r8152 2>/dev/null || true
        fi
        rm -f "/etc/udev/rules.d/$RULES_FILE" 2>/dev/null || true
        log "removed"
        ;;
    *)
        echo "Usage: $0 {start|stop|restart|status|remove}"
        exit 1
        ;;
esac
exit 0
