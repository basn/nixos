# TypeType on Bandit

The repository pins Bandit to [TypeType Go 1.25.0](#repository-update--typetype-go-1250).
The last recorded running version is 1.24.1, reverified during the
[December 26 recovery](#2026-12-2226-bandit-incident--leftover-rollout-pins).
The [2026-11-08 execution record](#execution-record--2026-11-08-utc) covers the
original migration from Services, including the user-confirmed authenticated
functionality at that time.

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

## Repository update — TypeType Go 1.25.0

The [1.25.0 release](https://github.com/TypeType-Video/TypeType/releases/tag/v1.25.0)
updates the web, Go server, token, and downloader images together. All four
GHCR indexes, Linux/amd64 manifests and image configs were hash-verified.
Upstream still uses PostgreSQL 17.12 and Garage 2.6.0; Bandit keeps those pins
and Dragonfly 2.2.1. The release keeps the Go health command and the existing
component ports.

The Go server applies
[PostgreSQL changes](https://github.com/TypeType-Video/TypeType-Server-Go/blob/v1.25.0/internal/db/migrations.sql)
at startup. They include Shorts and session data, index changes, and removal
of `recommendation_events` if present. The downloader tag adds no schema
migration. Keep any configured `JWT_SECRET`; if absent, 1.25.0 stores its
generated signing key in PostgreSQL. Rehearse the upgrade and rollback using
the [backup procedure below](#future-upgrades-and-rollback); switching back to
the 1.24.1 images alone will not undo these changes.

Upstream says the first start renews existing stream links once. Test Shorts,
subtitles, and playback through the existing authenticated ingress as well as
the download lifecycle. If using Play on TV, update the server before the
clients and test with TypeType TV 1.1.0 or TypeType for Apple TV 1.1.1 or later.
Bandit's mounted Nginx template continues to control the web routes and cache
headers; it does not pick up upstream's new `/assets/` cache rule automatically.

## 2026-12-21 upgrade — TypeType Go 1.24.1

Bandit generation 98 ran
[TypeType Go 1.24.1](https://github.com/TypeType-Video/TypeType/releases/tag/v1.24.1).
Four out-of-repository `80-typetype-rollout-generation.conf` systemd drop-ins
were removed, the TypeType services started, and the automatic PostgreSQL
schema migration completed without a fresh pre-upgrade backup. These drop-ins
were separate from the [older Garage readiness override](#garage-readiness-on-bandit).

All five Bandit loopback version endpoints reported 1.24.1. The relay from
Services returned HTTP 200, and unauthenticated public HTTPS returned an
Authentik HTTP 302 redirect. Authenticated functionality was not tested for
this upgrade.

On 2026-12-19, all five loopback endpoints reported 1.23.0, with the Go server,
Garage 2.6.0, and Dragonfly 2.2.1 running. All four
[1.24.1 image pins](../machines/bandit/services/typetype.nix) were hash-verified
on 2026-12-21 against the GHCR indexes, Linux/amd64 manifests, and image
configurations. The patch release fixes history deletion, comment author
names, and VPN exit recovery. The upgrade from 1.23.0 applied the schema
changes introduced in [1.24.0](https://github.com/TypeType-Video/TypeType/releases/tag/v1.24.0);
the PostgreSQL, Garage, and Dragonfly image pins were unchanged.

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

### 2026-12-22–26 Bandit incident — leftover rollout pins

The four rollout drop-ins removed on December 21 did not cover
`podman-typetype-postgres.service` or `typetype-postgres-init.service`. On the
next activation, systemd skipped both units because their remaining
`80-typetype-rollout-generation.conf` drop-ins used `ExecCondition=` to require
generation 95. Garage, its initializer, and Dragonfly still had generation pins
even though they were running; active units can still be skipped on a later
start.

On December 26, all five drop-ins were backed up, and only the generation 95
`ExecCondition=` directives were removed. Each retained
`ConditionPathExists=!/etc/typetype-rollout/hold`, and the Garage readiness
override was preserved. All seven containers came up, and the PostgreSQL
initializer verified both schemas. On recheck, all five loopback version
endpoints returned HTTP 200 and reported 1.24.1. The Services relay was restored,
and unauthenticated public HTTPS returned an Authentik HTTP 302 redirect.
Three stale Podman DNS answers for `typetype-server` still delayed some requests.
Authenticated playback and downloads were not tested.

After each rollout, check the effective `DropInPaths` and `ExecCondition`
properties for all TypeType units, including the initializers, network, and
storage units:

```sh
systemctl show -p Id -p DropInPaths -p ExecCondition \
  podman-typetype.service podman-typetype-server.service \
  podman-typetype-token.service podman-typetype-downloader.service \
  podman-typetype-postgres.service podman-typetype-garage.service \
  podman-typetype-dragonfly.service typetype-postgres-init.service \
  typetype-garage-init.service typetype-network.service typetype-storage.service
```

Inspect the referenced files, including any under `/etc/systemd/system.control/`.
Back up each affected file and remove only the confirmed obsolete rollout
directives. Keep drop-ins that also contain hold, mount, storage, or readiness
guards, and preserve those directives; the
[older Garage readiness override](#garage-readiness-on-bandit) has its own
retirement criteria. After any cleanup, reload systemd and repeat the effective
property check before completing rollout verification.

## Future upgrades and rollback

1. Recheck Bandit's upgrade units before publishing to `main` and coordinate
   the rollout so an automatic upgrade cannot apply the candidate before the
   backup and readiness checks. The push triggers build-cache CI;
   Bandit's upgrade service follows `main` independently of CI. Arrange a
   maintenance window and rehearse the upgrade and rollback against an
   isolated, restored copy of the current stores. Confirm the stored auth and
   encryption configuration will carry over as dotenv values; never rotate
   these keys as part of the upgrade.
2. Quiesce public ingress, drain the downloader queue (or explicitly accept
   in-flight and queued job loss), and stop the application writers. Verify
   Garage health while it is still running. Create and verify logical dumps of
   `typetype`, `typetype_downloader`, and cluster roles/globals. Then stop
   PostgreSQL, Garage and Dragonfly, and take a verified **cold** snapshot or
   backup of all of `data/typetype` at that same cutover point.
3. Before the authorized switch, verify the mounted storage and existing
   Garage approval marker. If the marker is missing, investigate the dataset
   and backup history before proceeding. Review the
   [PostgreSQL maintenance guidance](#postgresql-1712-maintenance) when changing
   the database image.
4. Activate the approved Bandit generation while ingress is still quiesced.
   [Check effective rollout drop-ins and conditions](#2026-12-2226-bandit-incident--leftover-rollout-pins).
   Verify all seven units, `sudo -n podman exec typetype-server /ko-app/typetype-server health`,
   readiness of both databases and Garage, and all five loopback version
   endpoints (`/api/version` and `/api/version/{web,server,token,downloader}`).
   They should report the target version. Before ending the maintenance window,
   verify strict unauthenticated denial/redirect and authenticated login,
   existing history and playlists, playback/seek/resume, event delivery, and
   the full download lifecycle through `https://tube.basn.se`. Check that the
   subscription feed recovers after a restart. Test linked accounts if used.
5. To roll back, quiesce ingress and stop the entire stack before changing
   generations. Preserve and reconcile post-upgrade writes or explicitly
   accept their loss. If startup migrated persistent state, restore the complete
   compatible pre-upgrade storage set before activating the prior generation,
   including Garage metadata **and** objects and the approval marker appropriate
   to that recovery point. A generation switch alone does not undo a schema
   migration. The 2026-12-21 upgrade produced no fresh pre-upgrade recovery point;
   verify what recovery material is available before planning a rollback.

The `/api/server/events` stream sends 15-second heartbeats and requests
unbuffered responses. The container and Bandit relays disable buffering, but
Services' public ingress does not explicitly do so. Verify prompt authenticated
event delivery through the full public path without bypassing Authentik.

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

Bandit's web, Kotlin server, token, and downloader image pins moved together from
1.21.0 to [1.22.0](https://github.com/TypeType-Video/TypeType/releases/tag/v1.22.0).
All four GHCR tag digests, Linux/amd64 manifests, and image configs were
verified on 2026-12-09. This update kept Kotlin and the PostgreSQL, Dragonfly,
and Garage pins and did not enable plugins or optional Twitch/Live. The
release changed YouTube playback and the download flow.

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
`ExecStartPre` drop-in named `90-typetype-garage-readiness.conf`. This was a
separate override from the four removed during the 1.24.1 upgrade. It runs
the read-only verifier before the legacy initializer only when the generated
unit fragment matches the one from generation 94. The legacy `ExecStart` is
unchanged and still runs its normal
commands after verification, including reapplying the existing grant. A
generation with the declarative verifier has a different fragment, so the
drop-in succeeds without running a duplicate verifier or replacing that unit's
`ExecStart`. The persistent drop-in was loaded without restarting TypeType;
the next boot was not exercised.

If the older override is still present, retire it only once the declarative fix
is active and rollback no longer needs boot protection for the legacy generation:

```sh
sudo -n rm -- /etc/systemd/system.control/typetype-garage-init.service.d/90-typetype-garage-readiness.conf \
  /var/lib/typetype-garage-verify/verify.sh
sudo -n rmdir -- /etc/systemd/system.control/typetype-garage-init.service.d \
  /var/lib/typetype-garage-verify
sudo -n systemctl daemon-reload
```

Check `podman-typetype.service` and the loopback version endpoints after cleanup.

### Historical repository update — TypeType 1.21.0

Bandit's web, Kotlin server, token, and downloader images moved together from
1.19.1 to [1.21.0](https://github.com/TypeType-Video/TypeType/releases/tag/v1.21.0).
All four tag digests and Linux/amd64 manifests and configs were verified against
GHCR on 2026-11-30. Upstream now defaults new installs to Go but keeps the server
on existing installs. Bandit kept Kotlin; the phone-as-TV-remote feature
requires Go and was outside this update. Optional Twitch/Live stayed disabled,
and the separately managed PostgreSQL, Dragonfly, and Garage pins were unchanged.

This update only changed the TypeType application image pins. The existing routes,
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
including device login, YouTube OAuth, and BiliBili session refresh.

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

The `/api/server/events` stream and `/api/admin/server/notice` routes introduced
in 1.18.0 use the existing API relay.

## PostgreSQL 17.12 maintenance

The earlier PostgreSQL image pin moved from 17.11 to 17.12 for
[CVE-2026-6460](https://www.postgresql.org/support/security/CVE-2026-6460/),
retaining the non-Alpine variant, data path and ownership. On 2026-11-15 the
Docker Hub index digest matched its locally calculated SHA-256 and its
linux/amd64 manifest/configuration was verified.

On 2026-12-22, the same-tag Debian Trixie rebuild was hash-verified and pinned
for both TypeType and Authentik. It retains PostgreSQL 17.12 and the existing
data layout; it does not require a PostgreSQL major upgrade.

For future PostgreSQL maintenance, follow the shared
[PostgreSQL maintenance gates](../machines/services/README.md#postgresql-security-maintenance-gate)
and [17.12 release notes](https://www.postgresql.org/docs/release/17.12/).
Back up **both `typetype` and `typetype_downloader`**, cluster roles/globals,
and consistent Garage metadata/objects; verify recovery using the target image.
The 2026-11-08 recovery material below is historical, not a fresh or recurring
backup. Ongoing backup destination/retention remains unresolved. Inventory C
extensions and preloads across every database and verify rebuilt target libraries
before deployment; live inventory is unknown.

## Storage layout and restore requirements

Bandit uses a single `data/typetype` ZFS dataset with **inherited encryption**
and `mountpoint=legacy`, mounted at `/data/typetype`. On restore, verify that
encryption is enabled, its encryption root is the intended parent, and its key
is available. `postgres`, `garage-meta`, and `garage-data` are ordinary
directories within that dataset.

The declaration neither creates nor encrypts a dataset. The storage service
requires the mount and checks the exact `findmnt` identity `data/typetype zfs`
at `/data/typetype`. Missing, wrong, stacked, or unreadable mounts fail closed.
Both persistent containers require the storage service and mount, repeat the
mount and data checks before startup, and bind their lifetime to the mount.
The identity guard does not verify ZFS encryption properties.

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

Recheck for conflicts when restoring or moving the stack.
`podman network create --ignore` does **not** validate a preexisting `typetype`
network: inspect its subnet, gateway, and DNS configuration before startup.

## Future cross-host moves

Follow the [upgrade and rollback procedure](#future-upgrades-and-rollback)
for backups, queue draining, and stopping writers. Coordinate both hosts'
auto-upgrades and any refresh/prune jobs that can affect the move. Verify
destination storage, SOPS recipient availability, network, and relay
connectivity before startup. Transfer all three storage directories as one
cold set, preserving numeric owners and permissions, and verify the copy.
Keep the original source intact for rollback.

Verify the running generations, units, mount identity, and focused logs.
Before ending the maintenance window, check public TLS, application
Authorization forwarding, WebSockets where used, and denial of direct relay
access from unauthorized clients, along with the application checks above. To revert a
move, coordinate the ingress changes and reconcile writes made on the
destination or explicitly accept losing them. Never run both writer sets.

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

These commands only build or test repository configuration. Local builds require
explicit authorization.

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
Bandit's masks were subsequently removed. After unmasking, both units were
loaded and inactive; the timer was enabled with no next run scheduled while
inactive. The cutover record does not establish either host's current timer
state. Recheck live units before future maintenance: starting a persistent
timer or rebooting can trigger a missed upgrade immediately.
