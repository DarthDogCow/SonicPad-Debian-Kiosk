# SonicPad Debian Kiosk

Turn a Creality Sonic Pad into a dedicated Home Assistant wall panel (or any
single-URL kiosk): Debian 12 bookworm on the Pad's Allwinner R818, booting straight
into a full-screen Chromium dashboard with touch and an on-screen keyboard.

Based on [SonicPad-Debian](https://github.com/Jpe230/SonicPad-Debian) by
[Jpe230](https://github.com/Jpe230); see [Credits](#credits). Unlike upstream, this
build does **not** include Klipper, Moonraker or KlipperScreen. If you want a Klipper
controller, use the upstream project.

## Features

- Debian 12 bookworm, arm64, on the Pad's prebuilt vendor 4.9 kernel
- Boots straight to your dashboard URL in Chromium (no desktop, no login prompt)
- Touchscreen input, mouse cursor hidden
- On-screen keyboard (Onboard) that pops up when a text field is focused; the page
  resizes to stay visible above it (optional, `KIOSK_OSK=1`)
- Backlight switches off after 30 minutes without a touch (configurable, or never);
  tap to wake (the waking tap doesn't press anything). Works with video playing.
  Manual control via `sudo brightness`
- WiFi profile baked in at build time (optional), WiFi power saving off
- Debian security updates enabled, including Chromium
- Small footprint: about 2.1 GB used of the Pad's 6.8 GB root partition
- Settings in `/etc/default/kiosk` (URL, keyboard on/off, extra Chromium flags)

## Status

Tested on one Sonic Pad: builds, flashes and boots to the Home Assistant login with
working touch, keyboard, WiFi, NTP, idle blanking and Chromium's (setuid) sandbox.
Not yet verified: long-term stability over days, and performance with heavier
dashboards (Chromium renders on the CPU; there is no usable GPU driver).

There are no prebuilt images: the image embeds your WiFi credentials and dashboard
URL, so you build your own.

## Prerequisites

- An x86_64 Debian/Ubuntu machine to build on (tested on Ubuntu 24.04), with ~12 GB
  free disk space and sudo
- A Windows machine or VM for PhoenixSuit (the documented flashing tool)
- A USB-A male to USB-A male cable, and a pin to press the Pad's recessed button

## Quick start

Full details, including flashing from a KVM/libvirt Windows VM, are in
[docs/kiosk.md](docs/kiosk.md).

1. Edit `src/.config`: set `KIOSK_URL`, and optionally `WIFI_SSID`/`WIFI_PSK`.
   Don't commit real credentials.
2. Build, in two stages, from `src/`:

   ```bash
   cd src
   sudo ./create_rootfs.sh 2>&1 | tee build.log
   echo "exit=${PIPESTATUS[0]}"
   sudo ./pack_img.sh 2>&1 | tee -a build.log
   echo "exit=${PIPESTATUS[0]}"
   ```

   Only run `pack_img.sh` if the first stage printed `exit=0`. The image is written
   to `src/out/debian_r818_sonic_lcd_uart0.img`.
3. Flash it with PhoenixSuit: see [docs/flashing.md](docs/flashing.md), plus the VM
   notes in [docs/kiosk.md](docs/kiosk.md#flash).
4. First boot takes a minute or two (it grows the root partition). The screen stays
   black until the dashboard appears. Then:

   ```bash
   ssh sonic@<pad-ip>
   passwd
   ```

   The default password is `pad`.

## Configuration after flashing

Edit `/etc/default/kiosk` on the Pad, then apply with
`sudo systemctl restart kiosk kiosk-idle`:

- `KIOSK_URL`: the page to show
- `KIOSK_OSK`: `1` on-screen keyboard on, `0` off (plain fullscreen kiosk)
- `KIOSK_BLANK_MINS`: minutes without a touch before the backlight goes off
  (default 30, `0` = never). See [idle blanking](docs/kiosk.md#idle-blanking)
- `KIOSK_EXTRA_FLAGS`: extra Chromium flags

Brightness: `sudo brightness -h`.

## Known limitations

- No text console on the panel (the kernel has no framebuffer console): debug over SSH.
- The kernel can't be changed, and lacks namespaces and seccomp. Userspace has to stay
  on Debian 12 bookworm.
- `systemd-update-utmp.service` shows as failed; it's harmless.
- The root filesystem is read-write. **Shut down cleanly** with
  `sudo shutdown -h now`; cutting the power can corrupt it.

## Repository layout

- [`src/kiosk.sh`](src/kiosk.sh): turns the base rootfs into the kiosk (runs in the
  build chroot)
- [`src/.config`](src/.config): build settings
- [`src/create_rootfs.sh`](src/create_rootfs.sh), [`src/pack_img.sh`](src/pack_img.sh):
  rootfs build and image packing (from upstream)
- [`src/base_rootfs`](src/base_rootfs), [`src/archives`](src/archives): board files,
  prebuilt kernel and packing tools (from upstream)
- [`tools/fel-attach.sh`](tools/fel-attach.sh): keeps the Pad passed through to a
  libvirt VM while flashing
- [`docs/`](docs/): this fork's [kiosk guide](docs/kiosk.md) plus upstream's
  [flashing guide](docs/flashing.md). Upstream's other docs (accelerometer, Klipper
  extras) and the Klipper install scripts in `src/scripts` don't apply to this build.
- [`DIY.md`](DIY.md): upstream's background on how the image is put together

## Disclaimer

This replaces the Pad's operating system, will certainly void your warranty, and isn't
endorsed by Creality or by the upstream author. You do it at your own risk: no
responsibility is taken for bricked devices. The stock firmware is available from
[CrealityOfficial/Creality_Sonic_Pad_Firmware](https://github.com/CrealityOfficial/Creality_Sonic_Pad_Firmware/)
if you want to go back.

## Credits

- **[Jpe230](https://github.com/Jpe230)** and the contributors to
  [SonicPad-Debian](https://github.com/Jpe230/SonicPad-Debian). Getting Debian running
  on the Sonic Pad at all was their work: the kernel and modules, board bring-up, the
  rootfs build and image-packing scripts, and the flashing guide and tools all come
  from that project. Thank you!
- The brightness tool comes from
  [Creality's Sonic Pad OS sources](https://github.com/CrealityTech/sonic_pad_os), as
  credited upstream.
- [Chromium](https://www.chromium.org/), [Onboard](https://launchpad.net/onboard),
  [Openbox](http://openbox.org/) and [Debian](https://www.debian.org/).

## Licence

GPL-3.0, as upstream: see [LICENSE](LICENSE).
