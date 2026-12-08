# Silo cutover (Bandit and Services)

**Do not push this cutover to the auto-upgrade branch or deploy either host
yet.** The 2026-12-08 read-only Bandit inspection found no Intel GPU at
`0000:00:02.0`; its only render device was NVIDIA at `0000:01:00.0`.
Silo intentionally refuses to start without the Intel device. Keep live
Jellyfin serving until the Intel and private Silo checks below pass. Resolve
the graphics prerequisite in a separate, authorized maintenance window.
This change neither touches live state nor authorizes firmware or GPU changes.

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
  This is a pre-release build, not a GitHub stable release. The image was not
  pulled or run here.
- Bundled state, transcode scratch and prepared downloads are separate bind
  mounts under `/data2/files/silo`: `config → /config`,
  `transcode → /tmp/silo-transcode`, and
  `download-artifacts → /tmp/silo-download-artifacts`. `/config` contains
  the database and app/plugin state. State is not written until the expected
  `data2/files` ZFS mount is verified; the state root is root-only. The image
  manages ownership under `/config` and the scratch mounts. No `:U`, no
  recursive changes to media. Review disk usage and set a prepared-download
  storage budget before enabling downloads; the upstream default is unlimited.
- The only media binds are `/data/files/{movies,movies4k,tvshows}` at the
  corresponding `/mnt/media/…` paths, read-only. Add them as libraries
  explicitly. The container uses Plex's numeric UID/GID only for existing
  file access; Plex's configuration, service and library data are unchanged.
  The whole dataset, download directories, `/mnt/telia`, and Jellyfin state
  are not exposed to Silo. Verify representative files are readable, in
  addition to the launch guard's check of the actual `data/files` mount and
  library directories.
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
creates a confidential `silo` client, the `Silo` application and an initially
empty `silo` authorization group. Check for identity/name/order collisions
first; the `created` rule preserves an existing group's membership. Add only
approved users and verify there are no other application bindings granting
admission. The existing Authentik RS-signed certificate and default consent
and invalidation flows must exist. Silo uses the trailing-slash issuer
`https://auth.basn.se/application/o/silo/` and an exact HTTPS callback:
`https://silo.basn.se/api/v2/auth/oauth/callback`.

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

## Ordered cutover and recovery

1. Retain the current, verified Bandit and Services generations and record
   the active Jellyfin state path and route. Back up Jellyfin separately and
   verify Authentik recovery. Check both upgrade timers/services for a racing
   activation. Do not let a push or switch apply this final revision early.
2. Verify Intel graphics first: `lspci -nnk -s 00:02.0`, then on Bandit
   `readlink -e /dev/dri/by-path/pci-0000:00:02.0-render`. Expect Intel
   (`0x8086`), driver `i915` or `xe`, and an Intel DRM render character
   device, not NVIDIA. Verify `stat -Lc '%a %U:%G'` on that link gives
   `660 root:render` and the `silo-intel-render` alias resolves to the same
   node once the scoped udev rule is active. A missing or
   different device is a hard stop, not permission to change passthrough to
   NVIDIA or software. Check healthy, correctly mounted ZFS datasets, free
   space, source routing, DNS/ACME readiness and required secrets without
   dumping secret files.
3. If separately authorized, build and deploy a **staging revision that keeps
   the old Jellyfin module/import and vhost** alongside the new files.
   Keep the Silo release gate closed. Use a trusted Bandit SSH account and
   keep the forward local to the workstation:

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
4. Verify local library/permissions, actual Intel-encoded playback, private
   direct-play and transcode behavior, compatibility/direct connection
   settings, and that no other ports are published:
   `sudo podman port silo` should list only `8080/tcp -> 127.0.0.1:8185`.
   Check for a healthy container, a healthy dedicated bridge, and no
   systemd failures. Confirm ingress returns 503 while the gate is closed.
   Ensure Authentik has the desired membership and strict callback binding.
5. To release after authorization, on Bandit create the empty root-owned
   gate file with `sudo install -m 0644 /dev/null /run/silo/public-ready`.
   **Every container service restart or reboot closes the gate**: recheck
   startup/setup/plugin health before recreating it; no permanent stamp
   survives reboots. Validate public TLS, an allowed and denied Authentik
   user, no anonymous playback/signup, native client auth, WebSockets,
   an authenticated byte-range seek, and a real QSV transcode. From a host
   other than Services, a direct request to Bandit with `Host: silo.basn.se`
   must be denied while the gate is open. If a check fails, close the gate
   immediately and keep Jellyfin live.
6. Only after successful staging apply the separately authorized final
   cutover revision to retire the Jellyfin module, its package and firewall
   declaration, and `jellyfin.basn.se` route. Repeat both hosts' health and
   endpoint checks. Do not remove Jellyfin, Plex, or temporary Silo data.

Rollback: close Silo ingress first (`sudo rm -f /run/silo/public-ready`) and,
if authorized, stop `podman-silo`. Restore the prior known-good Services
and Bandit system generations if the Jellyfin route or service was retired;
verify its original HTTPS endpoint and playback. DNS is a separate operator
action. Do not delete, overwrite or roll back either application's data to
undo the switch. Before treating Silo as durable, take and test independent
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
