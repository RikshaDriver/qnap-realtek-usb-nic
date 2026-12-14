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
# Kernel selection: /lib/modules is read-only on QTS (squashfs root), so the
# module is insmod'ed from the QPKG dir - modules/<uname -r>/r8152.ko - and
# "kernel is the key": one generic package, one directory per kernel build.
# A kernel we have no build for, or a vermagic mismatch, is a WARN + keep the
# stock driver, never a failed boot. Busybox-sh safe (armv7 units have no
# bash, no modinfo guarantee).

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

load_ours() {
    krel=$(uname -r)
    ko="$QPKG_ROOT/modules/$krel/r8152.ko"
    if [ ! -f "$ko" ]; then
        log "no r8152 build for kernel '$krel' (have: $(ls "$QPKG_ROOT/modules" 2>/dev/null | tr '\n' ' ')). Stock driver untouched."
        return 0
    fi
    vm=$(ko_field "$ko" vermagic)
    case "$vm" in
        "$krel "*) : ;;
        "") log "WARNING: cannot read vermagic of $ko - refusing to load"; return 0 ;;
        *)  log "WARNING: module vermagic '$vm' != running '$krel' - refusing to load, stock driver stays"; return 0 ;;
    esac
    want_sv=$(ko_field "$ko" srcversion)
    if [ -n "$want_sv" ] && [ "$(loaded_srcversion)" = "$want_sv" ]; then
        log "our r8152 (srcversion $want_sv) is already loaded"
        return 0
    fi
    # Keep a pristine copy of the stock module before we touch anything.
    stock=$(stock_ko_path)
    if [ -n "$stock" ]; then
        bk="$QPKG_ROOT/backup/$krel/r8152.ko"
        mkdir -p "$QPKG_ROOT/backup/$krel" 2>/dev/null \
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
            log "loaded our r8152 for $krel (srcversion $want_sv) from $ko"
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
        krel=$(uname -r)
        ko="$QPKG_ROOT/modules/$krel/r8152.ko"
        echo "kernel:    $krel"
        echo "our build: ${ko}: $([ -f "$ko" ] && echo present || echo missing)"
        echo "loaded:    r8152 srcversion $(loaded_srcversion || echo none)"
        [ -f "$ko" ] && echo "file:      srcversion $(ko_field "$ko" srcversion), vermagic $(ko_field "$ko" vermagic)"
        ;;
    remove)
        krel=$(uname -r)
        ko="$QPKG_ROOT/modules/$krel/r8152.ko"
        if [ -f "$ko" ] && [ -n "$(loaded_srcversion)" ] \
           && [ "$(loaded_srcversion)" = "$(ko_field "$ko" srcversion)" ]; then
            rmmod r8152 2>/dev/null && log "our r8152 unloaded" || log "could not unload (in use?) - leaving"
        fi
        bk="$QPKG_ROOT/backup/$krel/r8152.ko"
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
