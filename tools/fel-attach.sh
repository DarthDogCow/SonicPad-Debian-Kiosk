#!/bin/bash
# fel-attach.sh - keep the Sonic Pad (Allwinner FEL, USB 1f3a:efe8) passed
# through to a libvirt VM, re-attaching it every time it re-enumerates
# (PhoenixSuit resets the device mid-flash; SPICE redirect doesn't follow).
#
# Usage: ./fel-attach.sh <libvirt-domain>     (Ctrl-C to stop)
# Needs: libvirt group membership (qemu:///system), lsusb.
#
# Start it before putting the Pad into burning mode, with PhoenixSuit already
# running in the Windows VM. Don't also use SPICE "Redirect USB device".

DOM="${1:?usage: fel-attach.sh <libvirt-domain>}"
VID=1f3a
PID=efe8
export LIBVIRT_DEFAULT_URI=qemu:///system

xml() {  # $1=bus $2=device (decimal)
    printf "<hostdev mode='subsystem' type='usb' managed='yes'><source><address bus='%d' device='%d'/></source></hostdev>\n" "$1" "$2"
}

TMP="$(mktemp)"
trap 'rm -f "$TMP"' EXIT
cur=""

echo "$(date +%T) watching for ${VID}:${PID} -> ${DOM}"
while true; do
    # "Bus 003 Device 014: ID 1f3a:efe8 ..." -> "3 14"
    now="$(lsusb -d "${VID}:${PID}" | awk 'NR==1{gsub(":","",$4); print $2+0, $4+0}')"
    if [ "$now" != "$cur" ]; then
        if [ -n "$cur" ]; then
            # Old instance gone (or replaced): drop it from the VM
            xml $cur > "$TMP"
            virsh detach-device "$DOM" "$TMP" --live >/dev/null 2>&1 \
                && echo "$(date +%T) detached bus/dev $cur"
        fi
        if [ -n "$now" ]; then
            xml $now > "$TMP"
            if virsh attach-device "$DOM" "$TMP" --live >/dev/null 2>&1; then
                echo "$(date +%T) attached bus/dev $now"
            else
                echo "$(date +%T) ATTACH FAILED bus/dev $now:"
                virsh attach-device "$DOM" "$TMP" --live 2>&1 | sed 's/^/    /'
            fi
        else
            echo "$(date +%T) device gone"
        fi
        cur="$now"
    fi
    sleep 0.2
done
