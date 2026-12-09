# Native Silo alongside Jellyfin (Bandit and Services)

**Jellyfin is not being retired.** Its Bandit service, data paths and
`jellyfin.basn.se` vhost remain unchanged. Silo uses its own native endpoint,
`https://silo.basn.se`, and its own readiness gate.

## Rollout record

On 2026-12-09, Silo was rolled out in separately activated stages. The latest
verified stages were Bandit generation **88** (all ten media binds) and
Services generation **599** (direct `friends` admission). Silo, rclone and
Jellyfin were active on Bandit, and the Silo readiness file was present when
checked. This records the state at inspection, not a guarantee of current
readiness. The integration on `main` carries the staged Silo and Jellyfin
configuration but retains `main`'s independent Attic migration/index changes
and Redbot image. The staged generations are not the exact `main` closures.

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
Recheck timer and service state before any planned switch, and allow time for
private validation and manual gate reopening if Bandit restarts Silo. Do not
treat the rollout's timer state as a repository setting or infer a future
activation time from it.

## What this revision declares

- Bandit runs one rootful Podman omnibus image (Silo, PostgreSQL 18 and Redis;
  no Meilisearch). The only host mapping is native HTTP
  `127.0.0.1:8185 → 8080/tcp`, on its own isolated Podman bridge
  `10.93.0.0/24`. The temporary test instance and `8184` are untouched.
  Do not admit other containers to the bridge. Confirm no subnet overlap.
- [`silo.nix`](../machines/bandit/services/silo.nix) pins the official GHCR
  **build-3353 Linux/amd64 child manifest**
  `sha256:21a35fee3ec5cf54f7c006d11b8abb5bf7d5d291591a87f1ffe1768eaa21e362`.
  The registry `build-3353` index digest was
  `sha256:0ed75040a363e9cfc538259f076a4ffdf451fc41facac3cc1a8831c37b33389f`.
  Both manifests and the image configuration were hash-verified on
  2026-12-08; the latter reports `build-3353` and revision
  [`b121178c303eccaae565829816175aa496e32009`](https://github.com/Silo-Server/silo-server/tree/b121178c303eccaae565829816175aa496e32009).
   This is a pre-release build, not a GitHub stable release.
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
  unmounting behind Silo's back. After an unexpected rclone outage, check the
  mount identity and Silo service; if Silo remains stopped, explicitly start
  it only after confirming the verified mount has recovered. Recheck private
  health and manually re-approve public readiness.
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
  published. The pinned release defaults **Direct connections** off and has
  no environment setting to lock it off; verify it is off in Settings and
  leave it off (also after restores). Do not enable port mapping or direct
  endpoint advertisements. The image's optional `NET_ADMIN` is not granted.
  The container stop grace is 120 seconds, within systemd's 150-second limit.
- Services terminates TLS at `https://silo.basn.se` and relays to Bandit
  `192.168.180.10:80`. Bandit permits only the verified Services source
  `10.1.1.8/32`, checks a local release gate, and relays to `127.0.0.1:8185`.
  The public proxy replaces client-supplied forwarding headers; both hops
  preserve native Authorization, cookies, Range/If-Range and WebSocket
  upgrades. There is no Authentik forward-auth interceptor. No new Bandit
  firewall port is opened. Public DNS/ACME are prerequisites, not changes
  made by this revision.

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
the verified catalog release
[`silo.auth.oidc` v0.3.0](https://github.com/Silo-Server/silo-plugin-auth-oidc/tree/v0.3.0).
At the pinned server revision,
[`ProvisionAuthBinding`](https://github.com/Silo-Server/silo-server/blob/b121178c303eccaae565829816175aa496e32009/internal/plugins/provision_document.go)
sets `callback: stable`, and
[the upstream callback test](https://github.com/Silo-Server/silo-server/blob/b121178c303eccaae565829816175aa496e32009/internal/apiv2/oauth_handshakes_test.go)
confirms the fixed v2 path. Do not register a wildcard, the installation-ID
callback, a loopback callback, or a mobile URI. Silo redeems the code as the
confidential client; verify native/browser flows before relying on them.
Check the plugin installation is verified, version `0.3.0`, running, and
provisioning is `applied`; the native UI should show the exact callback above.
Users admitted by Authentik auto-provision as ordinary Silo users. Group
membership gates new Authentik sign-ins; this configuration does not request
offline refresh tokens. On offboarding, also revoke/disable the Silo account
and its sessions rather than assuming Authentik group removal revokes
already-issued Silo tokens.

## Updating the media binds

This change declares mounts on Bandit only; it does not change Silo libraries,
accounts, Services, or Jellyfin. Before an authorized switch, confirm the
intended Bandit revision has built successfully, check for a racing auto-upgrade,
and record whether `/run/silo/public-ready` is present. The Silo restart clears
that gate, so plan for a public interruption if the service was already released.

After the switch, confirm the expected Bandit generation, healthy Silo and
rclone services, and the expected read-only child binds with no source parent
bind. Verify private Silo setup, plugin health and representative file reads,
including on the new roots. If the gate was open before the switch, restore
public access only after the private checks pass and reopening is authorized:
on Bandit, run `sudo install -m 0644 /dev/null /run/silo/public-ready`, then
verify `https://silo.basn.se` serves normally. If checks fail, leave the gate
closed pending recovery. This procedure does not release a previously closed
staging instance.

## Private verification, release and recovery

1. Retain the current, verified Bandit and Services generations and record
   the active Jellyfin state path and route. Back up Jellyfin separately and
   verify Authentik recovery. Check both upgrade timers/services for a racing
   activation. Keep Jellyfin available throughout.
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
   pinned Silo's [break-glass route and local-login recovery CLI](https://github.com/Silo-Server/silo-server/blob/b121178c303eccaae565829816175aa496e32009/docs/architecture/external-sign-in.md)
   remain available by privileged access.
4. Verify the local and Telia library mounts and permissions, actual
   Intel-encoded playback, private direct-play and transcode behavior,
   compatibility/direct connection settings, and that no other ports are published:
   `sudo podman port silo` should list only `8080/tcp -> 127.0.0.1:8185`.
   Check for a healthy container, a healthy dedicated bridge, and no
   systemd failures. Confirm ingress returns 503 while the gate is closed.
   Verify the Silo admission policy and strict callback binding as described
   above; do not change group membership as part of verification.
5. A 503 from `https://silo.basn.se` can mean the readiness gate is closed,
   not that the URL needs changing. Do not open the gate until private Owner
   setup is complete, local break-glass recovery and serving are verified, and
   the intended Authentik admission policy is confirmed. Never change group
   membership without approval. To release after authorization, on Bandit create the
   empty root-owned gate file with
   `sudo install -m 0644 /dev/null /run/silo/public-ready`.
   **Every container service restart or reboot closes the gate** (the normal
   service stop path also clears it): recheck
   startup/setup/plugin health before recreating it; no permanent stamp
   survives reboots. Validate public TLS, an allowed and denied Authentik
   user, no anonymous playback/signup, native client auth, WebSockets,
   an authenticated byte-range seek, and a real QSV transcode. From a host
   other than Services, a direct request to Bandit with `Host: silo.basn.se`
   must be denied while the gate is open. If a check fails, close the gate
   immediately and keep Jellyfin live.

Rollback: close Silo ingress first (`sudo rm -f /run/silo/public-ready`) and,
if authorized, stop `podman-silo` or restore the affected host's prior
known-good generation. For an Authentik rollback, also follow the admission
policy procedure above. Verify Jellyfin's original HTTPS endpoint and playback.
DNS is a separate operator action. Do not delete, overwrite or roll back
either application's data just to revert configuration. Take and test independent
backups of `/config`, PostgreSQL and the encryption key; cache/scratch and
prepared downloads have different recovery requirements. Close the gate
before restores and re-run private setup-state/authorization checks.

## Offline validation

Use installed tools only. From a tracked checkout containing the candidate:

```sh
nixfmt --check machines/bandit/{configuration,services/nginx,services/silo}.nix \
  machines/services/{sops,services/authentik,services/nginx}.nix
git diff --check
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
