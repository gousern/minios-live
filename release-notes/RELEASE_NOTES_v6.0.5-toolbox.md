# Release v6.0.5-toolbox

Built on top of upstream MiniOS 6.0.5 (`minios-linux/minios-live` @ `6d514e76`),
with the toolbox variant and the local build/runtime customizations from the
`gousern/minios-live` fork.

## Baseline: upstream 6.0.5

- **Booting from an ISO file** (`from=`) fixed for ext4 / FAT32 / NTFS on
  BIOS and UEFI; Ubuntu Flux black screen on Noble/Resolute fixed.
- **Audio:** ALSA routing profiles for integrated speakers/headsets/mics on
  graphical editions, plus Intel audio firmware for some Bay Trail devices.
- **Kernel/DKMS:** per-series kernel package selection (`realtek-rtl8821cu`
  only up to 6.1, `ntfs3-dkms`/`dynblk-dkms` on 6.12, `aufs-ng-dkms`
  dropped for Secure Boot), and `KERNEL_BUILD_DKMS` now defaults to true.
- **dpkg status decomposition (format 1):** modules ship
  `var/lib/dpkg/status.d/records/<sha256(Package:Arch)>` instead of a
  monolithic `var/lib/dpkg/status`; builds require host
  `minios-dpkg-state >= 12.0.2` plus `jq`/`file`/`python3`.
- **Persistence:** `perchdir=setup|new|ask`, `DynBlk`/VMDK/LUKS2 backends,
  `minios.dat` images adopted by `user_image_changes`.

## Toolbox / fork-specific

- **Union filesystem decided at boot** (`get_union_fs()`), not in the menu:
  AUFS when usable (and Secure Boot forbids the unsigned `aufs-ng` module),
  otherwise OverlayFS. Overlay mounts pinned to
  `index=off,metacopy=off,redirect_dir=on`, tmpfs uppers add `volatile`;
  an empty lower is refused. The old hardcoded `union=` entries, the
  AUFS/OverlayFS twin menu and the bilingual English-only menus are gone
  in favour of the upstream multilingual GRUB/SYSLINUX menus with
  `navigation.cfg` (F1 help, F2 language).
- **`perchformat` (blank persistence image formatting) dropped** — it was a
  local, low-usage feature with no upstream counterpart.
- **90 s first-boot stall:** `0030-user-setup` no longer does an
  unconditional `chown -R /home/live`; it chowns only entries that are
  actually misowned. `/home/live` is baked uid/gid 1000, so the correct
  tree copies up nothing.
- **mise + fonts baked:** 13 mise tools and the PingFang / Inter /
  JetBrains Mono fonts land in `/home/live` on first boot; Firefox
  language packs limited to English + zh-cn/zh-tw.
- **Host requirements wired into CI:** the workflows now enable
  `http://deb.minios.dev/debian/ generic` and install `jq`, `file`,
  `python3`, `xmlstarlet` and `minios-dpkg-state`, so
  `DECOMPOSE_DPKG_STATUS=true` builds do not fail on missing host tools.
- **CI/CD:** releases are published only for `v*` tags, and a pre-flight
  check rejects ISO assets over GitHub's 2 GiB limit with an explicit
  message instead of an HTTP 422 mid-upload.

## Verification

- `linux-live/tests` (bats): boot/menu, dkms selection, dpkg-state
  format-1/legacy round trips, persistence, network fallback and console
  colour tests green; one pre-existing hybrid-ISO test needs root plus
  `mkfs.ext2` on the build host (environment limitation, not a code issue).
- `verify-iso.sh` on the built ISO: **29 checks / 0 failures** — baked
  `/home/live` ownership, menu content (no hardcoded `union=`, `perchdir=setup`,
  `navigation.cfg`, no twin overlayfs menu), mise tools/fonts, Firefox
  policies/extensions/language packs, xfce background, and the dpkg status
  of every module in both legacy and format-1 layouts.
- The release was **not** boot-tested inside CI; boot behaviour was verified
  on the built image separately.

## Size

After trimming the toolbox edition the ISO is **1,827,671,145 bytes (1.70 GiB)**,
under GitHub's 2 GiB release-asset limit, so the asset is published as a single
`.iso` plus `.sha256`. The split path in `upload-release-assets.sh` stays in
place as a safety net for future builds that grow past the limit.

What was cut to get there (from 2.25 GiB):

- `codium`, `wireshark`, `veracrypt`, `rescuezilla`, `remmina` (+ rdp/vnc
  plugins) dropped from `05-apps`; the now-missing `wireshark` group was also
  removed from `LIVE_USER_DEFAULT_GROUPS`.
- `lima` and `microsandbox` no longer baked by `mise` (11 tools instead of 13).
- `mise prune` + `mise cache clean` after the bake, plus pip/uv/npm caches,
  the mise download cache and `__pycache__` trees removed from `/home/live`.

Kernel headers, the WiFi DKMS / aufs-ng / apfs-dkms modules and the offline
fonts are untouched — they are required for the rigid toolbox behaviour.

Why: the merge had to keep the rigid toolbox requirements (WiFi DKMS,
aufs-ng/macOS filesystem DKMS, Firefox fonts) working after switching to
the upstream runtime union decision and format-1 dpkg modules, and the
verify/CI paths had to be updated to match the new module layout.