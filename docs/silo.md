# Native Silo on Bandit and Services

Silo uses the native endpoint `https://silo.basn.se` and its own readiness gate.
The repository removes the standalone Jellyfin service and its public vhost;
see [Jellyfin retirement](#jellyfin-retirement) for data retention and verification.

## Rollout record

On 2026-12-09, Silo was rolled out in separately activated stages. The latest
verified stages were Bandit generation **88** (all ten media binds) and
Services generation **599** (direct `friends` admission). Silo, rclone and
Jellyfin were active on Bandit, and the Silo readiness file was present when
checked. This records the state at inspection, not a guarantee of current
readiness. The integration on `main` at the time carried the staged Silo and
Jellyfin configuration and retained `main`'s independent Attic migration/index
changes and Redbot image. The staged generations are not the exact `main` closures.

On 2026-12-09, Bandit generation **91** added automatic readiness to the
verified generation **90** baseline, preserving the existing Sonarr and Radarr
configuration. The established instance was enrolled before activation. The
switch restarted Silo and public HTTPS went from 200 to 503 and back to 200
without a manual runtime stamp. The release file survived the restart, the
bootstrap API still returned 404, and anonymous playback returned 401.
The host was not rebooted.

The pre-change ZFS snapshots below were observed on the hosts. The names
record UTC; host status commonly reports CET. These are dataset-wide recovery
points, not Silo-only backups, not proof of database consistency, and not an
instruction to roll back either dataset in place. Restoring a whole dataset
can affect unrelated applications and discard writes made since the snapshot.
They do not snapshot the Telia/FUSE source. Use tested independent backups
and confirm the recovery point and blast radius before any authorized restore.

| Host | Pre-change snapshot |
| --- | --- |
| Bandit | `data2/files@silo-private-pre-20261209T065521Z` |
| Services | `tank/docker@silo-private-pre-20261209T065521Z` |
| Bandit | `data2/files@silo-telia-friends-pre-20261209T072034Z` |
| Services | `tank/docker@silo-telia-friends-pre-20261209T072121Z` |
| Bandit | `data2/files@silo-swemovies-anime-pre-20261209T075243Z` |

A push starts CI but does not itself switch either host. Auto-upgrade is
independent of CI; both upgrade timers were inactive at the rollout inspection.
Recheck timer and service state before any planned switch. Generations before
automatic readiness use manual release. The rollout's timer state does not
establish a future activation time.

## Jellyfin retirement

The Bandit configuration drops the standalone Jellyfin service, its
`jellyfin-ffmpeg` package, and the service-managed firewall opening. Services
drops the `jellyfin.basn.se` vhost, including `/socket`. Silo keeps its native
ingress and explicitly sets `SILO_JELLYFIN_ENABLED=false`. The change leaves
`/data2/files/jellyfin` (including `config`) in place and preserves shared
media, the Plex user and group, and existing snapshots. Any data cleanup or
external DNS change is a separate operation.

After an authorized activation on both hosts, verify the expected generations,
that `jellyfin.service` is no longer loaded and TCP/8096 is no longer listening
on Bandit, and that Nginx on Services no longer has the Jellyfin vhost or its
upstream. The old hostname must no longer serve Jellyfin, regardless of
whether it still resolves. Check Plex and rclone on Bandit and verify Silo
readiness, public ingress and playback for an enrolled instance.

If Jellyfin needs to return, restore the matching pre-removal Bandit service
and Services vhost together in an authorized configuration rollback, using
the retained state. Verify the unit, HTTPS and playback only after that
rollback. Check both host generations before any Silo rollback: pre-retirement
generations can also bring back the standalone service or public proxy.

## What this revision declares

- Bandit is configured to run one rootful Podman omnibus image (Silo,
  PostgreSQL 18 and Redis, with Meilisearch disabled). The only host mapping
  is native HTTP `127.0.0.1:8185 → 8080/tcp`, on its own isolated Podman bridge
  `10.93.0.0/24`, with Silo pinned to `10.93.0.9`. The temporary test instance
  and `8184` are untouched.
  Do not admit other containers to the bridge. Confirm no subnet overlap.
- [`silo.nix`](../machines/bandit/services/silo.nix) pins the official Silo
  **build-4115** by its **Linux/amd64 child manifest** alone:
  `sha256:3bd7d60611e2504e803159796a8d65de4cda838dc06dafc58f3233efef289f46`.
  The GHCR `build-4115` registry tag points to index
  `sha256:9a454573863d5a61c36b982cc0addb82ec6232d932d00dd68d6e2447a64e7e87`.
  The index, child manifest, and image configuration were verified by SHA-256.
  The configuration digest is
  `sha256:24ff6535a95a8468cae2a2475fab90d9bd1fd4faa95779aea4922e0053ba9535`;
  it reports `linux/amd64`, `build-4115`, and revision
  [`3c018bbae4e7502a985c66cacaf4abdbd7a28707`](https://github.com/Silo-Server/silo-server/tree/3c018bbae4e7502a985c66cacaf4abdbd7a28707).
- Bundled state, transcode scratch and prepared downloads are separate bind
  mounts under `/data2/files/silo`: `config → /config`,
  `transcode → /tmp/silo-transcode`, and
  `download-artifacts → /tmp/silo-download-artifacts`. `/config` contains
  the database and app/plugin state. State is not written until the expected
  `data2/files` ZFS mount is verified; the state root is root-only. The image
  manages ownership under `/config` and the scratch mounts. No `:U`, no
  recursive changes to media. Review disk usage and set a prepared-download
  storage budget before enabling downloads; the upstream default is unlimited.
- The only media binds are these individual directories, all read-only:

  | Bandit source | Path to select in Silo |
  | --- | --- |
  | `/data/files/movies` | `/mnt/media/movies` |
  | `/data/files/movies4k` | `/mnt/media/movies4k` |
  | `/data/files/tvshows` | `/mnt/media/tvshows` |
  | `/data/files/swemovies` | `/mnt/media/swemovies` |
  | `/data/files/anime` | `/mnt/media/anime` |
  | `/mnt/telia/movies` | `/mnt/media/telia/movies` |
  | `/mnt/telia/movies4k` | `/mnt/media/telia/movies4k` |
  | `/mnt/telia/tvshows` | `/mnt/media/telia/tvshows` |
  | `/mnt/telia/swemovies` | `/mnt/media/telia/swemovies` |
  | `/mnt/telia/anime` | `/mnt/media/telia/anime` |

  Bind mounts do not configure Silo libraries automatically. After deployment,
  add newly available paths in Silo only as a separate approved action. They
  can be added as distinct libraries or as additional folders on corresponding
  existing libraries. Keep the existing paths.
  The container uses Plex's numeric UID/GID only for existing file access.
  Neither source parent, download directories, nor Jellyfin state is exposed.
  Verify representative files are readable under each selected path.
- Silo starts after `rclone.service` is ready and
  stops before it stops; a managed rclone restart also restarts Silo. Startup
  refuses a missing or stacked `/mnt/telia`, any identity other than the
  `encrypted:/files/` `fuse.rclone` root, and any Telia library that is a
  symlink, nested mount, another mount generation, or unreadable by the media
  UID/GID. This makes Telia a dependency of the entire Silo service, not just
  the remote libraries. Use the existing rclone unit for remounts rather than
  unmounting behind Silo's back. A start of rclone also requests a Silo start
  so Silo can recover from a dependency-blocked startup. After an unexpected
  outage, check the mount identity and both units if they do not recover.
- Only the Intel PCI render device is bound, through the colon-free udev
  alias `/dev/dri/silo-intel-render` (Podman's `--device` uses `:` as a
  separator). The apparent
  `/dev/dri/renderD128` **inside** the container is a fixed alias, not a
  selection of host `renderD128`. The startup check verifies PCI vendor,
  driver, DRM identity and mode; the host-local udev rule applies `0660
  root:render` permissions to the intended Intel render node only. The
  upstream omnibus `init-adduser` assigns its app user the bound device's
  numeric group. Explicit `qsv` selects Intel hardware encode, not automatic
  backend selection or a software-encode substitute. Upstream can still
  decode some inputs on CPU and use CPU for non-encode work. Verify an actual
  QSV playback session before release.
- Compatibility listeners, LAN discovery, node database access and signup are
  configured off. No UDP, DB, Redis, separate worker or compatibility port is
  published. The pinned release defaults **Direct connections** on and has
  no environment setting to lock it off; verify it is off in Settings and
  leave it off (also after restores). Do not enable port mapping or direct
  endpoint advertisements. The image's optional `NET_ADMIN` is not granted.
  The container stop grace is 120 seconds, within systemd's 150-second limit.
- Services terminates TLS at `https://silo.basn.se` and relays to Bandit
  `192.168.180.10:80`. Bandit permits only the verified Services source
  `10.1.1.8/32`, checks both local ingress gates, and relays to `127.0.0.1:8185`.
  The public proxy replaces client-supplied forwarding headers; both hops
  preserve native Authorization, cookies, Range/If-Range and WebSocket
  upgrades. There is no Authentik forward-auth interceptor. No new Bandit
  firewall port is opened. Public DNS/ACME are prerequisites, not changes
  made by this revision.

## Silo chat provider

After the Bandit change is active, configure Silo's chat provider as
**Custom OpenAI-compatible**. Set the base URL to
`http://192.168.180.10:8080/v1`, leave the API key blank, and select the model
ID returned by `/v1/models`. Verify with a small chat request from Silo.
[Strata](../machines/bandit/strata.md#network-and-admission) accepts Silo's
fixed bridge address; this does not add a public inference route.

## Credentials and Authentik

The two `secrets/silo.yaml` files are encrypted separately to the operator and
their respective host under `.sops.yaml`. Bandit alone has `silo-master-key`;
both hosts have the same `silo-oidc-client-secret`. Bandit binds its root-only
runtime files read-only, and the image's `FILE__` loader supplies them in the
container. The master key must remain stable and backed up separately from
database dumps; there is no safe fallback if it is lost. The Authentik worker
receives the client secret through a root-only rendered SOPS environment file.
Never print secrets, dump container environments, or paste credentials into
shell arguments. Coordinate OIDC rotation on both hosts and verify blueprint
reconciliation and Silo provisioning before reopening the gate.

The [blueprint](../machines/services/services/authentik-blueprints/silo.yaml)
declares a confidential `silo` client and an application-only admission policy
for direct members of the existing Authentik `friends` group. It looks up group
membership by the verified group UUID and exact name; a missing, renamed or
recreated group will not match. Native Authentik group bindings also accept
inherited membership. The 2026-12-09 inspection found one active direct
member and another active account that only inherited membership via a child
group, so the policy deliberately checks direct membership only. It does not
change either group's membership or map any Silo roles.

The existing Authentik RS-signed certificate and default consent and
invalidation flows must exist. Silo uses the trailing-slash issuer
`https://auth.basn.se/application/o/silo/` and an exact HTTPS callback:
`https://silo.basn.se/api/v2/auth/oauth/callback`.

### Admission policy rollout and rollback

- When migrating from the legacy blueprint, keep the public gate closed.
   Confirm the `friends` UUID and exact name still agree and the legacy `silo`
   group is empty, including inherited membership. The only existing Silo
   application binding should be the order-0 legacy binding or its intended
   replacement, and the policy name must be unused or already belong to this
   policy. Stop if anything else occupies the slot. The blueprint replaces only
   the legacy binding, not the group itself, in the same import transaction.
- Reapplying `Silo` in the Authentik UI loads the blueprint currently mounted
   read-only by the worker. A UI/API-only edit or one-off import does not replace
   that source; a later apply can undo the edit. For a policy-only change, use an
   authorized Services activation to update the Nix-managed file. Do not edit
   the database, replace the mount out of band, or layer a second blueprint.
- After activation, verify Authentik reports the file-backed `Silo` blueprint
  reconciled and there is exactly one enabled, non-negated, non-dry-run
  application binding, at order 0, for `Silo - direct friends admission`.
  Confirm Authentik allows a direct member and denies a child-group-only
  member and a nonmember. Verify successful Silo OIDC sign-in yields an
  ordinary user, not an administrator, when the callback can be exercised
   through the approved route. Leave local Silo credentials and
  account links unchanged. Do not open the gate as part of this policy change.
- To roll back, close the public gate first. Under separate authorization,
  restore the old Services generation. Do not rely on the previous blueprint
  alone: it does not explicitly clear a previously set policy reference.
  Through the Authentik API, update the existing verified Silo order-0
  binding in one request: set `group` to the verified empty `silo` group,
  `policy` and `user` to null, and keep the binding enabled, non-negated and
  not dry-run. Do not delete the binding first: Authentik permits unbound
  apps by default. Reapply the previous file-backed blueprint, then verify the
  binding names only the old group, Silo still uses **All**, and sign-in is
  denied. Leave both groups untouched. Revoking admission does not revoke
  previously issued Silo sessions.

### Silo OIDC provisioning

The [Silo deployment file](../machines/bandit/services/silo-oidc.yaml) requests
[`silo.auth.oidc` v0.3.1](https://github.com/Silo-Server/silo-plugin-auth-oidc/releases/tag/v0.3.1).
This was still the latest release in the official catalog on 2026-12-19 UTC.
The Linux/amd64 binary matches the SHA-256 in the
[official release descriptor](https://github.com/Silo-Server/silo-plugins/blob/5d795d3b70693f2aed73648c95b57d829ddbfcb3/releases/silo.auth.oidc/0.3.1.json)
and the upstream checksums file. The plugin manifest changes only the
version; Silo verifies the signature bundle at installation.
The deployment file sets `callback: stable`. At the pinned server revision,
[provisioning applies that callback mode](https://github.com/Silo-Server/silo-server/blob/3c018bbae4e7502a985c66cacaf4abdbd7a28707/internal/plugins/provision_binding.go),
and [the upstream callback test](https://github.com/Silo-Server/silo-server/blob/3c018bbae4e7502a985c66cacaf4abdbd7a28707/internal/apiv2/oauth_handshakes_test.go)
confirms the fixed v2 path. Do not register a wildcard, the installation-ID
callback, a loopback callback, or a mobile URI. Silo redeems the code as the
confidential client; verify native/browser flows before relying on them.
Check the plugin installation is verified, version `0.3.1`, running, and
provisioning is `applied`; the native UI should show the exact callback above.
Users admitted by Authentik auto-provision as ordinary Silo users. Group
membership gates new Authentik sign-ins; this configuration does not request
offline refresh tokens. On offboarding, also revoke/disable the Silo account
and its sessions rather than assuming Authentik group removal revokes
already-issued Silo tokens.

## Upgrading from build-3948 to v0.24.1

The [v0.24.1 release](https://github.com/Silo-Server/silo-server/releases/tag/v0.24.1)
was pinned to the Linux/amd64 child manifest
`sha256:24d825c431cc217b9231040c45b1ab4598120dc8608c8cc00b05e22e2ef835ca`.
The verified `0.24.1` index was
`sha256:21c6d5087aa5df480e1512c8681f8b4951bfd150bb76f7c4743abdf9cb5c1f86`
and the verified image configuration was
`sha256:7c93085ec9d3c543d55c5185dfd8b7241a48bfcfc6a8bbbaa7a0c9bea112bfce`.
The configuration reported `linux/amd64`, `0.24.1`, and revision
[`878cd81c9c73fa17494292ac6c96f02f61e74619`](https://github.com/Silo-Server/silo-server/tree/878cd81c9c73fa17494292ac6c96f02f61e74619).

The pin before v0.24.1 was **build-3948**, added on 2026-12-28:
`sha256:7d764e0cfd58f7541495949ff4da070719f81f780274b0fc17095c6a5cfb6e40`
(Linux/amd64). Its verified index was
`sha256:02ca0dd7563686c459aff7d48ae3fd44a353cc4217781d0a3e75dbc058799fcd`
and its image configuration was
`sha256:a60e6d3c303b4a7cbddb0afaff6afc8db137e4306427569da394bc21af51fac4`.
The matching
[upstream CI and Docker image workflow](https://github.com/Silo-Server/silo-server/actions/runs/52226850293)
passed for that build.

The
[source comparison](https://github.com/Silo-Server/silo-server/compare/3d87145415c1829d2ec5f761f5305a36c74d3898...878cd81c9c73fa17494292ac6c96f02f61e74619)
from that pin includes PostgreSQL migrations beyond the release notes'
comparison with v0.24.0. The omnibus image retains PostgreSQL 18,
`/config/postgres/data`, bundled Redis, and FFmpeg `8.1.3-silo8`. The existing
OIDC provisioning and the setup, provider-discovery, and plugin PNG routes
used by readiness remain compatible in upstream source.

Allow extra time on the first start for the pre-upgrade backup and the
episode sort migrations, especially for large TV libraries:
[`20261228094857`](https://github.com/Silo-Server/silo-server/blob/v0.24.1/migrations/sql/20261228094857_episode_direct_file_sort_keys.sql)
locks the catalog tables for the backfill and stores sort-key overrides
where directly linked files differ from all serving files;
[`20261229182459`](https://github.com/Silo-Server/silo-server/blob/v0.24.1/internal/database/episode_file_sort_indexes_migration.go)
then builds four indexes concurrently for ascending and descending bitrate
and resolution sorts. Startup can defer these two migrations if the catalog
is busy. Readiness can pass while they remain pending; check startup logs
for both migration results and verify sorting on representative TV libraries.
Another startup can retry deferred work. Test a known HE-AAC title after
the next library scan re-probes affected files.

Before any push that could reach Bandit's auto-upgrade, verify a restorable
PostgreSQL backup, the `/config` backup, and the separately stored master
key. Silo's automatic [before-upgrade backup](https://github.com/Silo-Server/silo-server/blob/v0.24.1/docs/architecture/backups.md#before-upgrades),
when taken, contains a database dump without the restore set or blob files.
Retain an independent pre-upgrade recovery point covering the associated
application files and any configured blob storage. To roll back after
migrations run, use the previous verified image and compatible pre-upgrade
state together. Use the [maintenance hold](#public-enrollment-and-maintenance-hold)
and [private verification procedure](#private-verification-release-and-recovery)
to verify readiness, OIDC, playback and Intel QSV before reopening ingress.

## Upgrading from build-3801 to build-3880

The [source comparison](https://github.com/Silo-Server/silo-server/compare/8d254e5bca4ea0e11d852de6b25b97c8f240c0f2...fafe3c07cbc5bfc9bddd801a335a4cc1007a86f3)
adds 50 startup PostgreSQL migrations, mostly for Live TV (off by default),
plus download tracking and other changes. Allow extra time for the startup
backup and migrations, including indexes. The omnibus image retains
PostgreSQL 18 at `/config/postgres/data`, bundled Redis and FFmpeg
`8.1.3-silo8`, and updates Intel QSV runtime discovery. The removal of legacy
`silo.yaml` import does not affect Bandit's `SILO_CONFIG_FILE` plugin
provisioning or stable OIDC callback. The readiness routes are unchanged.

Before any push that could reach Bandit's auto-upgrade, verify recoverable
PostgreSQL and `/config` backups and the separately stored master key. The
automatic [before-upgrade backup](https://github.com/Silo-Server/silo-server/blob/fafe3c07cbc5bfc9bddd801a335a4cc1007a86f3/docs/architecture/backups.md#before-upgrades)
is database-only when it runs. Keep the pre-upgrade recovery point for
rollback: build-3801 cannot read the new version-10 selective restore sets,
and must not be pointed at the migrated database. Use the
[maintenance hold](#public-enrollment-and-maintenance-hold) and
[private verification procedure](#private-verification-release-and-recovery)
to check readiness, OIDC, playback and Intel QSV before reopening ingress.

## Earlier upgrade from build-3631 to build-3801

The [source comparison](https://github.com/Silo-Server/silo-server/compare/97820b4471e049c2bc377cdf0ad35bb55488a65e...8d254e5bca4ea0e11d852de6b25b97c8f240c0f2)
adds 17 PostgreSQL SQL migrations, including backfills, playback control and
history, activity and match-queue indexes, and library collection statistics.
Startup can apply previously missing migrations out of order. Allow extra
time for the first start to run the backup, migrations and index work.
The [omnibus image](https://github.com/Silo-Server/silo-server/blob/8d254e5bca4ea0e11d852de6b25b97c8f240c0f2/docs/architecture/omnibus-image.md)
retains PostgreSQL 18 at `/config/postgres/data`, bundled Redis and FFmpeg
`8.1.3-silo8`. Bandit already runs the omnibus image, so the upstream
split-Compose migration procedure does not apply.

Before any push that could reach Bandit's auto-upgrade, verify recoverable
PostgreSQL and `/config` backups and the separately stored master key. The
automatic [before-upgrade backup](https://github.com/Silo-Server/silo-server/blob/8d254e5bca4ea0e11d852de6b25b97c8f240c0f2/docs/architecture/backups.md#before-upgrades)
is database-only. If rolling back after migration, use the verified pre-upgrade
recovery point rather than assuming the old image can use the migrated database.
Use the [maintenance hold](#public-enrollment-and-maintenance-hold) and
[private verification procedure](#private-verification-release-and-recovery)
to check readiness, OIDC, playback and Intel QSV before reopening ingress.

## Earlier upgrade from build-3589 to build-3631

The [source comparison](https://github.com/Silo-Server/silo-server/compare/117e792bf8784d50f7813f7403e4c92d9a92a422...97820b4471e049c2bc377cdf0ad35bb55488a65e)
adds three startup PostgreSQL schema migrations for watchlist arrival tracking,
retry scheduling, and passkey approvals. The omnibus image retains PostgreSQL
18 and updates FFmpeg to `8.1.3-silo8`. Before activation, coordinate Bandit's
auto-upgrade and verify recoverable PostgreSQL and `/config` backups and the
separately stored master key. Silo's automatic
[before-upgrade backup](https://github.com/Silo-Server/silo-server/blob/97820b4471e049c2bc377cdf0ad35bb55488a65e/docs/architecture/backups.md#before-upgrades)
is database-only. If rolling back after migration, use the verified pre-upgrade
recovery point rather than assuming the old image can use the migrated database.
Use the [maintenance hold](#public-enrollment-and-maintenance-hold) and
[private verification procedure](#private-verification-release-and-recovery)
to check readiness, OIDC, playback and Intel QSV before reopening ingress.

## Earlier upgrade from build-3560 to build-3589

The [source comparison](https://github.com/Silo-Server/silo-server/compare/7d4858285c2a2e7a7fdf510d3201240238d8c25c...117e792bf8784d50f7813f7403e4c92d9a92a422)
adds application migrations for custom tags, native resume samples, task
timestamps, and deferred movie extras. Before publishing, coordinate Bandit's
auto-upgrade and verify the pre-upgrade recovery point. Use the existing
[maintenance hold](#public-enrollment-and-maintenance-hold) and
[private verification procedure](#private-verification-release-and-recovery)
for an authorized activation.

## Earlier upgrade from build-3552 to build-3560

The omnibus build retains PostgreSQL 18 at `/config/postgres/data`, bundled
Redis, FFmpeg `8.1.3-silo7`, and the Intel QSV runtime selection. The new
[key-based proxy-node mode](https://github.com/Silo-Server/silo-server/blob/7d4858285c2a2e7a7fdf510d3201240238d8c25c/docs/update-to-1.0.md#proxy-nodes)
requires coordinated updates for distributed Silo installations. Bandit runs
one integrated server with no separate Silo nodes; the Nginx ingress hops do
not use Silo's proxy-node mode. The upstream changes also affect native stream
serving and playback revocation, so verify direct play, an authenticated
byte-range seek, and a real QSV transcode after activation.

The one new application
[migration](https://github.com/Silo-Server/silo-server/blob/7d4858285c2a2e7a7fdf510d3201240238d8c25c/migrations/sql/20261218151113_add_custom_overlays.sql)
adds custom card overlay tables, indexes, and a trigger. The integrated server
applies it before opening its HTTP listener. Verify restorable pre-upgrade
backups of PostgreSQL and `/config` and the separately stored master key. If
rollback is needed after migration, use the pre-upgrade recovery point rather
than assuming the old image can use the migrated database.

Before putting this update on `main`, account for Bandit's configured
auto-upgrade timer: it can activate the update independently of CI. Set the
[maintenance hold](#public-enrollment-and-maintenance-hold) before an authorized
activation. The OIDC version, stable callback, and setup, provider-discovery,
and plugin PNG routes used by readiness are unchanged in upstream source.
Follow the [private verification and recovery procedure](#private-verification-release-and-recovery)
to verify readiness, break-glass recovery, and the Authentik binding before
reopening ingress. Test end-to-end Authentik sign-in on an approved route that
can reach the registered HTTPS callback.

## Earlier upgrade from build-3536 to build-3552

The omnibus image retains PostgreSQL 18, the `/config` layout, the Intel
QSV runtime selection, and FFmpeg `8.1.3-silo7`. No database migration files
changed between these revisions. The refresh also updates the OIDC plugin to
0.3.1. Use the existing
[private verification and recovery procedure](#private-verification-release-and-recovery)
to check readiness, local recovery, OIDC, and QSV before releasing ingress.

## Earlier upgrade from build-3494 to build-3536

The omnibus image still uses PostgreSQL 18 at `/config/postgres/data`; no
PostgreSQL major-version upgrade is needed. The omnibus startup scripts,
secret-file loader, and Intel QSV runtime selection are unchanged. The
image updates FFmpeg to `8.1.3-silo7` and refreshes the Intel OpenCL runtime;
verify real QSV playback after activation. The OIDC declaration and the
setup, provider-discovery, and PNG asset routes used by readiness remain
compatible in upstream source.

Silo applies new application schema migrations before opening its HTTP
listener. These include session and device sign-in changes and index builds
on media and other tables. The first start can take longer; the readiness
gate stays closed until the setup, provider, and asset checks pass.
[Sync v2](https://github.com/Silo-Server/silo-server/blob/c1871ac89fca9c1a033293eae77bd29bb8fd2e02/docs/architecture/app-keys.md#sync-v2-key-retirement)
retires any v1 Sync keys and their sessions even though new Sync enrollment
is off by default. This retirement targets key-backed sessions; the
`build-3494` source does not include v1 Sync enrollment.

Verify a restorable pre-upgrade PostgreSQL backup, `/config` backup, and
separately stored master key. See the upstream
[before-upgrade backup and migration behavior](https://github.com/Silo-Server/silo-server/blob/c1871ac89fca9c1a033293eae77bd29bb8fd2e02/docs/architecture/backups.md#before-upgrades).
If a rollback is needed after migrations have run, use the pre-upgrade
recovery point rather than assuming the old image can use the migrated
database. For private verification, set the maintenance hold before
activation, then verify readiness, local recovery, OIDC, and QSV before
reopening ingress.

## Updating the media binds

Media bind changes on Bandit do not configure Silo libraries. Before an
authorized switch, confirm the intended Bandit revision has built successfully
and check for a racing auto-upgrade. If the change needs private verification,
set the [maintenance hold](#public-enrollment-and-maintenance-hold) before
switching. Otherwise an enrolled host will reopen automatically once the
restarted service passes readiness.

After the switch, confirm the expected Bandit generation, healthy Silo and
rclone services, and the expected read-only child binds with no source parent
bind. Verify private Silo setup, plugin health and representative file reads,
including on the new roots. Clear the hold only after these checks pass and
reopening is authorized. If the instance was private before the change, leave
it private.

## Public enrollment and maintenance hold

Bandit serves public requests only when both `/var/lib/silo-ingress/released`
and `/run/silo/public-ready` are present. Only root can write either gate.
The release decision lives outside the application dataset, survives restarts
and reboots, and is absent on first activation. Nginx checks it on every new
request, independently of the readiness service.

`silo-readiness.service` runs after and stops with `podman-silo.service`.
After mount and container startup checks, it probes the loopback HTTP API with
bounded requests. It requires `200` and JSON from `/api/v2/system/setup` with
`needs_setup: false` and `wizard_completed: true`, plus the Authentik OAuth
provider and its native sign-in path from `/api/v2/auth/providers`. It also
requests a known embedded asset from that installation's plugin RPC. This
works with on-demand plugin activation and tests the local route without
starting a login or using a credential. It does not prove that Authentik is
reachable, that its admission policy works, or that token exchange succeeds.
The manual commissioning and recovery checks still verify those properties.

Failed or timed-out probes keep the gate closed or clear it and retry after
five seconds; a slow startup does not restart the container. A service stop
clears the runtime gate, and a new start must check readiness again. The
checker also logs the change between ready and waiting; use
`journalctl -u silo-readiness.service -b` on Bandit for these transitions.

- **Enroll the established instance once:** after the new Bandit closure has
  been activated under authorization, confirm the expected generation,
  verify the private readiness and Silo/Authentik configuration below, and
  confirm the public URL stays at 503 with no release file. Then, on Bandit,
  run `sudo install -o root -g root -m 0644 /dev/null /var/lib/silo-ingress/released`
  and verify `https://silo.basn.se`. Routine restarts and reboots require no
  further enrollment. A fresh setup stays private until both setup and this
  explicit release are complete.
  For an already-released, verified legacy instance, an authorized migration
  can enroll immediately before the switch so that the switch itself tests
  automatic recovery. Create the directory with
  `sudo install -d -o root -g root -m 0755 /var/lib/silo-ingress` and use the same
  enrollment command. Confirm the new service creates its own runtime gate.
- **Hold for maintenance, restores, or auth changes:** on Bandit, run
  `sudo rm -f /var/lib/silo-ingress/released` and verify public 503 before
  changing anything. Probes may still report that private Silo is healthy;
  they cannot recreate the release decision. A hold blocks new public
  requests but does not disconnect already established streams or WebSockets.
  Stop Silo as part of an authorized restore that requires quiescence, and
  keep it stopped while changing data; a separate managed rclone start can
  request Silo again.
- **Resume after a hold:** verify the running instance privately, including
  restored setup and authorization state, and check the current readiness
  unit. Recreate `/var/lib/silo-ingress/released` with the enrollment command
  only after those checks pass and reopening is authorized. Do not manually
  create the runtime gate.

## Private verification, release and recovery

1. Retain the current, verified Bandit and Services generations and verify
   Silo and Authentik recovery. Check both upgrade timers/services for a
   racing activation.
2. Verify Intel graphics first: `lspci -nnk -s 00:02.0`, then on Bandit
   `readlink -e /dev/dri/by-path/pci-0000:00:02.0-render`. Expect Intel
   (`0x8086`), driver `i915` or `xe`, and an Intel DRM render character
   device, not NVIDIA. Verify `stat -Lc '%a %U:%G'` on that link gives
   `660 root:render` and the `silo-intel-render` alias resolves to the same
    node once the scoped udev rule is active. The rollout verified an Intel
    UHD 770 with `i915`. A missing or
   different device is a hard stop, not permission to change passthrough to
   NVIDIA or software. Check healthy, correctly mounted ZFS datasets, free
   space, source routing, DNS/ACME readiness and required secrets without
   dumping secret files.
3. Before initial bootstrap or a recovery with uncertain readiness, keep the
   Silo release gate closed. Use a trusted Bandit SSH account and keep the
   forward local to the workstation:

   ```sh
   ssh -NT -o ExitOnForwardFailure=yes -L 127.0.0.1:8185:127.0.0.1:8185 bandit
   ```

   Bandit's local processes can reach its loopback listener. Bootstrap only
   while access to Bandit and to the workstation's loopback is trusted.
   Open `http://127.0.0.1:8185/setup` privately. Create the first Owner with
   a unique strong local credential in the password vault and complete the
   wizard. The relay never exposes `/api/v2/auth/setup`, even when released;
   this build has retired the old v1 setup API.
   Verify `GET http://127.0.0.1:8185/api/v2/system/setup` returns
   `needs_setup: false` and `wizard_completed: true`. Mark a dedicated
   local administrator as **break-glass** and test private `/login?local=1`
   recovery. Keep at least one such account and do not link it to Authentik.
   Leave local password login enabled during OIDC validation. After proving
   recovery and OIDC, disable ordinary local password login if desired; the
   pinned Silo's [break-glass route and local-login recovery CLI](https://github.com/Silo-Server/silo-server/blob/7d4858285c2a2e7a7fdf510d3201240238d8c25c/docs/architecture/external-sign-in.md)
   remain available by privileged access.
4. Verify the local and Telia library mounts and permissions, actual
   Intel-encoded playback, private direct-play and transcode behavior,
   compatibility/direct connection settings, and that no other ports are published:
   `sudo podman port silo` should list only `8080/tcp -> 127.0.0.1:8185`.
   Check for a healthy container, a healthy dedicated bridge, and no
   systemd failures. Confirm ingress returns 503 while the gate is closed.
   Verify the Silo admission policy and strict callback binding as described
   above; do not change group membership as part of verification.
5. After Owner setup, break-glass recovery, serving, and the Authentik policy
   are verified, follow the [enrollment procedure](#public-enrollment-and-maintenance-hold).
   Validate public TLS, an allowed and denied Authentik user, no anonymous
   playback/signup, native client auth, WebSockets, an authenticated byte-range
   seek, and a real QSV transcode. From a host other than Services, a direct
   request to Bandit with `Host: silo.basn.se` must be denied while ingress is
   open. If a check fails, set the maintenance hold and verify Silo privately
   before reopening ingress.

Rollback: set the maintenance hold first. Before an authorized rollback to a
generation with the legacy Nginx gate, stop `silo-readiness.service` and ensure
`/run/silo/public-ready` is absent: the legacy configuration checks only that
file. If authorized, stop `podman-silo` or restore the affected host's prior
known-good generation. For an Authentik rollback, also follow the admission
policy procedure above. Verify the expected Silo gate behavior, then re-run
private setup-state and authorization checks before reopening ingress. Do
not delete, overwrite or roll back application data just to revert
configuration. Take and test independent backups of `/config`, PostgreSQL and
the encryption key; cache/scratch and prepared downloads have different
recovery requirements. Close the gate before restores.

## Offline validation

Use installed tools only. The loopback fixture uses Python 3, Bash, curl and
jq. From a tracked checkout containing the candidate:

```sh
nixfmt --check machines/bandit/{configuration,services/nginx,services/silo}.nix \
  machines/services/{sops,services/authentik,services/nginx}.nix
git diff --check
python3 -B tests/silo-readiness.py
bash scripts/validate-flake.sh --host bandit --host services
nix eval --offline --no-write-lock-file --no-update-lock-file \
  --option allow-import-from-derivation false --json \
  .#nixosConfigurations.bandit.config.virtualisation.oci-containers.containers.silo.ports
```

The runner guards against imports from derivations but can download missing
evaluation inputs. Add `--offline` to direct `nix eval` as above when inputs
are already available. Git-flake evaluation cannot see new untracked files:
for an uncommitted candidate, use `path:.#…` for direct `nix eval` or run the
standalone runner against a temporary non-Git copy of the candidate. None of
these checks starts Podman, validates firmware, triggers Authentik blueprints,
obtains TLS or exercises clients.
