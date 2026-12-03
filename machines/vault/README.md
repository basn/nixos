# Vault

Flake output: `vault`.

Vault is a ZFS storage and backup host. It provides Samba and rsync access,
ZnapZend replication, a dedicated backup user with ZFS permissions, SOPS
secret declarations, scheduled ZFS scrubs, and automatic upgrades.

Host-specific backup and sharing definitions are in `services/`.

## Configured services

- Samba and rsync for storage access.
- ZnapZend replication, OpenSSH, ZFS auto-scrub and TRIM, and automatic
  upgrades.
- The `zfs-permissions` one-shot service provisions delegated backup access.

```sh
nix build .#nixosConfigurations.vault.config.system.build.toplevel --no-link
```

## UEFI boot and recovery

The `storage` root pool is a single three-disk RAIDZ1 vdev; partition 2 of
each NVMe is a member. The separate 500 MiB FAT32 partitions are not in ZFS.
Identify disks by serial and partitions by PARTUUID, not Linux NVMe numbering:

| Mount | Crucial CT2000P3PSSD8 serial | FAT UUID | Partition 1 PARTUUID | UEFI entry at preflight |
|---|---|---|---|---|
| `/boot1` | `2249E68F63FC` | `862A-7D0A` | `06889684-521e-4083-bb14-8c7805527411` | `Boot0004` |
| `/boot2` | `25104E7DD5A5` | `862A-E003` | `c4157bd6-6715-468a-8f4c-7534963aebcf` | `Boot0005` |
| `/boot3` | `25104E7DD1F9` | `862C-1B04` | `0e0d3c69-0cd7-431e-8856-ceb97d88379d` | `Boot0006` |

The host uses 64-bit UEFI with Secure Boot disabled. On 2026-12-03, the
bootloader cutover and NixOS 26.11 upgrade booted successfully from `/boot1`
(`Boot0004`). The migration changed only partition 1's GPT type from Linux
filesystem to EFI System (`c12a7328-f81f-11d2-ba4b-00a0c93ec93b`);
boundaries, partition GUIDs, FAT UUIDs, and ZFS members were kept intact.
`/boot3` was left as removable GRUB until that first boot was verified.

[`boot.nix`](boot.nix) installs systemd-boot on `/boot1` without changing EFI
boot order. It mirrors to `/boot2` and `/boot3` and refuses to start unless
every managed mount is the exact expected distinct, read-write, root-only
VFAT ESP. A missing or
wrong managed ESP blocks the complete update, including on `/boot1`; restore
the mount when safe rather than bypassing the guard. The mirror copies only
the x64 loader binaries, loader configuration, NixOS generation entries and
payloads, not the loader random seed, GRUB files, or other firmware content.
All three firmware entries now use systemd-boot at `\EFI\BOOT\BOOTX64.EFI`;
old GRUB directories left on disk are not independently bootable. The
mirrors use NixOS 26.11's content-hashed entries without boot counting.
`system.stateVersion` remains `24.05`; no ZFS pool feature upgrade is needed.

Each filesystem had 290,131,968 bytes (about 277 MiB) free with GRUB files
still present. The largest observed kernel/initrd pair occupied about 56 MiB;
three distinct pairs use about 167 MiB, before loader files and filesystem
overhead. This supports a three-generation limit, not a capacity guarantee.
Check the actual candidate payloads and available space, including room for
temporarily retaining the prior mirror payload while copying a new one.

1. Keep KVM access and independent UEFI rescue media that can import ZFS
   available. Full pre-change FAT images, both GPT copies for each disk,
   the original GRUB media, and signed caches of the prior closures are
   retained in private off-host recovery storage. Keep the two 26.05 GC
   roots and the `pre-vault-2611-systemd-boot-20261203` snapshots of
   `storage/root`, `storage/nix`, and `storage/var`. Do not roll back or
   recursively snapshot the replicated data trees for a loader problem.
2. KVM can select a mirror by its firmware entry and disk serial from the
   table. Do not select by ambiguous model or Linux device numbering.
   Matching on-disk contents do not prove an independent firmware boot:
   only `/boot1` was boot-tested during the rollout. Do not pull a disk or
   simulate a live RAIDZ failure to test the selector.
3. If all mirrors fail, use the independent rescue media and verified
   off-host backup to recover a chosen boot partition, including the GRUB
   fallback binary, config and matching kernel/initrd if reverting. Verify
   the target serial, boundaries and IDs first; do not reformat or restore
   an entire disk over ZFS. Restore a matching pinned closure and intended
   profile before automatic upgrades can overwrite recovery media.
4. Before future boot staging, check the persistent auto-upgrade timer and
   service, the exact candidate closure, available FAT space and all three
   mounts. After staging, verify fallback binaries, the exact default and
   its payloads on all ESPs. Boot-only staging updates the next boot and
   system profile without restarting the running storage services. After
   an authorized reboot, verify the actual loader and ESP, generation, ZFS
   pool and mounts, Samba, rsync and replication.

Offline guard and scoped-copy checks: `bash machines/vault/boot-install-test.sh`.

## Ethernet reliability mitigation

The October 29, 2026 report at
`/var/log/network-diagnostics/network-diagnostics-vault-20261029T070646Z.log`
recorded carrier loss on `enp1s0` from 03:41:01 to 08:06:50 CET. DHCP recovered
normally after carrier returned. NIC runtime-suspended time (15,940.797 seconds)
closely matched the outage (15,949 seconds); September 11 showed a similar
pattern. Both links recovered seconds after read-only diagnostics began.
Diagnostic queries may have resumed the NIC, but the restoring operation and
initial carrier-loss trigger are not proven; cable/switch or driver faults
remain possible. EEE was already disabled and `pcie_aspm=off` was already in use;
PCI runtime PM is a separate mechanism.

The host-local mitigation retains PowerTOP auto-tuning through
`powertop.service`. A targeted udev add/change rule sets PCI `power/control=on`
for only `0000:01:00.0`, matching Intel vendor `0x8086` and I226-V device
`0x125c`. After every successful service auto-tune, its `ExecStartPost` hook
verifies that identity and that `power/control` exists, then restores only this
NIC to `on`. Other auto-tuning is retained, including on the second NIC; DHCP,
DNS, NetBird, and link negotiation settings are unchanged.

PowerTOP 2.15 has no native device exclusion, so there is a short transient
window in which auto-tuning can set this NIC to `auto` before the hook restores
`on`. This is a mitigation, not a guarantee against any runtime suspend. An
identity mismatch, missing control, or failed write fails the hook and service
with an error; there is no fallback broad override. If auto-tuning itself fails,
the post-start hook does not run and partial tuning may remain. Run PowerTOP
only through its service, never manually: direct invocation bypasses the hook
and can undo the NIC policy. The service is oneshot with `RemainAfterExit=yes`;
starting an already-active service does not run auto-tuning again.

The carrier watchdog checks roughly every minute, cycles `enp1s0` after at
least 300 seconds without carrier, and limits retries to once per 900 seconds.
Previously, systemd deleted its runtime directory after every oneshot: 230
checks during the October outage each restarted the countdown. Setting
`RuntimeDirectoryPreserve=yes` retains threshold/cooldown timestamps between
runs while allowing the oneshot to exit and the timer to fire again. State is
still cleared on reboot, or by the script when carrier is healthy.

Review the runtime-PM workaround after NIC firmware, kernel/igc, or hardware
updates, and reassess the hook when updating PowerTOP/nixpkgs. Remove the NIC
udev rule and post-start override only after controlled testing shows
reliable carrier recovery with runtime PM enabled. Recheck the PCI match after
hardware/layout changes. Keep the watchdog state-preservation fix independently
of that workaround.

Repository changes and builds do not apply this mitigation to a running host.
Installing a udev rule does not itself apply it to an already enumerated device,
and a build does not execute the service hook. An explicitly
authorized deployment and reboot, or separately authorized targeted live-policy
application, is required. Before deploying, check the auto-upgrade service/timer
for races. Afterwards verify successful `powertop.service` auto-tuning and its
post-start hook, PCI `power/control=on`, watchdog timer activity/state retention,
and normal carrier/DHCP operation.
Live outage/recovery testing must be separately authorized; a build alone does
not prove the recurring fault is cured.
