# Cygate2

Flake output: `nixos-sov2`; runtime hostname: `nixos-sov2`.

Cygate2 is the second VMware ZFS replication receiver. Like Cygate, it runs
Uptime Kuma behind Nginx, scheduled ZFS scrubs, and a restricted `syncoid`
receiver account for backup replication.

## Configured services

- Uptime Kuma and its Nginx reverse proxy.
- [Fluxer](../../docs/fluxer.md) at `fluxer.basn.se` is staged with web,
  voice/video, and Authentik sign-in disabled pending rollout.
- OpenSSH, ZFS auto-scrub, VMware guest support, and the `zfs-permissions`
  one-shot service for the replication receiver.

Service definitions are in `services/`; hardware settings are in
`hardware-configuration.nix`.

## Existing pools at boot

`boot.zfs.extraPools` imports the existing `osdisk` and `backup` pools during
boot, including the replication receiver's `backup` pool. This does not
provision or format storage.

## Migrating from GRUB to systemd-boot

The host configuration uses systemd-boot on `/boot` without writing EFI boot
variables. The firmware must boot it from the standard fallback path
`\EFI\BOOT\BOOTX64.EFI`, which the existing removable GRUB installation also
uses. Installing systemd-boot can replace that file; leaving `/boot/grub` in
place does **not** preserve an independent way to boot GRUB.

The 2026-12-03 live preflight found VMware x86-64 UEFI with Secure Boot disabled
and `/boot` mounted read-write from `/dev/sda1` (FAT32 UUID `B8A5-866B`, GPT
PARTUUID `55e52691-d36f-4e30-84af-08e7c6fe51d5`). The partition has GPT type
Linux filesystem (`0fc63daf-8483-4772-8e79-3d69d8477de4`), not EFI System
Partition (`c12a7328-f81f-11d2-ba4b-00a0c93ec93b`). GRUB was booting from it,
but `bootctl --esp-path=/boot status` reported the wrong partition type.
Correcting the type is a separately authorized **GPT metadata change**, not
a format, resize, or change to the filesystem UUID or mount configuration.

The 500 MiB partition had about 363 MiB free with GRUB still present. The
largest observed kernel/initrd pair was about 42 MiB; three distinct pairs
of that size would take about 126 MiB before loader files and filesystem
overhead. This is the basis for the three-generation limit, not a capacity
guarantee. Check free space against the actual candidate payloads and allow
room for the new copies while the GRUB files are still present.

### Prerequisites and recovery

- Verify VMware console access and independently bootable UEFI rescue media
  that can access the ZFS root pool `osdisk`. Do not rely on SSH or on the
  existing GRUB menu to recover a broken fallback loader. The preflight
  found no second ESP and no media in the virtual CD-ROM.
- Before changing anything, preserve a verified copy of the GPT metadata
  and complete `/boot` filesystem **off the VM or on independent recovery
  media**. Include the GRUB fallback EFI binary, `grub/` and `kernels/`, and
  retain the corresponding known-good GRUB generation and its closure on
  `osdisk` (generation 238 at preflight). Verify the recovery media can reach
  the backup and identify the correct disk by its recorded partition identifiers.
- If systemd-boot fails, use the console and rescue media to restore the
  saved GRUB `/boot` contents, including `EFI/BOOT/BOOTX64.EFI`, and select
  the corresponding known-good generation. If required to restore the
  known-good disk layout, also restore `/dev/sda1`'s original Linux-filesystem
  GPT type. Verify the partition boundaries, PARTUUID, and FAT UUID against
  the backup; do not reformat. Restore the GRUB configuration in the system
  profile before resuming automatic upgrades so they do not reinstall the
  failed loader.

### Rollout checks

1. Coordinate the deployment with `nixos-upgrade.service` and
   `nixos-upgrade.timer` before publishing this change to the branch the host
   auto-upgrades from. Require a successful build of the intended revision
   and `nixos-sov2` output before activation.
2. With explicit authorization for the GPT change, verify the live disk
   identity again, correct only the partition type, and confirm the kernel
   sees the ESP type with `/boot` still mounted read-write from the same
   FAT UUID and PARTUUID. Recheck free space before installing.
3. Before any authorized reboot, inspect `bootctl --esp-path=/boot status`
   and `bootctl --esp-path=/boot list`. Verify that the fallback file is now
   systemd-boot, that the intended generation is the default, that each
   entry's kernel/initrd files exist, and that EFI boot variables were not
   changed. Keep the rescue path available for the first boot.
4. After reboot, verify the actual loader and booted generation with
   `bootctl status` and `/run/booted-system`; check SSH over NetBird,
   `systemctl --failed`, both ZFS pools, Nginx/Uptime Kuma, and collector
   timers. Do not remove the independent GRUB recovery copy at cutover.

## Build output

```sh
nix build .#nixosConfigurations.nixos-sov2.config.system.build.toplevel --no-link
```
