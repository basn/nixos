# TypeType on Bandit

**Live migration performed with explicit authorization on 2026-11-08.**
Runtime/data/security checks passed; the user subsequently confirmed authenticated
application functionality works. See the execution record below. That cutover
did not repoint auto-upgrades or upgrade images. Both hosts' auto-upgrades were
paused at cutover. For Bandit's current timer state and the pending container
upgrade, follow the rollout below.

## Topology

- Bandit owns the seven pinned TypeType containers: web, server, token,
  downloader, PostgreSQL, Dragonfly, and Garage. The public origin is
  `https://tube.basn.se`.
- Services retains public TLS and strict Authentik authentication, forwarding
  incoming application `Authorization` (not Authentik's replacement token).
  It relays to `http://192.168.180.10:80` with the original Host.
- Bandit's `tube.basn.se` relay allows only `10.1.1.8/32`, denies all other
  clients, and forwards to loopback `127.0.0.1:18082`. Forwarded identity,
  scheme, host, and Authorization headers are preserved, with WebSockets,
  300-second proxy timeouts, disabled response buffering, and a 2 GiB upload
  limit on the relay. No firewall changes are included.
- `machines/bandit/secrets/typetype.env` is rewrapped for basn and Bandit,
  not Services. Payload ciphertext is unchanged; no secret rotation is intended.
- No TypeType refresh hook or new Bandit refresh service/timer is included.
  Services' existing network-optimizer refresh implementation is unchanged.

## Pending rollout — TypeType Go 1.24.1

**Observed on Bandit on 2026-12-19:** Read-only diagnostics reported TypeType
1.23.0 at all five loopback version endpoints, with the Go server, Garage
2.6.0, and Dragonfly 2.2.1 running. These checks did not verify the earlier
migration procedure, the Garage approval marker, backups, restore rehearsal,
or authenticated application behavior.

**After the authorized unmask on Bandit:** Both `nixos-upgrade.service` and
`nixos-upgrade.timer` were loaded and inactive. The timer was enabled, with
no next run scheduled while inactive. Starting the persistent timer or
rebooting Bandit may trigger a missed upgrade immediately.

All four [TypeType image pins](../machines/bandit/services/typetype.nix) now
target [1.24.1](https://github.com/TypeType-Video/TypeType/releases/tag/v1.24.1).
The GHCR tag indexes, Linux/amd64 manifests, and image configurations were
hash-verified on 2026-12-21. This patch release fixes history deletion,
comment author names, and VPN exit recovery. The rollout still needs the
PostgreSQL schema updates introduced in [1.24.0](https://github.com/TypeType-Video/TypeType/releases/tag/v1.24.0)
when starting from 1.23.0. PostgreSQL, Garage, and Dragonfly retain their
existing image pins.

- Upstream's installer now uses Go exclusively, with no separate Go Compose
  override. Bandit's Podman units already run the Go image and do not use
  that installer. Go accepts the existing JDBC PostgreSQL URL and applies
  schema updates at startup, recording the schema in `go_schema_state`.
  The 1.24.0 SQL adds account layouts, AI-label and dislike settings, and
  history metadata, and drops `sidebar_layouts` if present. The downloader
  and token release tags point to the same source commits as 1.23.0; there is
  no new downloader migration.
  The web unit waits for the Go image's shell-free
  `/ko-app/typetype-server health` probe. Bandit's relay, Services' strict
  Authentik and application Authorization forwarding remain in place.
- The Go server reads the existing SOPS dotenv values from its environment as
  UID 65532; the dotenv file is not mounted as a directory of individual
  secrets. Keep all existing database, application auth and encryption values,
  including `JWT_SECRET` and `YOUTUBE_SESSION_ENCRYPTION_KEY` if configured.
  YouTube remote login remains disabled. No plugin key is provisioned; account
  plugins remain unavailable without `PLUGIN_SECRET_ENCRYPTION_KEY`. Optional
  Live and Twitch services remain disabled. The upstream web Nginx template
  is unchanged since 1.23.0; Bandit's mounted template and the downloader's
  S3 credential alias workaround still apply.
- Bandit stays on [Garage 2.6.0](https://git.deuxfleurs.fr/Deuxfleurs/garage/releases/tag/v2.6.0).
  Keep the [existing storage guard](#garage-guard-and-older-recovery-points).
  Garage requires **owner** permission for bucket lifecycle calls. Startup
  verifies the existing `typetype-downloads` bucket and the downloader key's
  R/W/O permissions.
  The S3 endpoint remains private; no Garage admin UI or listener is enabled.
- TypeType 1.24.0 ships with Dragonfly 2.2.0; Bandit uses its patch release
  [2.2.1](https://github.com/dragonflydb/dragonfly/releases/tag/v2.2.1).
  Dragonfly starts with an empty cache and returns `PONG` before dependents start.
  On-disk snapshots and the image's anonymous `/data` volume are disabled.
- TypeType 1.24.0 still ships PostgreSQL **17.12**. Bandit already pins the
  verified official Debian Trixie rebuild for that tag, so no database image
  change is needed. PostgreSQL 18 and 19 are separate major upgrades outside
  the upstream stack's documented configuration. Startup checks for an existing
  PostgreSQL 17 cluster and the `users` and `downloader_jobs` tables in the two
  databases. It does not initialize fresh storage or create a missing database.

### Upgrade procedure

1. Recheck Bandit's upgrade units before publishing to `main` and coordinate
   the rollout so an automatic upgrade cannot apply the candidate before the
   backup and readiness gates below. The push triggers build-cache CI;
   Bandit's upgrade service follows `main` independently of CI. Arrange a
   maintenance window and rehearse the upgrade and rollback against an
   isolated, restored copy of the current stores. Follow the
   [rollout gates](#typetype-rollout-gates). Confirm the stored auth and encryption
   configuration will carry over as dotenv values; never rotate these keys as
   part of the upgrade.
2. Quiesce public ingress, drain the downloader queue (or explicitly accept
   in-flight and queued job loss), and stop the application writers. Verify
   Garage health while it is still running. Create and verify logical dumps
   of both PostgreSQL databases and globals. Then stop
   PostgreSQL, Garage and Dragonfly, and take a verified **cold** snapshot or
   backup of all of `data/typetype` at that same cutover point.
3. Before the authorized switch, verify the mounted storage and existing
   Garage approval marker. No new Garage migration or marker creation is
   required for 1.24.0. If the marker is missing, investigate the dataset and
   backup history before proceeding.
4. Activate the approved Bandit generation while ingress is still quiesced.
   Verify all seven units, `sudo -n podman exec typetype-server /ko-app/typetype-server health`,
   readiness of both databases and Garage, and all five loopback version
   endpoints (`/api/version` and `/api/version/{web,server,token,downloader}`).
   They should report 1.24.1. Before ending the maintenance window, verify
   strict unauthenticated denial/redirect and authenticated login, existing
   history and playlists, playback/seek/resume, event delivery, and the full
   download lifecycle through `https://tube.basn.se`. Check that the
   subscription feed recovers after a restart. Test linked accounts if used.
5. To roll back, quiesce ingress and stop the entire stack before changing
   generations. Preserve and reconcile post-upgrade writes or explicitly
   accept their loss. Restore the complete pre-upgrade storage set before
   activating the 1.23.0 generation, including Garage metadata **and** objects
   and the existing approval marker. This rollback keeps Garage at 2.6.0.

### Garage guard and older recovery points

The Garage unit requires `/data/typetype/.garage-resync-v2-approved` as well
as its existing SQLite database, layout, node identity, and object directory.
Keep the marker with the upgraded dataset for normal restarts.

Garage 2.6.0 includes the
[2.5.0 resync queue migration](https://git.deuxfleurs.fr/Deuxfleurs/garage/releases/tag/v2.5.0).
If recovering from a pre-migration snapshot, restore Garage metadata and
objects together. The marker must be absent on pre-migration storage until
a fresh cold backup is verified and the migration is authorized. Only then
create it with `sudo -n install -m 0600 /dev/null /data/typetype/.garage-resync-v2-approved`.
Garage migrates the SQLite metadata at startup without a `garage migrate`
command. **Do not run Garage 2.4.1 against upgraded metadata.**

## Historical repository update — TypeType 1.22.0

Bandit's web, Kotlin server, token, and downloader image pins move together from
1.21.0 to [1.22.0](https://github.com/TypeType-Video/TypeType/releases/tag/v1.22.0).
All four GHCR tag digests, Linux/amd64 manifests, and image configs were
verified on 2026-12-09. Bandit stays on Kotlin. This change does not enable
plugins or optional Twitch/Live and does not change the PostgreSQL, Dragonfly,
or Garage pins.

The release changes YouTube playback and the download flow. Before an
authorized rollout, follow the [rollout gates](#typetype-rollout-gates).
Afterward, verify that all four component version endpoints report 1.22.0
and test authenticated playback, seek/resume, and download completion through
the public endpoint.

### Garage readiness on Bandit

`typetype-garage-init.service` waits for Garage's `layout show` RPC. The old
`node id` check read local metadata and could pass before the listener was ready,
blocking the downloader, server, and web at boot. The check allows up to 20
attempts with a two-second timeout per RPC; the declarative unit also sets a
90-second start deadline.
It requires an applied layout and the existing `typetype-downloads` bucket with
read, write, and owner permission for the downloader key. It reports verification
errors without printing Garage output or credentials and never creates or
modifies layout, buckets, keys, or grants. An empty or incomplete restore needs
operator intervention before TypeType starts.

On 2026-12-16 a TypeType-only recovery on Bandit generation 94 started all seven
containers. The loopback root and all five version endpoints returned HTTP 200,
all version endpoints reported 1.22.0, and public unauthenticated HTTPS
redirected to login. Authenticated playback and download completion were not retested.

The initial runtime override was replaced with a persistent, additive
`ExecStartPre` drop-in. It runs the read-only verifier before the legacy
initializer only when the generated unit fragment matches the one from
generation 94. The legacy `ExecStart` is unchanged and still runs its normal
commands after verification, including reapplying the existing grant. A
generation with the declarative verifier has a different fragment, so the
drop-in succeeds without running a duplicate verifier or replacing that unit's
`ExecStart`. The persistent drop-in was loaded without restarting TypeType;
the next boot was not exercised.

Once the declarative fix is active and the legacy generation no longer needs
boot protection for rollback, remove only these files and reload systemd:

```sh
sudo -n rm -- /etc/systemd/system.control/typetype-garage-init.service.d/90-typetype-garage-readiness.conf \
  /var/lib/typetype-garage-verify/verify.sh
sudo -n rmdir -- /etc/systemd/system.control/typetype-garage-init.service.d \
  /var/lib/typetype-garage-verify
sudo -n systemctl daemon-reload
```

Check `podman-typetype.service` and the loopback version endpoints after
activating the declarative fix.

### Historical repository update — TypeType 1.21.0

Bandit's web, Kotlin server, token, and downloader images move together from
1.19.1 to [1.21.0](https://github.com/TypeType-Video/TypeType/releases/tag/v1.21.0).
All four tag digests and Linux/amd64 manifests and configs were verified against
GHCR on 2026-11-30. Upstream now defaults new installs to Go but keeps the server
on existing installs. Bandit stays on Kotlin; the phone-as-TV-remote feature
requires Go and is not part of this update. Optional Twitch/Live remains disabled,
and the separately managed PostgreSQL, Dragonfly, and Garage pins are unchanged.

This only updates the TypeType application image pins. The existing routes,
disabled remote login, downloader `S3_ACCESS_KEY`/`S3_SECRET_KEY` aliases, and
storage guards are unchanged. The base Compose file, example environment, and
initializer are identical in upstream 1.19.1, 1.20.0, and 1.21.0. The Go Compose
override introduced in 1.20.0 does not apply here.

The upstream web image now ships routes for optional Live and a narrow
`/api/bilibili/x/` proxy used by BiliBili channel lookup and search. Bandit's
mounted Nginx template replaces that bundled template, so those rules are not
picked up by the image upgrade. Live is intentionally disabled; if BiliBili
channel lookup or search is needed, verify it through the authenticated public
endpoint and handle any missing proxy routes separately.

The updated Kotlin server runs additional database migrations at startup,
including device login, YouTube OAuth, and BiliBili session refresh. Before an
authorized rollout, follow the backup, queue-drain, and verification gates
below. Verify that all four version endpoints report 1.21.0. The pin update
does not deploy anything or establish runtime compatibility.

### Historical repository update — TypeType 1.19.1

Bandit's four application images moved together from 1.18.0 to
[1.19.1](https://github.com/TypeType-Video/TypeType/releases/tag/v1.19.1).
All four tag digests and Linux/amd64 manifests and configs were verified against
GHCR on 2026-11-23. PostgreSQL, Dragonfly and Garage pins were unchanged, and
optional Twitch/Live was not enabled. Video.js became the default for users who
hadn't selected a player; explicit classic-player selections were preserved.

The tagged Compose files, example environments and nginx templates introduced
no new requirements for the existing auth, `/api/`, `/sabr/`, `/streams/`,
`/proxy` or version routes.

The 1.19.1 server added columns for Focus, collection metadata, and user settings,
and changed the `player_engine` column default to `videojs`. Upgrades from before
1.18.0 also added Focus/Twitch tables. Downloader migrations were unchanged in
1.19.1.

### TypeType rollout gates

The `/api/server/events` stream and `/api/admin/server/notice` routes introduced
in 1.18.0 use the existing API relay. Server events send 15-second heartbeats and
request unbuffered responses; the container and Bandit relays disable buffering,
but Services' public ingress does not explicitly do so. Verify prompt
authenticated event delivery and restart recovery through the full public path;
buffering/header propagation may need a separately scoped ingress adjustment.
Do not bypass Authentik to test it.

Before coordinated deployment, obtain fresh recoverable backups of **both
`typetype` and `typetype_downloader`**, roles/globals and consistent Garage
metadata/objects, and test restoration. Drain Dragonfly's nonpersistent queues
or explicitly accept queued/in-flight job loss. No fresh backups are established
by this update. Follow the PostgreSQL gates below, coordinate host
auto-upgrades, and verify all four application versions, auth, playback/seek,
download lifecycle and event/restart recovery after an authorized switch.
No deployment or runtime compatibility is established by these pins.

## PostgreSQL 17.12 maintenance gate

The earlier PostgreSQL update moved from 17.11 to 17.12 for
[CVE-2026-6460](https://www.postgresql.org/support/security/CVE-2026-6460/),
retaining the non-Alpine variant, data path and ownership. On 2026-11-15 the
Docker Hub index digest matched its locally calculated SHA-256 and its
linux/amd64 manifest/configuration was verified. This is not a deployment.

On 2026-12-22, the same-tag Debian Trixie rebuild was hash-verified and pinned
for both TypeType and Authentik. It retains PostgreSQL 17.12 and the existing
data layout; it does not require a PostgreSQL major upgrade.

Before deployment, follow the shared
[PostgreSQL maintenance gates](../machines/services/README.md#postgresql-security-maintenance-gate)
and [17.12 release notes](https://www.postgresql.org/docs/release/17.12/).
Back up **both `typetype` and `typetype_downloader`**, cluster roles/globals,
and consistent Garage metadata/objects; verify recovery using the target image.
The 2026-11-08 recovery material below is historical, not a fresh or recurring
backup. Ongoing backup destination/retention remains unresolved. Inventory C
extensions and preloads across every database and verify rebuilt target libraries
before deployment; live inventory is unknown. No backup or database changes are
performed by this patch; all live operations require explicit authorization.

## Storage prerequisite (performed during cutover)

Create a single `data/typetype` ZFS dataset with **inherited encryption** and
`mountpoint=legacy`, mounted at `/data/typetype`. Separately verify that its
encryption is enabled, its encryption root is the intended parent, and its
key is available. Do not create child datasets: `postgres`, `garage-meta`,
and `garage-data` are ordinary directories within that parent dataset.

The declaration neither creates nor encrypts a dataset. The storage service
requires the mount and checks the exact `findmnt` identity `data/typetype zfs`
at `/data/typetype`. Missing, wrong, stacked, or unreadable mounts fail closed.
Both persistent containers require the storage service and mount, repeat the
mount and data checks before startup, and bind their lifetime to the mount.
The identity guard does not verify ZFS encryption properties; check those
before cutover.

| Source retained on Services | Destination on Bandit | Owner/mode |
| --- | --- | --- |
| `/docker/typetype` | `/data/typetype` | root:root 0750 |
| `/docker/typetype/postgres` | `/data/typetype/postgres` | 999:0 0700 |
| `/docker/typetype/garage-meta` | `/data/typetype/garage-meta` | root:root 0750 |
| `/docker/typetype/garage-data` | `/data/typetype/garage-data` | root:root 0750 |

The original preparation set directory-root permissions. Current startup
expects restored directories to exist. Copies and restores must preserve the
numeric ownership, permissions and PostgreSQL/Garage contents consistently.

## Network verification

Read-only checks on Bandit on 2026-11-08 inspected all IPv4 route tables,
policy rules, and all rootful Podman network subnets. Existing networks were
`10.88.0.0/16` and PinePods' `10.92.0.0/24`; host routes to both `10.89.0.1`
and the proposed `10.90.0.1` made those candidates unsuitable.
`10.91.0.0/24` had no conflicting non-default route or Podman subnet, so
TypeType uses that subnet and gateway/DNS resolver `10.91.0.1` together.
Only the standard local/main/default policy rules were present.

Recheck immediately before cutover. `podman network create --ignore` does
**not** validate a preexisting `typetype` network: inspect its subnet, gateway,
and DNS configuration before allowing startup. No network was created during
repository preparation.

## Separately authorized cutover checklist

1. Finalize a recoverable backup and verify recovery before changing live
   services. **Ongoing backup destination and retention remain unresolved**;
   this change does not introduce a backup system. An old snapshot alone
   does not guarantee a current or application-consistent recovery point.
2. Coordinate both hosts' auto-upgrades and Services' container refresh/prune
   timers so they cannot restart writers or revert the migration. Inspect
   actual unit/timer state before deciding which operations are needed.
   Timer/service changes require separate authorization.
3. Create and verify the encrypted destination dataset, mount identity,
   recipient availability, network, and relay connectivity. Do not start
   destination containers against an empty dataset.
4. Quiesce ingress and stop **all TypeType writers**, including PostgreSQL
   and Garage. Take a consistent cold copy of all three directories as one
   migration set, preserving numeric ownership and permissions. Do not copy
   a running database or Garage metadata independently of its object data.
   Dragonfly queue state is not persisted or migrated; drain or explicitly
   accept losing queued/in-flight jobs before stopping writers.
5. Verify the copy and backup, then coordinate deployment of both prepared
   host outputs and startup. Keep the original source directories untouched
   for rollback. Reconfirm `/run/current-system`, relevant units, failed units,
   mount identity, and focused recent logs without displaying secret values.
6. Verify public TLS; unauthenticated rejection/redirect; authenticated login;
   application Authorization forwarding; playback and seek/range requests;
   download enqueue/completion/retrieval; WebSockets where used; and denial
   of direct relay access from unauthorized clients. Cut over only after
   those checks pass. Repository builds cannot establish these live results.

Rollback needs coordinated ingress/service changes. Once Bandit accepts new
writes, simply restarting the old source loses those writes: reconcile them
or explicitly accept that loss before rollback. Never run both writer sets.

## Repository checks

```sh
bash machines/bandit/services/typetype-storage-guard-test.sh machines/bandit/services/typetype-storage-guard.sh
bash machines/bandit/services/typetype-garage-verify-test.sh machines/bandit/services/typetype-garage-verify.sh
nix build .#nixosConfigurations.bandit.config.system.build.typetypeStorageGuardTest --no-link --no-update-lock-file
nix build .#nixosConfigurations.bandit.config.system.build.typetypeGarageVerifyTest --no-link --no-update-lock-file
nix build .#nixosConfigurations.bandit.config.system.build.typetypeDownloaderEnvTest --no-link --no-update-lock-file
nixfmt --check machines/bandit/configuration.nix machines/bandit/sops.nix machines/bandit/services/typetype.nix machines/bandit/services/nginx.nix machines/services/configuration.nix machines/services/sops.nix machines/services/services/nginx.nix
git diff --check
nix build .#nixosConfigurations.bandit.config.system.build.toplevel --no-link --no-update-lock-file
nix build .#nixosConfigurations.services.config.system.build.toplevel --no-link --no-update-lock-file
```

These commands build/test only; they do not deploy, copy data, create datasets,
change live timers, or authorize the final migration.

## Execution record — 2026-11-08 UTC

- Identity confirmed over strict, existing SSH trust: `basn@services` reported
  `services`; `basn@bandit` reported `bandit`. No host-key bypass was used.
- 16:17: both inactive upgrade services and active/waiting upgrade timers
  were persistently masked before deployment. See restoration below.
- Bandit: created `data/typetype`, `mountpoint=legacy`, mounted at
  `/data/typetype`; verified AES-256-GCM, encryption root `data`, key available.
  Created `typetype` network after rechecking routes/subnets:
  `10.91.0.0/24`, gateway/resolver `10.91.0.1`, DNS enabled.
- 16:19: stopped source web, server, downloader and token before storage;
  Redis had zero queue entries and zero keys after writers stopped. Stopped
  PostgreSQL, Garage and Dragonfly, and temporarily runtime-masked all seven
  source units. No queued jobs needed discarding.
- Created one cold archive containing `postgres`, `garage-meta`, `garage-data`
  with numeric owners/modes. Streamed it through two strictly verified SSH
  connections, without a local plaintext intermediate. Verified archive hash
  and `tar --compare` against source and restored destination before startup.
- Took `data/typetype@migration-cold-20261108T1615Z` before destination startup.
- 16:20: first Bandit switch; 16:22: scoped follow-up downloader fix deployed;
  16:23: Services switched to the Bandit relay. Source TypeType units are absent
  from its deployed configuration; temporary source-unit masks were removed.
  Original source directories remain identical to the cold archive.

### Deployed outputs and checks

Both outputs were rebuilt with `--no-update-lock-file`, copied with `nix copy`,
set as the remote system profiles, and activated via their exact
`bin/switch-to-configuration switch`. Both `/run/current-system` and the system
profile match:

```text
bandit:   /nix/store/fid8z650n8m6ak5fvbdblivgjhdhlx3d-nixos-system-bandit-26.05.20261106.57f1c89
services: /nix/store/15jih2kfqj2lv6mgf92a596x0k3xfjfi-nixos-system-services-26.05.20261106.57f1c89
```

- All seven containers running on Bandit, zero container restarts; none running
  on Services. Images do not configure container healthchecks, so this is not
  a claim of Podman `healthy` status. Neither host has failed systemd units.
- PostgreSQL 17.11 accepts connections. Exact per-public-table row counts in
  both databases match the stopped source (51 tables and one table respectively).
  Garage node-identity hashes match; Garage status succeeds. Dragonfly PONG,
  zero keys. Authenticated, SigV4-signed Garage bucket HEAD returns 200 without
  disclosing credentials or listing user objects.
- Bandit's SOPS deployment decrypts successfully using its recipient identity;
  `/run/secrets/typetype` is root-owned 0400. Runtime validation uncovered an
  inherited configuration bug: the pinned sops-nix ignores dotenv `key`
  selection, making S3 templates contain entire environment files. Removed
  those duplicate secret declarations/templates; downloader pre-start now
  generates only the two aliases in root-only `/run/typetype-downloader/s3.env`
  (directory 0700, file 0600). Missing/duplicate-key and output/permissions
  tests pass. Running downloader aliases match the intended keys; no rotation.
- Storage identity and all directory-root owners/modes match the table above.
  Web and all five version endpoints return 200 locally. Services-to-Bandit
  relay returns 200. Container ingress is bound only to `127.0.0.1:18082`.
- Public HTTPS validates TLS and returns Authentik 302 redirects for root/API
  paths, including an invalid bearer token; HTTP redirects to HTTPS.
  Unauthorized direct Bandit ingress, including spoofed forwarding headers,
  returns 403. No authentication, TLS or firewall controls were disabled.
- Both nginx configurations pass `nginx -t`. Authentik, PinePods and Muxarr
  units are active; existing public auth/pods/muxarr endpoints respond without
  gateway failures; existing pods/muxarr Bandit relays return 200.
- Bandit's first activation restarted the ZFS import oneshot because its
  ordering gained the TypeType mount. Despite having no export/stop command,
  its existing dependencies briefly remounted `/data/files` and restarted
  Muxarr. Both mounts and Muxarr recovered and were checked. Services' SSH
  restart trigger changed because Hermes' generated health list lost the
  TypeType containers; SSH policy did not change and SSH remained accessible.
- Focused recent server/downloader/Garage logs had zero lines matching
  error/exception/fatal/panic. Format checks, both scoped build tests and
  `git diff --check` pass. No commits, pushes, input/lock changes or reboot.

After these checks, the user reported that authenticated application functionality
works at `https://tube.basn.se` and authorized publication and merge to main.
This is manual user confirmation, not exhaustive automated coverage of
Authorization forwarding, playback/seek/range, WebSockets, or the download lifecycle.
No authorized application session was available to the agent; no jobs or writes
were manufactured to bypass this.

### Recovery material retained

```text
Services original: /docker/typetype
Services archive:  /docker/.typetype-migration-backup/20261108T1615Z/typetype-cold.tar
Bandit archive:    /data/typetype/.migration-backup/typetype-cold-20261108T1615Z.tar
Bandit snapshot:   data/typetype@migration-cold-20261108T1615Z
Archive bytes:     85288960
SHA-256:           12c6b082a5a988376cd41c374b587c335c57de7ee780437ebca065153fc94d40
```

Both archives are root-owned 0600 inside root-only 0700 directories. Source
storage/archive remain unencrypted, as before; Bandit's archive is encrypted
at rest. Both archives were verified; the restored databases actually started
and matched source table counts. These are cutover recovery points, not ongoing
backups. Ongoing backup destination/retention is still unresolved.

Each host retains root-only `/var/lib/typetype-migration/20261108T1615Z/` with
prior automation/system state, table counts, Garage identity hash, and protected
switch logs. Local build logs/output paths are under `/tmp/opencode/typetype-*`.
Rollback must stop Bandit first and reconcile post-cutover writes before
reviving Services; never simply reactivate the old source against stale data.

### Automation at the 2026-11-08 cutover

Prior states (both hosts' `nixos-upgrade.service` were inactive/dead, linked):

| Host/timer | Prior state | State at end of cutover |
| --- | --- | --- |
| Services `nixos-upgrade.timer` | enabled, active/waiting | persistently masked, inactive |
| Bandit `nixos-upgrade.timer` | enabled, active/waiting | persistently masked, inactive |
| Services `podman-prune.timer` | enabled, active/waiting | restored enabled, active/waiting |
| Services `podman-container-refresh.timer` | enabled, active/waiting | unchanged enabled, active/waiting |
| Bandit `podman-prune.timer` | linked, inactive/dead | unchanged linked, inactive/dead |

Source pruning was runtime-masked only for the copy/deployment, then restored.
Refresh was not paused: inspection confirmed it references only networkoptimizer,
speedtest and redbot, not TypeType. No new refresh timer was introduced.

NixOS manages `/etc/systemd/system` as a read-only store symlink on these hosts,
so the persistent masks were placed in the higher-priority writable
`/etc/systemd/system.control/`, not conventional `systemctl mask` locations.
Both service and timer masks survived both relevant configuration switches.
Bandit's masks were subsequently removed; see the observed state under
[pending rollout](#pending-rollout--typetype-go-1240).

### Services automation follow-up

Recheck Services' current unit state before acting on the cutover record. If
the cutover masks are still in place, confirm that publication was separately
authorized and upstream includes the host migration and downloader fix.
With explicit authorization to restore upgrades, run these commands on
Services via `ssh ... "bash -lc 'bash -s'"` or a Bash session:

```sh
sudo -n rm /etc/systemd/system.control/nixos-upgrade.service /etc/systemd/system.control/nixos-upgrade.timer
sudo -n rm /var/lib/typetype-migration/auto-upgrade-paused
sudo -n systemctl daemon-reload
sudo -n systemctl start nixos-upgrade.timer
systemctl show nixos-upgrade.timer nixos-upgrade.service -p Id -p LoadState -p ActiveState -p UnitFileState
```

The existing enabled timer links were preserved; no manual upgrade-service
start is needed. Check the next scheduled time: a persistent timer may trigger
promptly if an upgrade was missed. Leaving the masks indefinitely also delays
security updates, so publication/restoration requires follow-up.
