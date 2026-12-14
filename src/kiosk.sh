#!/bin/bash
# kiosk.sh - turn the SonicPad-Debian rootfs into a Home Assistant kiosk.
#
# Runs INSIDE the build chroot as root, called from create_rootfs.sh in place
# of the install_services.sh step. That script did more than install Klipper -
# it also enabled the board services (fs expand, depmod, USB host, MMC LED) and
# compiled /bin/brightness - so section 0 below does those parts too.
#
#   cp -r scripts/resources/brightness "$ROOTFS_DIR/tmp/brightness"
#   cp kiosk.sh "$ROOTFS_DIR/tmp/kiosk.sh"
#   chroot "$ROOTFS_DIR" /usr/bin/env WIFI_SSID="$WIFI_SSID" WIFI_PSK="$WIFI_PSK" KIOSK_OSK="$KIOSK_OSK" KIOSK_URL="$KIOSK_URL" /bin/bash /tmp/kiosk.sh "$L_USERNAME"
#   rm -rf "$ROOTFS_DIR/tmp/kiosk.sh" "$ROOTFS_DIR/tmp/brightness"
#
# WIFI_SSID / WIFI_PSK are optional: if set (e.g. in src/.config), the image
# joins that network on first boot. If not, use Ethernet + nmtui.
#
# KIOSK_OSK=1 (optional) adds Openbox + Onboard on-screen keyboard, set to pop
# up only when a text field has focus. Can be switched off later in
# /etc/default/kiosk without rebuilding.
#
# After first boot, the URL and Chromium flags live in /etc/default/kiosk.
# Apply changes with: sudo systemctl restart kiosk

set -euo pipefail

KIOSK_USER="${1:?usage: kiosk.sh <username>}"
KIOSK_OSK="${KIOSK_OSK:-0}"
# Dashboard URL: KIOSK_URL from src/.config, else HA's default mDNS name
KIOSK_URL_DEFAULT="${KIOSK_URL:-http://homeassistant.local:8123/}"
SCREEN_W=1024
SCREEN_H=600
TIMEZONE="Europe/London"

export DEBIAN_FRONTEND=noninteractive

id "$KIOSK_USER" >/dev/null

# ---------------------------------------------------------------------------
# 0. Board bring-up - the non-Klipper half of upstream install_services.sh
# ---------------------------------------------------------------------------
# Write the whole file: debootstrap may leave it missing or carry the build
# host's copy, and a hosts file without localhost breaks things.
cat > /etc/hosts <<EOF
127.0.0.1	localhost
127.0.1.1	$(cat /etc/hostname)
::1		localhost ip6-localhost ip6-loopback
ff02::1		ip6-allnodes
ff02::2		ip6-allrouters
EOF

# depmod on boot, grow rootfs to fill p5 on first boot, MMC activity LED,
# CAM port as USB host. NOT upstream's display-sleep: it switches the backlight
# from X's DPMS state, but Chromium suspends the DPMS timer while video plays
# (a live camera card never blanked), and with DPMS disabled it switches the
# backlight off for good. Idle blanking is kiosk-idle.service (section 3).
for svc in depmod_boot:depmod_enable expandfs:expandfs_enable ledmmc:ledmmc_enable usbhost:usbhost_enable; do
    chmod +x "/usr/local/bin/${svc#*:}.sh"
    systemctl enable "${svc%%:*}.service"
done

# wpa_supplicant control socket for the netdev group (as upstream)
mkdir -p /etc/wpa_supplicant
echo 'ctrl_interface=DIR=/var/run/wpa_supplicant GROUP=netdev' > /etc/wpa_supplicant/wpa_supplicant.conf
usermod -aG netdev "$KIOSK_USER"

# Timezone
ln -sf "/usr/share/zoneinfo/${TIMEZONE}" /etc/localtime
echo "$TIMEZONE" > /etc/timezone

# Security + updates suites. debootstrap only configures "<codename> main
# contrib"; Chromium (and everything else) is patched via <codename>-security.
CODENAME="$(. /etc/os-release && echo "$VERSION_CODENAME")"
cat > /etc/apt/sources.list.d/debian-security-updates.list <<EOF
deb http://security.debian.org/debian-security ${CODENAME}-security main contrib
deb http://deb.debian.org/debian ${CODENAME}-updates main contrib
EOF
apt-get update
# Bring the base-stage packages up to the security versions. Keep any /etc
# files basefs already put in place.
apt-get -y -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold upgrade

# /bin/brightness (backlight level / on-off via /dev/disp). Compile with a
# temporary toolchain, then remove it again.
apt-get install -y --no-install-recommends gcc libc6-dev ca-certificates
if [ -f /tmp/brightness/brightness.c ]; then
    gcc -O2 -o /bin/brightness /tmp/brightness/brightness.c -I/tmp/brightness
    chmod 755 /bin/brightness
else
    echo "kiosk.sh: WARNING - /tmp/brightness/brightness.c missing, /bin/brightness not built"
fi
apt-get purge -y --autoremove gcc libc6-dev
update-ca-certificates

# ---------------------------------------------------------------------------
# 1. Keep docs, man pages and foreign locales off the eMMC
# ---------------------------------------------------------------------------
cat > /etc/dpkg/dpkg.cfg.d/01-nodoc <<'EOF'
path-exclude /usr/share/doc/*
path-include /usr/share/doc/*/copyright
path-exclude /usr/share/man/*
path-exclude /usr/share/info/*
path-exclude /usr/share/lintian/*
path-exclude /usr/share/locale/*
path-include /usr/share/locale/en*
path-include /usr/share/locale/locale.alias
EOF

# Purge what the base install already put there
rm -rf /usr/share/man/* /usr/share/info/* /usr/share/lintian/*
find /usr/share/doc -type f ! -name copyright -delete
find /usr/share/locale -mindepth 1 -maxdepth 1 ! -name 'en*' ! -name locale.alias -exec rm -rf {} +

# Never pull in Recommends/Suggests, now or later
cat > /etc/apt/apt.conf.d/99-no-recommends <<'EOF'
APT::Install-Recommends "false";
APT::Install-Suggests "false";
EOF

# ---------------------------------------------------------------------------
# 2. Display stack + browser
# ---------------------------------------------------------------------------
apt-get update
apt-get install -y \
    xserver-xorg-core \
    xserver-xorg-legacy \
    xserver-xorg-video-fbdev \
    xserver-xorg-input-libinput \
    xserver-xorg-input-evdev \
    xinit \
    x11-xserver-utils \
    chromium \
    chromium-sandbox \
    fonts-dejavu-core \
    python3-minimal
# python3-minimal: for kiosk-idle (also pulled in by Onboard when KIOSK_OSK=1)
# chromium-sandbox = setuid /usr/lib/chromium/chrome-sandbox. The vendor 4.9
# kernel has no CONFIG_NAMESPACES and no CONFIG_SECCOMP, so this setuid helper
# is the only sandbox Chromium can use (same setup that ran Chromium 120 on the
# old install). Only a Recommends of chromium <=153, dropped from 154 on.

# Optional on-screen keyboard. Non-fatal: if it fails, the kiosk still builds.
OSK_INSTALLED=0
if [ "$KIOSK_OSK" = 1 ]; then
    if apt-get install -y \
        openbox \
        onboard \
        gir1.2-atspi-2.0 \
        at-spi2-core \
        gsettings-desktop-schemas \
        dconf-gsettings-backend \
        dbus \
        dbus-x11; then
        # Defaults for every user: accessibility on (Onboard and Chromium both
        # check this), Onboard auto-shows on text focus, docked, kept on top.
        # Unknown keys are ignored by glib-compile-schemas (warning only).
        # gir1.2-atspi-2.0 is only a Recommends of onboard, but without it
        # Onboard logs "Atspi typelib missing, auto-show unavailable".
        cat > /usr/share/glib-2.0/schemas/90-kiosk-onboard.gschema.override <<'EOF'
[org.gnome.desktop.interface]
toolkit-accessibility=true

[org.onboard.auto-show]
enabled=true

[org.onboard.window]
docking-enabled=true
force-to-top=true
EOF
        # /usr/bin/glib-compile-schemas is in libglib2.0-bin, which nothing here
        # pulls in; libglib2.0-0 ships a private copy under /usr/lib/<triplet>/.
        GCS="$(command -v glib-compile-schemas || true)"
        if [ -z "$GCS" ]; then
            for f in /usr/lib/*/glib-2.0/glib-compile-schemas; do
                [ -x "$f" ] && GCS="$f" && break
            done
        fi
        if [ -n "$GCS" ]; then
            "$GCS" /usr/share/glib-2.0/schemas \
                || echo "kiosk.sh: WARNING - glib-compile-schemas failed; Onboard defaults not applied"
        else
            echo "kiosk.sh: WARNING - glib-compile-schemas not found; Onboard defaults not applied"
        fi

        # Openbox config for the kiosk session. With the keyboard, Chromium
        # can't be fullscreen: Openbox stacks a focused fullscreen window above
        # everything, including Onboard (a DOCK window in the ABOVE layer), and
        # Onboard never takes focus. A maximized, undecorated window stays in
        # the normal layer, and Openbox shrinks it to the work area, so the
        # page resizes above the docked keyboard instead of being covered.
        # No <keyboard> section = no key bindings (no Alt+F4 etc.).
        mkdir -p /etc/kiosk
        cat > /etc/kiosk/openbox-rc.xml <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<openbox_config xmlns="http://openbox.org/3.4/rc">
  <focus>
    <focusNew>yes</focusNew>
  </focus>
  <desktops>
    <number>1</number>
  </desktops>
  <mouse>
    <context name="Client">
      <mousebind button="Left" action="Press">
        <action name="Focus"/>
      </mousebind>
    </context>
  </mouse>
  <applications>
    <application class="Chromium" type="normal">
      <decor>no</decor>
      <maximized>yes</maximized>
    </application>
  </applications>
</openbox_config>
EOF
        OSK_INSTALLED=1
    else
        echo "kiosk.sh: WARNING - on-screen keyboard packages failed to install; continuing without"
    fi
fi

# Root-rights X wrapper, started from a systemd service (same model KlipperScreen
# used on this hardware, so it's known to work with the vendor kernel/fbdev)
cat > /etc/X11/Xwrapper.config <<'EOF'
allowed_users=anybody
needs_root_rights=yes
EOF

# fbdev config - identical to the one on the working Bullseye install.
# Only written if basefs didn't already supply /etc/X11/xorg.conf.
if [ ! -f /etc/X11/xorg.conf ]; then
    cat > /etc/X11/xorg.conf <<'EOF'
Section "Device"
        Identifier      "Allwinner R818 FBDEV"
        Driver          "fbdev"
        Option          "fbdev" "/dev/fb0"

        Option          "SwapbuffersWait" "true"
EndSection
EOF
fi

# Kernel modules the working install loads: PowerVR kernel side + display
# controller, and the XR819 WiFi stack. (Touch - gt9xxnew_ts - is built in.)
# Duplicates with basefs /etc/modules are harmless.
cat > /etc/modules-load.d/sonicpad.conf <<'EOF'
pvrsrvkm
dc_sunxi
xr819_mac
xr819_core
xr819_wlan
EOF

usermod -aG video,input,tty "$KIOSK_USER"

# ---------------------------------------------------------------------------
# 3. Kiosk config, session script and service
# ---------------------------------------------------------------------------
cat > /etc/default/kiosk <<EOF
# Home Assistant kiosk settings. Apply with: sudo systemctl restart kiosk
KIOSK_URL="${KIOSK_URL_DEFAULT}"
KIOSK_WIDTH=${SCREEN_W}
KIOSK_HEIGHT=${SCREEN_H}

# On-screen keyboard (Openbox + Onboard, pops up on text focus). 1=on, 0=off.
# Only works if the image was built with KIOSK_OSK=1.
KIOSK_OSK=${OSK_INSTALLED}

# Extra Chromium flags for tuning, e.g.:
#   --disable-gpu            no GPU driver anyway; may cut overhead
#   --force-device-scale-factor=1
#   --no-sandbox             ONLY if Chromium refuses to start with
#                            "No usable sandbox" (kernel has no namespaces or
#                            seccomp; the setuid chromium-sandbox helper should
#                            cover it). Acceptable for a single-URL LAN kiosk.
KIOSK_EXTRA_FLAGS="--enable-features=WebContentsForceDark"

# Idle blanking: backlight off after this many minutes without a touch, back on
# at the next touch (which is swallowed, so it doesn't press anything).
# 0 = never blank. Apply with: sudo systemctl restart kiosk-idle
KIOSK_BLANK_MINS=30
EOF

cat > /usr/local/bin/kiosk-session <<'EOF'
#!/bin/bash
# X client for the kiosk: started by xinit from kiosk.service
. /etc/default/kiosk

OSK=0
if [ "${KIOSK_OSK:-0}" = 1 ] && command -v onboard >/dev/null; then
    OSK=1
fi

# Onboard needs a session D-Bus (AT-SPI rides on it). No login session here,
# so start one and re-run this script inside it.
if [ "$OSK" = 1 ] && [ -z "${DBUS_SESSION_BUS_ADDRESS:-}" ]; then
    if command -v dbus-run-session >/dev/null; then
        exec dbus-run-session -- "$0" "$@"
    elif command -v dbus-launch >/dev/null; then
        exec dbus-launch --exit-with-session "$0" "$@"
    fi
fi

# Wait (max 90s) for NTP sync before loading the HTTPS URL. If the clock is
# still at its boot-time floor, Chromium shows ERR_CERT_DATE_INVALID and never
# retries. Proceed anyway after the timeout so an offline Pad still shows
# something.
for _ in $(seq 90); do
    [ -e /run/systemd/timesync/synchronized ] && break
    sleep 1
done

# X never blanks: idle blanking is kiosk-idle.service, which reads the
# touchscreen directly and switches the backlight (Chromium suspends X's DPMS
# timer while video plays, so DPMS can't be relied on).
xset s off
xset s noblank
xset -dpms

# Stop Chromium showing "restore pages?" after a power cut
PREFS="$HOME/.config/chromium/Default/Preferences"
if [ -f "$PREFS" ]; then
    sed -i 's/"exited_cleanly":false/"exited_cleanly":true/; s/"exit_type":"[^"]*"/"exit_type":"Normal"/' "$PREFS"
fi

OSK_FLAGS=""
if [ "$OSK" = 1 ]; then
    export GNOME_ACCESSIBILITY=1 ACCESSIBILITY_ENABLED=1
    # Window manager so tapping the keyboard doesn't steal focus from the field
    openbox --config-file /etc/kiosk/openbox-rc.xml &
    sleep 1
    onboard &
    # Chromium only reports text-field focus to AT-SPI with this
    OSK_FLAGS="--force-renderer-accessibility"

    # Chromium draws its own title bar on --app windows under Openbox unless
    # told to use the system frame (which the Openbox rule then removes).
    python3 - "$PREFS" <<'PY'
import json, os, sys
p = sys.argv[1]
if os.path.exists(p):
    try:
        with open(p) as f:
            d = json.load(f)
    except Exception:
        sys.exit(0)          # unreadable: leave it to Chromium
else:
    os.makedirs(os.path.dirname(p), exist_ok=True)
    d = {}
if d.get("browser", {}).get("custom_chrome_frame") is not False:
    d.setdefault("browser", {})["custom_chrome_frame"] = False
    with open(p, "w") as f:
        json.dump(d, f)
PY
    # Maximized app window, not fullscreen - see /etc/kiosk/openbox-rc.xml
    WINDOW_ARGS=(--app="$KIOSK_URL" --start-maximized)
else
    # No window manager: plain fullscreen kiosk
    WINDOW_ARGS=(--kiosk "$KIOSK_URL" --window-position=0,0 --window-size="${KIOSK_WIDTH},${KIOSK_HEIGHT}")
fi

# shellcheck disable=SC2086
exec chromium \
    "${WINDOW_ARGS[@]}" \
    --noerrdialogs \
    --disable-infobars \
    --no-first-run \
    --disable-session-crashed-bubble \
    --disable-features=Translate,MediaRouter \
    --password-store=basic \
    --check-for-update-interval=31536000 \
    --overscroll-history-navigation=0 \
    --disable-pinch \
    --touch-events=enabled \
    --disk-cache-size=52428800 \
    $OSK_FLAGS \
    $KIOSK_EXTRA_FLAGS
EOF
chmod 755 /usr/local/bin/kiosk-session

KIOSK_HOME="$(getent passwd "$KIOSK_USER" | cut -d: -f6)"

cat > /etc/systemd/system/kiosk.service <<EOF
[Unit]
Description=Home Assistant kiosk (X + Chromium)
After=network-online.target systemd-user-sessions.service
Wants=network-online.target

[Service]
Type=simple
User=${KIOSK_USER}
WorkingDirectory=${KIOSK_HOME}
Environment=HOME=${KIOSK_HOME}
# No logind session, so provide XDG_RUNTIME_DIR ourselves (dconf, AT-SPI, D-Bus)
RuntimeDirectory=kiosk
RuntimeDirectoryMode=0700
Environment=XDG_RUNTIME_DIR=/run/kiosk
# vt7: fixed VT, away from getty@tty1 (no fbcon on this kernel anyway)
ExecStart=/usr/bin/xinit /usr/local/bin/kiosk-session -- :0 vt7 -nolisten tcp -nocursor
Restart=always
RestartSec=3

[Install]
WantedBy=multi-user.target
EOF

systemctl enable kiosk.service

# Idle blanking: kiosk-idle reads the touchscreen's evdev device directly and
# switches the backlight after KIOSK_BLANK_MINS without a touch. Independent of
# X and Chromium (which suspends X's DPMS timer while video plays). The waking
# touch is grabbed (EVIOCGRAB) so it never presses anything on the page.
cat > /usr/local/bin/kiosk-idle <<'PYEOF'
#!/usr/bin/python3
"""kiosk-idle: switch the backlight off after KIOSK_BLANK_MINS minutes without a
touch, and back on at the next touch.

Reads the touchscreen's evdev device directly, so it works whatever X or Chromium
do (Chromium suspends X's DPMS timer while video plays). Every reader of an evdev
device gets its own copy of the events, so X still sees normal touches. While the
backlight is off the device is grabbed (EVIOCGRAB), so the waking touch goes only
to this script and never presses anything on the page.
"""
import fcntl
import glob
import os
import select
import subprocess
import sys
import time

DEV_NAME = "gt9xxnew_ts"
EVIOCGRAB = 0x40044590          # _IOW('E', 0x90, int)
LIFT_QUIET = 0.3                # no events for this long = finger lifted


def log(msg):
    print(f"kiosk-idle: {msg}", flush=True)


def blank_minutes():
    try:
        with open("/etc/default/kiosk") as f:
            for line in f:
                key, _, val = line.strip().partition("=")
                if key == "KIOSK_BLANK_MINS":
                    val = val.strip().strip("\"'")
                    return int(val) if val.isdigit() else 0
    except OSError:
        pass
    return 0


def find_device():
    for p in sorted(glob.glob("/sys/class/input/event*/device/name")):
        with open(p) as f:
            if f.read().strip() == DEV_NAME:
                return "/dev/input/" + p.split("/")[4]
    sys.exit(f"kiosk-idle: no input device named {DEV_NAME}")


def backlight(on):
    subprocess.run(["/bin/brightness", "-s", "1" if on else "0"],
                   stdout=subprocess.DEVNULL, check=False)


def drain(fd):
    while True:
        try:
            if not os.read(fd, 4096):
                return
        except BlockingIOError:
            return


def main():
    mins = blank_minutes()
    if mins <= 0:
        log("KIOSK_BLANK_MINS is 0 - never blanking")
        return
    idle = mins * 60
    dev = find_device()
    fd = os.open(dev, os.O_RDONLY | os.O_NONBLOCK)
    log(f"watching {dev}, blank after {mins} min")
    backlight(True)
    last = time.monotonic()
    while True:
        remaining = idle - (time.monotonic() - last)
        if remaining > 0:
            if select.select([fd], [], [], remaining)[0]:
                drain(fd)
                last = time.monotonic()
            continue
        backlight(False)
        log("idle - backlight off")
        fcntl.ioctl(fd, EVIOCGRAB, 1)
        try:
            select.select([fd], [], [])                 # wait for a touch
            while select.select([fd], [], [], LIFT_QUIET)[0]:
                drain(fd)                               # swallow it until lift
        finally:
            fcntl.ioctl(fd, EVIOCGRAB, 0)
        backlight(True)
        log("touch - backlight on")
        last = time.monotonic()


if __name__ == "__main__":
    main()
PYEOF
chmod 755 /usr/local/bin/kiosk-idle

cat > /etc/systemd/system/kiosk-idle.service <<'EOF'
[Unit]
Description=Kiosk idle blanking (backlight off after KIOSK_BLANK_MINS without touch)
After=kiosk.service

[Service]
# Skip entirely when blanking is off (KIOSK_BLANK_MINS=0 or unset)
ExecCondition=/bin/sh -c '. /etc/default/kiosk; [ "$${KIOSK_BLANK_MINS:-0}" -gt 0 ] 2>/dev/null'
ExecStart=/usr/local/bin/kiosk-idle
# Never leave the panel dark if the service stops or crashes
ExecStopPost=/bin/brightness -s 1
Restart=always
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF

systemctl enable kiosk-idle.service

# ---------------------------------------------------------------------------
# 4. WiFi (NetworkManager is in the base package list; driver + firmware come
#    from basefs lib/modules and lib/firmware)
# ---------------------------------------------------------------------------
# Power saving on cheap SDIO WiFi chips causes dropouts - turn it off
mkdir -p /etc/NetworkManager/conf.d
cat > /etc/NetworkManager/conf.d/10-wifi-powersave-off.conf <<'EOF'
[connection]
wifi.powersave = 2
EOF

if [ -n "${WIFI_SSID:-}" ] && [ -n "${WIFI_PSK:-}" ]; then
    NMCONN=/etc/NetworkManager/system-connections/kiosk-wifi.nmconnection
    cat > "$NMCONN" <<EOF
[connection]
id=kiosk-wifi
type=wifi
autoconnect=true

[wifi]
mode=infrastructure
ssid=${WIFI_SSID}

[wifi-security]
key-mgmt=wpa-psk
psk=${WIFI_PSK}

[ipv4]
method=auto

[ipv6]
method=auto
EOF
    # NetworkManager ignores keyfiles that aren't root-owned 0600
    chown root:root "$NMCONN"
    chmod 600 "$NMCONN"
    echo "kiosk.sh: WiFi profile written for SSID ${WIFI_SSID}"
else
    echo "kiosk.sh: WIFI_SSID/WIFI_PSK not set - configure WiFi on first boot"
fi

# ---------------------------------------------------------------------------
# 5. Go easy on the eMMC
# ---------------------------------------------------------------------------
# Logs in RAM only (lost on reboot - fine for an appliance)
mkdir -p /etc/systemd/journald.conf.d
cat > /etc/systemd/journald.conf.d/kiosk.conf <<'EOF'
[Journal]
Storage=volatile
RuntimeMaxUse=30M
EOF

# Clock floor: systemd-timesyncd advances the clock at boot to this file's
# mtime, so first boot starts at build time rather than systemd's compiled-in
# epoch (no confirmed battery-backed RTC on this board).
mkdir -p /var/lib/systemd/timesync
touch /var/lib/systemd/timesync/clock
if id systemd-timesync >/dev/null 2>&1; then
    chown systemd-timesync:systemd-timesync /var/lib/systemd/timesync /var/lib/systemd/timesync/clock
fi

# /tmp on tmpfs
if [ -f /usr/share/systemd/tmp.mount ]; then
    cp /usr/share/systemd/tmp.mount /etc/systemd/system/tmp.mount
    systemctl enable tmp.mount
fi

# ---------------------------------------------------------------------------
# 6. Tidy
# ---------------------------------------------------------------------------
apt-get clean
rm -rf /var/lib/apt/lists/*

echo "kiosk.sh: done for user ${KIOSK_USER}"
