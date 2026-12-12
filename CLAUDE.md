# CLAUDE.md

Fork of Jpe230/SonicPad-Debian that builds a Home Assistant kiosk image for the
Creality Sonic Pad instead of a Klipper controller. Read `docs/kiosk.md` first: it has
the build/flash procedure, verified kernel/hardware facts, and the reasons behind the
non-obvious choices.

## Constraints

- Kernel is a prebuilt vendor 4.9.191 arm64 (no namespaces, no seccomp, no fbcon).
  Userspace must stay Debian 12 bookworm.
- `src/kiosk.sh` runs as root inside the arm64 chroot (qemu-user, no /proc, /sys or
  /dev mounted). Every command must work offline-in-chroot: `systemctl enable` yes,
  starting services no.
- Recommends are off (`/etc/apt/apt.conf.d/99-no-recommends`): install anything a
  feature needs explicitly (e.g. `chromium-sandbox`, `gir1.2-atspi-2.0`).
- `set -euo pipefail` in kiosk.sh: optional features must fail soft.
- Don't make Chromium fullscreen when the on-screen keyboard is enabled (see
  docs/kiosk.md).
- Keep `src/.config` free of real credentials and personal URLs in commits.

## Checks before committing

```
bash -n src/kiosk.sh
bash -n src/create_rootfs.sh
shellcheck -S warning src/kiosk.sh
```

The generated `/usr/local/bin/kiosk-session` is a heredoc inside kiosk.sh; syntax-check
it separately after extracting it.
