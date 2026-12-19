# PinePods

Bandit is configured with three rootful Podman containers: PinePods 0.9.3,
PostgreSQL 18.7, and non-persistent Valkey 9.2.2. The images are version and
multi-architecture manifest digest pinned in
`machines/bandit/services/pinepods.nix`. PostgreSQL and Valkey are on the
private `pinepods` Podman network and publish no host ports.

The PostgreSQL 18.7-alpine pin was refreshed on 2026-12-18 against the official
[PostgreSQL](https://hub.docker.com/_/postgres) Docker Hub registry: the index
digest matches a locally calculated SHA-256 and includes a verified linux/amd64
manifest and image configuration. The rebuild uses Alpine 3.25 and retains
PostgreSQL 18.7, Bandit's PGDATA and the Alpine PostgreSQL UID/GID `70:70`.
The [PinePods 0.9.3 release](https://github.com/madeofpendletonwool/PinePods/releases/tag/0.9.3)
was the latest stable release on 2026-12-19. Its Docker Hub tag matches the
pinned index SHA-256; the Linux/amd64 manifest and image configuration were
also hash-verified.

## Upgrading from 0.9.2 to 0.9.3

Upstream fixes seven security issues in 0.9.2 and earlier, including OIDC account
linking, script injection, and server-side requests to private addresses. Read
the release notes and complete the [deployment prerequisites](#deployment-prerequisites)
before pushing or deploying.

- **Back up and test rollback first.** The first startup applies about 20
  database migrations and can take longer on large libraries. Keep the 0.9.2
  image pin, a fresh pre-upgrade PostgreSQL dump and roles/globals, and a
  matching copy of the downloads off-host. Rehearse restoring that backup
  with 0.9.2 and test the 0.9.3 migration on a separate restored copy before
  rollout. After migration, rolling back requires restoring the pre-upgrade
  data; switching the image or NixOS generation alone cannot undo the schema
  changes.
- **Keep PostgreSQL and Valkey.** The new single-container SQLite mode is
  optional. The
  [0.9.3 Compose example](https://github.com/madeofpendletonwool/PinePods/blob/0.9.3/deployment/docker/compose-files/docker-compose-postgres/docker-compose.yml)
  still supports external PostgreSQL 18, Valkey and the same download and
  backup paths. Bandit's explicit database and Valkey hosts retain those
  backends; the existing database owner can connect to the maintenance
  database, so `DB_CREATE_DATABASE=false` is optional here. Valkey 9.2.2 stays
  pinned; the new client can use the configured Valkey host, and in-app
  notifications are now stored in PostgreSQL.
- **Review private feeds and media.** The server now blocks private addresses,
  including LAN, loopback, container networks and `100.64.0.0/10`, for feeds,
  episode audio and artwork. If legitimate content needs private access, use
  **Settings → Server → Trusted networks** for the specific host or network.
  Configured notification services and sync servers are unaffected.
- **Recheck Authentik sign-in and local recovery.** PinePods now binds accounts
  to the provider's subject. An existing OIDC-created account can link at its
  next sign-in; an unlinked password account requires a verified email claim or
  explicit linking after password sign-in. Bandit's Authentik provider uses the
  default email mapping, which reports `email_verified: false`. The existing
  PinePods `basn` account matches the upstream OIDC-created account marker, so
  it should link without a mapping change. Verify allowed and denied OIDC
  sign-in, local recovery login and self-registration denial after the upgrade.
- **Verify application behavior.** Check cold-start activation, `/api/health`,
  existing subscriptions and listening history, public and any trusted private
  feeds, downloads, playback and live task progress. The hosted search service
  is already compatible with 0.9.3.

## Upgrading Valkey to 9.2.2

On 2026-12-18, `9.2.2-alpine` was the latest stable Alpine release in the
official [Valkey](https://hub.docker.com/r/valkey/valkey) Docker Hub repository
and matched the `9-alpine` tag. The index, Linux/amd64 manifest, and image
configuration were hash-verified. The image retains `valkey-server`,
`valkey-cli`, and TCP port 6379. PinePods 0.9.2's
[upstream Compose example](https://github.com/madeofpendletonwool/PinePods/blob/0.9.2/deployment/docker/compose-files/docker-compose-postgres/docker-compose.yml)
still uses Valkey 8. The 0.9.2 Redis client uses standard commands for key
expiry, atomic OIDC state consumption (`GETDEL`), sets, and pub/sub; the
[Valkey 9.2.2 release notes](https://github.com/valkey-io/valkey/blob/9.2.2/00-RELEASENOTES)
and source review found no required connection or command changes for Bandit.

Bandit disables RDB snapshots (`--save ""`) and AOF (`--appendonly no`) and
mounts no Valkey data volume. Upgrading or rolling back starts with empty
Valkey state, so no RDB or AOF migration is needed. PostgreSQL and downloaded
media are unaffected. Replacing the container clears pending login state,
task history, and now-playing state, as well as notifications stored by 0.9.2;
finish active imports and refreshes before switching. After an authorized
deployment, check the Valkey `PING`, PinePods `/api/health`, a fresh Authentik
sign-in, and live task progress against the upgraded stack.

## PostgreSQL 18.7 maintenance gate

PostgreSQL 18.7 already addresses
[CVE-2026-6460](https://www.postgresql.org/support/security/CVE-2026-6460/).
Before deployment, follow the shared
[PostgreSQL maintenance gates](../machines/services/README.md#postgresql-security-maintenance-gate)
and [18.7 release notes](https://www.postgresql.org/docs/release/18.7/), including
C-extension/preload inventory in every database, target rebuilds, index review
(also parallel GIN builds with keys over 65535 bytes), and restore tests.
Take a fresh recoverable `pinepods_database` backup **and cluster roles/globals**,
plus downloads, and verify independent recovery with the target image first.
The daily logical `pg_dump` has 14-day same-pool retention, omits roles/globals,
and does not establish off-host recovery coverage. It is not an incremental
backup. On 2026-12-19, the running PostgreSQL already reported 18.7. Read-only
checks in all three connectable databases found only `plpgsql`, no non-system
C functions or configured preloads, and no non-system GIN or unconstrained
`bpchar` btree indexes. The recovery and restore requirements remain open.
Live operations need explicit authorization.

## Upgrading to 0.9.2

The [0.9.2 release notes](https://github.com/madeofpendletonwool/PinePods/releases/tag/0.9.2)
recommend upgrading from 0.9.1 to fix incorrect or missing episode audio URLs.
The first feed refresh repairs those URLs automatically while retaining listening
history. Server downloads made on 0.9.1 may contain HTML instead of audio and are
not repaired automatically: after an authorized deployment, inspect downloads for
`text/html` or XHTML content, then delete affected downloads through PinePods and
download them again. The forthcoming iOS app requires iOS 15 or later.
The 0.9.1 migration and backup warnings below still apply when upgrading from an
older release; this patch does not undo that migration.

## Upgrading to 0.9.1

Read the [upstream release notes](https://github.com/madeofpendletonwool/PinePods/releases/tag/0.9.1)
before an authorized deployment. This release fixes eight security advisories,
including OIDC, authorization, SQL injection, and SSRF issues affecting 0.9.0
and earlier. It also makes compatibility changes:

- Back up and verify recoverability first. The shared-feed/episode migration
  merges user copies irreversibly; upstream warns that pre-upgrade PinePods
  backups cannot be restored afterwards. Preserve a pre-upgrade logical database
  dump, downloads, and the matching old image pin for a separately tested rollback
  to the old version, not an in-place restore into the upgraded application.
- First startup may take substantially longer while migrations merge duplicates
  and feeds are read in full. Check migration progress and cold-start activation
  during deployment; the retained healthcheck retry window is not proof that a
  large library will migrate within that window.
- The gpodder sync API moves into the main API; port 8042 is removed (this
  configuration only publishes 8040 already). Sync apps using the account password
  must switch to app passwords from Settings → Podcast Sync. Existing sync tokens
  remain valid. External gpodder/Nextcloud users may need to re-enter their server
  settings, especially if they previously used "both" sync modes.
- `PINEPODS_REFRESH_CRON` is deprecated in favor of
  `PINEPODS_REFRESH_MAX_INTERVAL`; neither is overridden here. The configured
  hosted search and people services are already updated upstream for 0.9.1.
  The new AI companion is optional and is not enabled here.

The bootstrap and OIDC observations below explicitly referencing 0.9.0 are from
the original review. Later changes include web PKCE in 0.9.1, clearer errors
when OIDC login cannot start in 0.9.2, and provider-subject linking in 0.9.3.
Recheck provider initialization and browser/mobile OIDC after an authorized
upgrade.

Public HTTPS terminates on the `services` host at `https://pods.basn.se` and is
proxied to Bandit's port 80. Bandit's nginx only accepts that virtual host from
`10.1.1.8/32`, then relays to PinePods on `127.0.0.1:8040`. PinePods uses native
OIDC; this virtual host does not use Authentik forward auth. The trusted Bandit
hop preserves the client and original HTTPS forwarding headers normalized by
the public ingress rather than replacing the scheme with its local HTTP hop.

## Startup healthchecks

Podman runs the image's `/api/health` probe immediately on container startup.
With Podman 5.8.8 and 5.8.9, a failed probe during the image's startup grace
period still fails its transient systemd unit, even while container health
remains `starting`. Both an automatic upgrade and a manual activation on
2026-10-28 returned status 4 for this reason; PinePods became healthy on the
next probe. A healthy container later does not mean the activation succeeded.

Bandit overrides PinePods' health command and timeout. Each check retries
the same endpoint up to 31 times, with a two-second request limit and two-second
pauses between failures. Even immediate connection failures get a retry at
60 seconds. The worst case is 122 seconds, within a 135-second outer timeout.
Successful readiness returns immediately; persistent failure still returns
nonzero. The image's health interval, startup grace, and unhealthy retry count
are explicitly preserved because a command override resets Podman's defaults.
Ongoing failure detection can therefore take longer than
with the original five-second probe timeout. Database and Valkey readiness
checks remain separate and unchanged.

The 0.9.3 image still uses the same endpoint, interval, startup grace, and
retry count. Bandit now runs Podman 6.2.1, whose
[transient healthcheck units](https://github.com/podman-container-tools/podman/blob/v6.2.1/libpod/healthcheck_linux.go)
invoke `podman healthcheck run --ignore-result`. Retain the workaround until
a controlled cold start verifies successful activation with the stock probe,
including when it fails during startup grace.

## Deployment prerequisites

Do not push or deploy the enabled configuration until all prerequisites are
complete. Both hosts auto-upgrade from the repository, and missing datasets or
SOPS keys intentionally prevent an incomplete deployment from starting.

Before an explicitly authorized deployment:

1. Ensure `data/pinepods` and its child datasets exist on Bandit. They were
   created during the initial test deployment; do not recreate them. The
   original creation commands were:

   ```sh
   sudo zfs create -o mountpoint=legacy data/pinepods
   sudo zfs create -o mountpoint=legacy data/pinepods/postgres
   sudo zfs create -o mountpoint=legacy data/pinepods/downloads
   sudo zfs create -o mountpoint=legacy data/pinepods/backups
   ```

   Do not create a new pool or set a quota. The datasets inherit encryption from
   the existing `data` encryption root. Before switching, verify each reports
   `encryptionroot=data` and `mountpoint=legacy` without printing key material.
2. Confirm the encrypted SOPS documents contain Bandit's PostgreSQL bootstrap,
   application database, local administrator, and OIDC client secrets, plus the
   same OIDC client secret on `services`. Never place plaintext values in the
   repository, terminal history, documentation, or process arguments.
3. Confirm Authentik contains the existing user with username `basn`. The
   declarative blueprint creates a new `pinepods` group with that user, a
   confidential provider, the application, and a group-only application policy.
   If a group named `pinepods` already exists, the non-destructive `created`
   state preserves its membership and an administrator must add `basn` manually.
4. Verify routing preserves `10.1.1.8` as the source from `services` to Bandit.
   If the router starts applying source NAT, update Bandit's nginx ACL to the
   verified single ingress address before deployment; do not broaden it to a
   subnet.
5. Build both affected host outputs, then deploy only with explicit approval.

Read-only checks on 2026-12-19 confirmed that the four datasets are mounted,
inherit `encryptionroot=data`, and use `mountpoint=legacy`; the expected SOPS
keys and rendered files exist on both hosts. Authentik has the active `basn`
user in the `pinepods` group and the application has the enabled group binding.
From `services`, a Bandit ingress health request used `10.1.1.8` as its source
and returned HTTP 200; public HTTPS health also returned 200. Bandit was still
running PinePods 0.9.2 with PostgreSQL 18.7 and Valkey 9.2.2. The backup timer
had produced a same-pool dump; a fresh independent recovery copy, rollback
and migration rehearsals, and build validation have yet to be verified.

After the subsequent authorized unmask on `bandit` and `services`,
`nixos-upgrade.service` and `nixos-upgrade.timer` were both loaded and inactive
on each host. The timers remained enabled with no next run listed. Because the
timers are persistent, rebooting either host or starting its timer can trigger
an immediate catch-up upgrade if a scheduled run was missed.

The four mounts use legacy ZFS mount units. `pinepods-storage.service` has
`RequiresMountsFor` on every path and initializes ownership only after all
datasets are mounted, preventing writes into hidden directories on the root
filesystem. It sets the PostgreSQL dataset to Alpine's documented PostgreSQL
UID/GID `70:70` and does not use Podman's recursive `:U` remapping. Container
units require this service.

## Database and bootstrap

PostgreSQL stores `PGDATA` at `/var/lib/pgdata/pgdata` while the host dataset is
bound to `/var/lib/pgdata`, matching PostgreSQL 18's changed image volume. The
image bootstrap account is `pinepods_owner`; an init script creates the separate
non-superuser `pinepods` login and transfers ownership of only
`pinepods_database` to it. PinePods receives only the application credential.
The init script imports that credential with psql's `\getenv`, so it never
appears in the process argument list. Application readiness performs a real TCP
query as the non-superuser role; the official image's temporary initialization
server does not listen on TCP, so this cannot admit PinePods before init scripts
finish and the final server starts.
Changing the application password after database initialization also requires
an authorized `ALTER ROLE pinepods PASSWORD ...` operation; changing SOPS alone
does not rotate PostgreSQL's stored role password. The same caveat applies to
the bootstrap superuser and local administrator: their environment values are
initialization inputs, not automatic password-rotation mechanisms.

PinePods receives a SOPS-backed local recovery administrator password and
creates `basn-local` during the initial migration. This closes the unauthenticated
first-admin setup window before public ingress is useful and leaves a recovery
path if OIDC is unavailable. The recovery account uses a reserved email address
that cannot match the Authentik user, because PinePods can use email when
initially linking an OIDC identity to an existing account. Standard login
remains enabled deliberately.
Protect and rotate this credential; Authentik group restriction does not disable
local accounts or local login.

PinePods 0.9.0 initializes `AppSettings.SelfServiceUser` to `false`. Its public
`add_login_user` endpoint checks that setting and rejects registration while it
is false, so self-registration is disabled on a fresh deployment. Do not enable
the **Self Service User** administrator setting unless unrestricted local signup
is intended. Verify the public self-service status remains disabled after first
startup and after restores.

The OIDC provider is also initialized directly from PinePods environment
variables and cannot be removed in the UI. Its callback is exactly
`https://pods.basn.se/api/auth/callback`. PinePods 0.9.0 mobile clients store a
`pinepods://auth/callback` origin and PKCE verifier internally, but the server
still exchanges the authorization code as the same confidential client using
the HTTPS callback. Do not add a custom-scheme redirect or make the Authentik
client public.

OIDC role-to-admin mapping is disabled. Authentik's application policy is the
authorization boundary, so only members of `pinepods` may complete OIDC login;
OIDC users are ordinary PinePods users. The blueprint uses `state: created` for
the group, which adds `basn` only when creating the group and never overwrites
later membership changes. If the group pre-exists, add `basn` manually. Test
both an allowed user and an unbound user after deployment.

Rotating the OIDC client secret requires updating both hosts' SOPS values,
allowing the Authentik blueprint to reconcile the provider, and updating the
environment-initialized PinePods provider through an authorized database or UI
procedure. PinePods 0.9.0 skips environment initialization when that client ID
already exists, so changing SOPS and restarting alone is insufficient.

## Backups and restore

`pinepods-postgres-backup.timer` writes a daily custom-format logical dump to
`/data/pinepods/backups` and retains 14 days. PinePods may also place its own
exports there. This dataset is on the same encrypted pool as the database and
is not an independent backup.

The backup authenticates as the non-superuser over TCP to `127.0.0.1`; this
avoids the official image's local-socket trust rule. The password is inherited
into `podman exec` through its environment and is not included in command-line
arguments.

No Bandit snapshot or off-host replication policy currently covers these new
datasets. Before treating the service as durable, choose and implement an
explicit recursive snapshot and off-host replication target using the existing
repository patterns. That expansion is intentionally not included silently in
this change. Until then, copy and verify logical dumps off-host through an
authorized process.

For a restore, stop PinePods before changing its database, preserve the damaged
datasets and current snapshots, restore a selected `pg_dump` with the pinned
PostgreSQL major version, and verify database ownership remains with the
non-superuser `pinepods` role. Restore downloads separately as needed. Then
start PinePods and verify local recovery login, Authentik login, representative
subscriptions, and downloaded media. Every live stop/start, dataset operation,
restore, or deployment requires explicit authorization.

## Validation limits

A NixOS toplevel build validates module evaluation, generated systemd units,
nginx syntax, store paths, and SOPS key declarations. It does not pull or start
OCI images, initialize PostgreSQL, apply the Authentik blueprint, request a TLS
certificate, or exercise browser/mobile OIDC. Runtime verification therefore
still requires an explicitly authorized deployment followed by container health,
blueprint reconciliation, allowed/denied OIDC login, local recovery login,
self-registration denial, backup, and restore checks.
