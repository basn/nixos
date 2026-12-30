# Cygate

Flake output: `nixos-sov`; runtime hostname: `nixos-sov`.

Cygate is a VMware guest and ZFS replication receiver. It runs Uptime Kuma
behind Nginx, performs ZFS scrubs, and grants the `syncoid` user the required
receive permissions for incoming backups.

## Configured services

- Uptime Kuma and its Nginx reverse proxy.
- OpenSSH, ZFS auto-scrub, VMware guest support, and the `zfs-permissions`
  one-shot service for the replication receiver.
- Persistent self-hosted GitHub Actions runner for the
  [fleet build/cache workflow](../../docs/github-build-cache.md).

Service definitions are in `services/`; hardware settings are in
`hardware-configuration.nix`.

## Nix build parallelism

Nix defaults to two concurrent local build jobs (`max-jobs = 2`) and advertises
eight cores to each build (`cores = 8`). Builds can use that hint to limit
their own parallelism and reduce contention on the VM. The Nix daemon retains
its `2800%` CPU quota and `22G`/`26G` memory thresholds. The fleet build/cache
workflow inherits the host's Nix build settings.

## Nix transfer retries

The host-wide Nix configuration allows up to three attempts per transfer
(`filetransfer-retry-attempts = 3`) and sets a 30-second base backoff for HTTP
429/503 (`filetransfer-retry-delay-rate-limited = 30000`). The runner inherits
these settings. The [workflow wrapper](../../docs/github-build-cache.md#github-credentials)
separately enforces a 120-second cumulative budget for reported GitHub
rate-limit delays per Nix command.

## Migrating from GRUB to systemd-boot

This applies to `nixos-sov`, not `nixos-sov2`. systemd-boot uses `/boot` and the
UEFI fallback path `\EFI\BOOT\BOOTX64.EFI` without modifying EFI boot variables.
It replaces the GRUB binary at that path. The FAT permission masks keep the
loader's random seed root-only; the mount source and filesystem are unchanged.

On 2026-12-03, this VMware guest had 64-bit UEFI with Secure Boot disabled.
`/boot` was `/dev/sda1` on the 250 GiB OS disk: FAT32 UUID `6BD8-4E6E`, GPT
PARTUUID `409828eb-4b55-4f90-a2dd-5a072a0c40d2`. It was tagged Linux filesystem,
not EFI System Partition. With separate recovery available, correct only that
partition's GPT type to ESP; keep its boundaries, PARTUUID, FAT UUID and contents
unchanged. Do not format or repartition. `/dev/sda2` is the ZFS root pool;
the replica pool and dedicated swap are on other disks and are not changed.

The 488 MiB FAT filesystem had about 356 MiB free with GRUB in place. The
largest observed kernel and initrd pair was about 40 MiB, so three distinct
pairs would cost about 120 MiB before filesystem overhead. This supports the
three-generation limit; check the real payloads and available space before
installing. The limit controls boot entries, not retention of Nix or ZFS state.

### Recovery and rollout

1. Verify this VM's console and independent UEFI rescue access before touching
   the disk. Take named snapshots of the relevant `osdisk` datasets, not the
   replicated `backup` tree. Keep the active and actually booted system closures
   pinned; they may differ. Store and verify the GPT metadata and full `/boot`
   contents off the guest, including GRUB, the fallback file, and kernel/initrd
   binaries. If the running booted generation is no longer in GRUB's menu,
   save its kernel/initrd and recorded command line separately as well. ZFS
   snapshots do not cover the FAT filesystem or replace hypervisor recovery.
2. Verify the runner has no worker and GitHub shows it idle with no active or
   queued work. Do not stop the runner or cancel jobs. Check the independent
   `nixos-upgrade` service and persistent timer. For a bootloader-only cutover,
   build from the exact active release baseline, then copy and stage that
   closure without switching the running services. Do not publish the change
   to `main` before the cutover if doing so could enqueue CI or cause a nightly
   switch to race it.
3. Before rebooting, verify the same FAT mount with restrictive permissions,
   the installed fallback binary, the exact profile and default generation, and
   the kernel/initrd for each staged menu entry. Recheck that the runner and
   the upgrade service are idle. If a job is present, defer the reboot.
4. After reboot, verify the actual EFI loader and ESP with `bootctl status`,
   then verify the exact booted/current closure, SSH over NetBird, both ZFS
   pools and mounts, Nginx/Uptime Kuma, replication permissions, failed units,
   and that the GitHub runner is back online before publishing.
5. If fallback boot fails, use the console and independent rescue media to
   restore the verified GRUB `/boot` backup, including `EFI/BOOT/BOOTX64.EFI`.
   If required, restore `/dev/sda1`'s original Linux-filesystem type without
   changing its boundaries or IDs. Select the preserved recovery generation
   and restore the GRUB system profile before another automatic upgrade can
   rewrite the loader. Do not discard the independent recovery copy at cutover.

## Build output

```sh
nix build .#nixosConfigurations.nixos-sov.config.system.build.toplevel --no-link
```
