# Home Assistant kiosk build

This fork turns the Sonic Pad into a dedicated Home Assistant (or any single-URL)
kiosk instead of a Klipper controller: it boots straight into a full-screen Chromium
dashboard, with touch, WiFi, idle backlight-off (tap to wake), and an on-screen
keyboard that pops up on text fields. Klipper, Moonraker and KlipperScreen are not installed.

Base: Debian 12 bookworm arm64 on the prebuilt Allwinner 4.9.191 kernel from upstream
[Jpe230/SonicPad-Debian](https://github.com/Jpe230/SonicPad-Debian).

## What `src/kiosk.sh` does

Runs inside the build chroot in place of upstream's Klipper install step:

- Board bring-up from upstream (`depmod_boot`, `expandfs`, `ledmmc`, `usbhost`
  services, `/bin/brightness`). Upstream's `display-sleep.service` is not used; idle
  blanking is `kiosk-idle.service` (below).
- Adds `bookworm-security` and `bookworm-updates` (Chromium is patched there).
- Keeps docs/man pages/foreign locales off the eMMC; no Recommends.
- Xorg on fbdev (evdev + libinput), Chromium + `chromium-sandbox`.
- Optional on-screen keyboard (`KIOSK_OSK=1`): Openbox + Onboard with auto-show.
- `kiosk.service`: xinit as the normal user, restarts on exit; waits up to 90 s for
  NTP before loading the URL.
- WiFi via a NetworkManager keyfile (optional), powersave off.
- Volatile journal, `/tmp` on tmpfs.

Settings after flashing: `/etc/default/kiosk` (URL, OSK on/off, extra Chromium flags,
idle blanking), then `sudo systemctl restart kiosk kiosk-idle`.

### Idle blanking

`KIOSK_BLANK_MINS` (default 30; 0 = never) is handled by `kiosk-idle.service`
(`/usr/local/bin/kiosk-idle`, a small Python script). It reads the touchscreen's input
device (`gt9xxnew_ts`) directly, switches the backlight off (`brightness -s 0`) after
that many minutes without a touch, and back on at the next touch. X itself never
blanks (`xset -dpms`).

- **Works while video plays.** An earlier version used X's DPMS timer with upstream's
  `display-sleep.service`, but Chromium suspends DPMS during playback, so a view with
  a live camera feed never blanked. Reading the touchscreen avoids X and Chromium.
- **The waking tap doesn't press anything.** While the backlight is off the script
  grabs the device (`EVIOCGRAB`) until the finger lifts, so X never sees that touch.
- Normal touches still reach X: every reader of an input device gets its own copy.
- If the service stops or crashes, `ExecStopPost` switches the backlight back on.

Tested on the Pad with a live camera view: off after 60 s (at `KIOSK_BLANK_MINS=1`),
on with a tap, and the tap didn't press the button under it.

## Build

On an x86_64 Debian/Ubuntu host (tested on Ubuntu 24.04):

1. Edit `src/.config`: `KIOSK_URL`, `WIFI_SSID`, `WIFI_PSK` (optional), `KIOSK_OSK`.
   The file is sourced by bash, so single-quote values with spaces or `$"\`.
   **Don't commit real credentials**, and note the built image contains the PSK.
2. Build in two stages so a failed rootfs is never packed:

   ```
   cd src
   sudo ./create_rootfs.sh 2>&1 | tee build.log
   echo "exit=${PIPESTATUS[0]}"
   sudo ./pack_img.sh 2>&1 | tee -a build.log
   echo "exit=${PIPESTATUS[0]}"
   ```

   Run the second stage only if the first prints `exit=0`. Use `tee`, not
   `> build.log`: the scripts write via `/dev/stdout`, which truncates a redirected file.
   The `e2fsck ... Fix? yes` output during packing is expected.
3. Output: `src/out/debian_r818_sonic_lcd_uart0.img` (~2.2 GB).

The arm64 chroot relies on the host's qemu-aarch64 binfmt registration having the `F`
flag (`cat /proc/sys/fs/binfmt_misc/qemu-aarch64` shows `flags: POF` on Ubuntu 24.04).

## Flash

See [flashing.md](flashing.md) (PhoenixSuit on Windows). Notes from doing it in a
libvirt/KVM Windows VM:

- PhoenixSuit is slow to start; give it a while.
- In burning mode the Pad is USB `1f3a:efe8`. SPICE "Redirect USB device" **fails**:
  the Pad re-enumerates after PhoenixSuit's first stage and the redirect doesn't follow.
  Use [`tools/fel-attach.sh <vm-name>`](../tools/fel-attach.sh) on the host instead: it
  passes the device through with libvirt and re-attaches it on every re-enumeration.
- PhoenixSuit's status may keep saying "No Device Attached Yet" while it is flashing.
  Ignore it; watch the progress bar.
- On a recent Windows/Windows Server with Secure Boot, the 2014-signed Allwinner driver
  may be refused; disabling Secure Boot in the VM + `bcdedit /set testsigning on` is the
  fallback (wasn't needed on Windows Server 2025 in testing).

## First boot

- The screen stays black until X starts: this kernel has no framebuffer console. Debug
  over SSH (user `sonic`, password `pad` - change it).
- First boot grows the root partition; it was reachable on the network in about a minute.

```
ssh sonic@<pad-ip>
passwd
systemctl --failed
systemctl status kiosk --no-pager
journalctl -u kiosk -b --no-pager | tail -60
```

`systemd-update-utmp.service` failing is expected/cosmetic on this kernel.

## Hardware and kernel facts (verified)

- Allwinner R818/T800, 2 GB RAM, 8 GB eMMC, 1024x600 panel on fbdev, no GPU userspace
  (Chromium renders on CPU).
- Kernel 4.9.191 arm64. Its config has **no** `CONFIG_NAMESPACES`, `CONFIG_SECCOMP`,
  `CONFIG_FHANDLE`, `CONFIG_AUTOFS4_FS`, `CONFIG_FRAMEBUFFER_CONSOLE`. bookworm's
  systemd 252 still boots. Don't move to trixie (newer systemd on 4.9 is a gamble).
- Chromium's namespace sandbox can't work on this kernel; the setuid helper
  (`chromium-sandbox`) does, and is installed explicitly because current Debian
  Chromium no longer recommends it. Fallback: add `--no-sandbox` to
  `KIOSK_EXTRA_FLAGS`.
- Touch: `gt9xxnew_ts` (multitouch protocol A only) works with xserver-xorg-input-libinput.
- WiFi: XR819 (`xr819_*` modules, firmware from `base_rootfs`).

## On-screen keyboard: why Chromium isn't fullscreen

With `KIOSK_OSK=1`, Chromium runs as `--app=URL --start-maximized` with an Openbox rule
(`/etc/kiosk/openbox-rc.xml`: Chromium undecorated + maximized, no key bindings) and the
Chromium pref `browser.custom_chrome_frame=false`. Reason: Openbox stacks a *focused
fullscreen* window above everything, including Onboard's dock window, and Onboard never
takes focus - so with `--kiosk` the keyboard opens but is hidden behind Chromium.
As a maximized window, Chromium also shrinks above the docked keyboard (Onboard
reserves the bottom strip), so the focused field stays visible.

Other gotchas: Onboard needs `gir1.2-atspi-2.0` (only a Recommends) or auto-show
silently does nothing; Chromium needs `--force-renderer-accessibility` to report
text-field focus.

## Power

The root filesystem is read-write. Shut down cleanly (`sudo shutdown -h now`); a hard
power-off can corrupt it.

## Thanks

This kiosk build stands entirely on
[SonicPad-Debian](https://github.com/Jpe230/SonicPad-Debian) by
[Jpe230](https://github.com/Jpe230) and its contributors. That project did the hard
part: getting Debian running on the Sonic Pad at all. The prebuilt arm64 kernel and
modules, the board bring-up (`base_rootfs`: fs expansion, USB host, MMC LED, WiFi
firmware), the rootfs build and image-packing scripts, and the flashing guide and tools
are all theirs. Only the package list and the install step of `create_rootfs.sh`
(plus `set -e` in `build.sh`) were changed here. Thank you!

The brightness tool (`/bin/brightness`) comes from
[Creality's Sonic Pad OS sources](https://github.com/CrealityTech/sonic_pad_os), as
credited upstream.
