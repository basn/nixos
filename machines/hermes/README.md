# Hermes VM

The Hermes gateway runs as a hardened native NixOS service. Its terminal
profiles use rootless Podman, and five rootful Podman units run Firecrawl.

Flake output: `hermes`.

## OpenCode API

OpenCode's `hermes/hermes-agent` model and `@hermes` subagent use
`https://api.hermes.basn.se/v1`. Astra may delegate there only on an explicit
request for remote Hermes work. This uses the existing default operational
profile, not the desktop profile: its remote tools, credentials, memory, and
manual approvals retain their existing authority. The bearer key authorizes
terminal-capable agent work; treat it as a privileged credential, not a chat-only
token. Local OpenCode tools/MCP/subdelegation are denied for this subagent, but
that does not restrict Hermes's own remote tools. Remote workspace files differ
from the caller's; local dirty edits are invisible unless explicitly supplied.

The listener binds `10.1.1.10:8642`, reachable only from `10.1.1.8` through the
host firewall. Nginx exposes exactly `/v1/models` and `/v1/chat/completions`,
preserving bearer authorization and chat streaming; all other paths return 404.
The private LAN upstream uses HTTP, as does the [Webapp upstream](#gateway-webapp):
the LAN between these hosts must be trusted. The API uses Hermes bearer auth;
Authentik handles browser sign-in at `hermes.basn.se`.

One new random 256-bit key is encrypted as `API_SERVER_KEY` in
`secrets/hermes.env` and as `HERMES_API_KEY` in
`../battlestation/secrets/opencode-mcp.env`. Existing mode-0400 SOPS environment
files deliver it at runtime; no key is embedded in Nix or OpenCode configuration.
Rotate both together. Hermes refuses API startup with a missing or weak key.
See [client environment setup](../battlestation/README.md#hermes-client).

Before deployment, provision public DNS for `api.hermes.basn.se` to the existing
Services public ingress and ensure ACME validation can reach it. Blocky provides
split DNS to `10.1.1.8`; this does not create public DNS or issue a certificate.
These are repository-only changes: no deployment, DNS operation, service restart,
or live inference test is performed by adding this integration.

Focused Webapp and API wiring checks (evaluates the locked Nix configurations
with import-from-derivation disabled). With an already built Hermes package,
`--package <path>` also checks the actual renderer files and launcher:

```sh
python3 -B tests/hermes-api.py
python3 -B tests/hermes-api.py --package <already-built-hermes-package>
```

## Gateway Webapp

`https://hermes.basn.se` uses the Webapp served by `hermes-agent.service` on
`10.1.1.10:9119`, with its gated loopback companion for local gateway clients.
There is one gateway using the existing `/var/lib/hermes/.hermes` data and
`/var/lib/hermes/workspace`; existing sessions and the multiplexed `desktop`
profile stay in place. The old `hermes-dashboard.service` is removed. Existing
browser sessions may require a fresh sign-in because the Webapp binds its own
cookies to the gateway.

The firewall allows LAN traffic to port 9119 only from the Services proxy
(`10.1.1.8`). `webapp.public_url` fixes the OAuth callback and gives Hermes
the public Host/Origin to accept. The Webapp reads `dashboard.trusted_proxies`
for forwarded HTTPS and client IP and `dashboard.oauth.self_hosted` for OIDC.
Nginx supplies the forwarding headers and preserves the browser's Origin and
WebSocket upgrades. The public vhost denies browser host-terminal endpoints,
including the relayed shell route; agent terminal tools still use their profile's
rootless Podman backend.

### Authentik prerequisites and cutover

Before a separately authorized deployment, verify the existing Authentik
application and public OAuth2/OIDC provider:

- Issuer `https://auth.basn.se/application/o/hermes/`, client ID
  `hermes-dashboard`, and strict redirect URI `https://hermes.basn.se/auth/callback`.
- Authorization Code flow with PKCE S256, signed OIDC ID tokens (RS256 or ES256),
  and scope mappings for `openid profile email offline_access`. Permit refresh
  tokens and verify Authentik issues one for `offline_access`.
- Limit application access to the intended operator and keep existing MFA and
  access policies. An admitted account has owner access to both profiles.
- Check that no runtime dashboard-auth overrides activate another provider.
  Non-empty `HERMES_DASHBOARD_OIDC_*` overrides take precedence over YAML;
  for the public Authentik client, a client secret is unnecessary.

Activate Services first so its Webapp ingress rules are in place, then Hermes.
Check both hosts' auto-upgrade timers and confirm builds of the intended revision
first. During the Hermes switch, the old dashboard must release port 9119 before
the gateway binds it. Avoid changing browser settings or provisioning state
during the switch.

After activation, run on Hermes:

```sh
systemctl is-active hermes-agent
systemctl is-active hermes-dashboard
sudo -u hermes -H env HOME=/var/lib/hermes HERMES_HOME=/var/lib/hermes/.hermes hermes webapp --status
ss -ltn '( sport = :9119 or sport = :8642 )'
```

Expect the legacy unit to be inactive or absent, the Webapp status to report
serving, and sockets on `10.1.1.10:9119`, `127.0.0.1:9119`, and
`10.1.1.10:8642`. A running gateway alone is insufficient: if the Webapp cannot
bind or set up authentication, Hermes can fall back to its private listener on
an ephemeral port. A missing bundle can also leave port 9119 bound without a
usable Webapp. Check the Webapp status reason and focused `hermes-agent` logs
if the listener or renderer is unavailable.

From the public URL, verify:

```sh
curl -fsS https://hermes.basn.se/api/status | jq -e '.auth_required and .auth_providers == ["self-hosted"]'
```

Verify a signed-out browser cannot read session data. Sign in through Authentik,
check that the callback returns to the same hostname and the cookies are
`Secure`, and verify refresh after the access token expires. Confirm the
renderer and its JavaScript load, chat holds a WebSocket on `/api/ws`, existing
sessions are visible, and both the default and `desktop` profiles work. Verify
`/api/host-terminal` is denied, `/v1/models` on `api.hermes.basn.se` requires the
existing bearer key, and paths outside the two API routes return 404.

If rolling back to the old dashboard under separate approval, keep the state
dataset. Clear the persisted `webapp.enabled` setting in the gateway's
`config.yaml` (set it to `false` with the gateway stopped) before starting
the old generation: the old activation merges YAML and would otherwise retain
the Webapp listener, which competes with the dashboard for port 9119. The
Authentik client and redirect URI are the same in both generations.

### Hermes Mobile push notifications

The default Hermes profile enables
[`hermes-push` 0.2.0](https://github.com/goncharik/hermes-mobile-push-plugin/tree/e85af1c7a2e9d8a5d7bfab9e60d57d1b6ef256d6).
Automatic pushes are limited to approval requests and clarification prompts.
Completed and failed turns do not send automatic pushes. The app's **Send test
notification** action still sends its sample notification, and device
registration is unchanged.

Activation links the patched pinned source as
`/var/lib/hermes/.hermes/plugins/nix-managed-hermes-push`. This directory
contains both the notification hooks and the dashboard manifest that mounts the
device registration API. The sealed Hermes Python environment already includes
FastAPI. Changing the source pin or local patch restarts `hermes-agent.service`
on activation so the gateway Webapp loads the updated routes and hooks.

After activation, connect Hermes Mobile to `https://hermes.basn.se`, sign in
through the Webapp's Authentik-backed native OAuth flow, and allow iOS
notifications. The app registers through the authenticated
`POST /api/plugins/hermes-push/register` route on that host. To verify delivery,
start a turn that requests a manual approval and put the app in the background
before the approval prompt arrives. Device tokens and cached delivery
capabilities are stored in `/var/lib/hermes/.hermes/hermes-push/tokens.json`.
The publisher's push gateway receives the device token, delivery capability,
and generic notification details including the session ID. Push requests do
not include chat content.

## What runs here

- `hermes-agent` runs the gateway and serves the [Webapp](#gateway-webapp) with
  Authentik OIDC.
- Rootless Podman terminal sandboxes for the audit and desktop profiles.
- Firecrawl API, Playwright, NuQ PostgreSQL, Redis, and RabbitMQ containers.
- Nginx, PostgreSQL, Redis, Prometheus exporters, ZFS, and Sanoid snapshots.

## Configured services

- `hermes-agent`, Nginx, PostgreSQL, Redis, and Podman.
- Prometheus node and systemd exporters, OpenSSH, ZFS auto-scrub, and Sanoid.
- `agent-browser.nix` packages the native Linux x86_64 GNU browser CLI
  (`@agent-browser/cli-linux-x64-gnu` 0.45.1).
- Home Assistant plugin 2.1.0 is pinned from the
  [NousResearch/hermes-official-plugins monorepo](https://github.com/NousResearch/hermes-official-plugins/tree/33c891aec59b045d53af2ac72910421b17b1d489/homeassistant)
  and enabled declaratively; runtime dependency installation remains disabled.
  This version fixes single service-target validation with entity filters and
  honors `watch_all` alongside per-entity routing. Unavailability alerts stay
  enabled by default; `report_unavailable: false` suppresses them while
  retaining real state changes across outages.
  Cron notifications prefer `notify.<target>`, with a grouped `notify.notify`
  fallback when Home Assistant reports no such service.
- The Hermes package is temporarily patched so the left-core migration checks
  declarative `nix-managed-*` plugins by their manifest identity, matching normal
  discovery. Remove `homeassistant-plugin-presence.patch` and its module overlay
  once the pinned Hermes input contains the equivalent upstream fix in
  `hermes_cli/left_core_migration/homes.py`.
- Upstream now checks exit status before measuring the sandbox log and holds
  incomplete UTF-8 bytes for the next running poll. `final-output-drain.patch`
  adds a separate byte-validated read after exit is observed, including when
  the combined poll replies with an unreadable header. A failed or incomplete
  final read keeps the previous verified output and reports `lost`; a concurrent
  kill keeps its result. Drop the final-read changes once the pinned Hermes
  input supplies equivalent validation and passes the bundled regressions.
- The same patch also guards both sandbox liveness probes against invalid
  PIDs. Bash in POSIX mode can report success for `kill -0` with an empty PID,
  so a missing, empty, or unreadable PID file can leave a completed process
  marked as running ([issue #161676](https://github.com/NousResearch/hermes-agent/issues/161676)).
  Keep the PID guard until the pinned input incorporates
  [PR #161686](https://github.com/NousResearch/hermes-agent/pull/161686) or an
  equivalent fix for both probes and the Bash POSIX regression passes. Remove
  the entire patch and its two `terminal_backends` module redirects once both
  the final-read and PID fixes are covered upstream.

[`package.nix`](package.nix) builds the patched agent for the Hermes VM's
gateway and CLI, including Firecrawl. The default and `desktop` profiles share
this package. Laptop and battlestation connect through the [remote OpenCode
API](#opencode-api); their Hjem package list does not install Hermes Desktop.
The VM package installs the three patched modules as a local extra in the
sealed uv2nix environment; the upstream launchers reset `PYTHONPATH`.
All other modules and their path-relative resources stay in the upstream
environment. The pinned package builds the
Webapp renderer from its locked frontend dependencies and the `hermes`
launcher sets `HERMES_WEBAPP_DIST` to the installed `share/hermes-agent/webapp_dist`.
The gateway serves these read-only assets directly from the package.

### Local patch validation

Use `nodes.hermes-agent.locked.rev` in [`flake.lock`](../../flake.lock) to
identify the source revision. [`package.nix`](package.nix) stamps the stable
release and the number of commits since that tag, following upstream's
`scripts/releases/distance.py` (`1.1.2+6745.gc69d2d4` at this pin).
Recheck both on named-input updates and remove the overrides when the upstream
Nix package supplies correct release and canary metadata.

The pinned [scheduler fix](https://github.com/NousResearch/hermes-agent/commit/c69d2d4c62c134dd029eb6c4c4a31f5f9dc744fb)
blocks already-claimed scheduled runs when a Marketplace recall pauses their
routine. It also clears the outstanding claim when a Marketplace update pauses
a routine. Manual runs still work.

The VM package temporarily limits Hermes's patchelf backport to 0.19.0–0.19.2.
The locked `nixpkgs-unstable` now supplies patchelf 0.19.3, which already
contains the fix, while Hermes still applies the backport unconditionally.
Remove the local runtime-tool override once the pinned source contains the guard
from [PR #152542](https://github.com/NousResearch/hermes-agent/pull/152542) or an
equivalent upstream fix, and the package and Hermes host build below pass.

In a disposable checkout of the locked Hermes source, apply
`homeassistant-plugin-presence.patch` followed by `final-output-drain.patch`,
matching `package.nix`. Use GNU `patch --batch --forward --verbose --fuzz=0 -p1`
and require that every hunk applies without an offset.
The final-output regression fixture gates a local child process to finish
after the first log snapshot and exercises real completion publication.
It covers exit codes 0, 17 and 75; missing, unreadable,
short and malformed snapshots; empty and truncated logs (including discarded
output from before truncation); split, incomplete and invalid UTF-8; output
limits; and concurrent kills. Persistence is isolated and the fixture uses no
external notification backend. The sibling PTY surrogateescape test
uses its running test interpreter explicitly because the login shell may replace
the hermetic test PATH and make a bare `python3` unavailable.

With Hermes test dependencies already installed, point `HERMES_PYTHON` at
that interpreter to run the suite without provisioning a test environment:

```sh
HERMES_PYTHON=/path/to/test-env/bin/python bash scripts/run_tests.sh \
  tests/tools/test_process_registry*.py \
  tests/terminal_backends/test_process_registry*.py \
  tests/tools/test_notify_on_complete.py \
  tests/hermes_cli/test_left_core_migration.py
```

Validate the actual Nix package and Hermes host through
[GitHub Actions](../../docs/github-build-cache.md) by default. From this NixOS
repository, run the formatting check locally; run the build commands only with
explicit local-build permission:

```sh
nixfmt --check machines/hermes/configuration.nix machines/hermes/package.nix machines/hermes/desktop-profile.nix hjem/default.nix
nix build .#nixosConfigurations.hermes.config.services.hermes-agent.package --no-link --no-update-lock-file
nix build .#nixosConfigurations.hermes.config.system.build.toplevel --no-link --no-update-lock-file
```

A source-level test or local recreation of the Python overlay is not a Nix
build, host activation, or proof that the running service loaded this patch.
For changes to the shared Hjem package list, validate the laptop and
battlestation system closures separately. The remote OpenCode declaration has
an offline check: `python3 -B tests/opencode-models.py`.

## Firecrawl image snapshot

The GHCR snapshot checked on 2026-12-30 pins the Firecrawl API at `2.11.995`
(build `fb17b5f2203761c76769d57e5216b890d60b775a`, index digest
`sha256:8079ed3dcf5bbb4742f63d1e416a53b3a12a5ea596004f050f26f6fb13a8eba9`).
The `2.11.995` and `2.11.995-production` tags resolve to this same index;
its `linux/amd64` and `linux/arm64` manifests match the build's
`sha-fb17b5f22037-linux-*` tags. The
[image workflow](https://github.com/firecrawl/firecrawl/blob/fb17b5f2203761c76769d57e5216b890d60b775a/.github/workflows/deploy-image.yml)
publishes from `main` independently of the
[v2.11.0 GitHub release](https://github.com/firecrawl/firecrawl/releases/tag/v2.11.0).
Playwright stays at `sha-2728749372ee` and NuQ PostgreSQL at `sha-0a1171bba964`;
both pins cover `linux/amd64` and `linux/arm64`.

Redis is pinned to
`docker.io/library/redis:8.12.2-alpine@sha256:7c001f908c1ff6b7cb87fabf75dce17abea4de0f4a4a1e26d94a43a7c2a4ddb2`.
The Docker Hub OCI index includes `linux/amd64` and `linux/arm64`.
RabbitMQ retains its digest-pinned `3-management` image and `rabbit@hermes`
node name so it opens the existing Mnesia data. The five `podman-firecrawl-*`
units keep the existing `/var/lib/firecrawl` bind mounts, host networking,
resource limits, secrets, and API dependencies. The Hermes client still uses
`http://127.0.0.1:3002`.
The [API harness](https://github.com/firecrawl/firecrawl/blob/fb17b5f2203761c76769d57e5216b890d60b775a/apps/api/src/harness.ts)
starts a dedicated extract worker only if its role is installed. Hermes's
`web_extract` calls Firecrawl's scrape endpoint. The API entrypoint and harness
command are unchanged, and the source comparison shows no changes to the harness
or database migrations. Check both a scrape through Hermes and a queued crawl
after an approved activation.

A NixOS build does not pull or start these images or test existing data. See
[boot cutover and rollback](#podman-boot-cutover-and-rollback).

## Podman boot cutover and rollback

The native gateway retains `NoNewPrivileges`, `ProtectSystem`, and `PrivateTmp`.
Hermes still calls its `docker` backend and uses the existing `docker_*` settings.
`HERMES_DOCKER_BINARY` selects `hermes-podman`, a Podman remote CLI bound to
`/run/user/999/hermes-podman.sock`. The lingering `hermes` user manager runs the
socket and API service outside the gateway's sandbox, where Podman can set up
UID/GID mappings and cgroups. The boot-time `hermes-terminal-image` service
requires the user manager and firewall, checks the rootless API, and loads the
local audit image in that store before starting the gateway. Podman pulls the
digest-pinned Docker Hub desktop image when absent.

Container UID/GID 0 map to UID 999 and the primary GID of host `hermes`.
Subordinate IDs use the dedicated 2000000–2065535 ranges. Rootful Firecrawl and
rootless Hermes get separate stores under `/var/lib/containers/storage` and
`/var/lib/hermes/.local/share/containers/storage`. Both use FUSE OverlayFS on
ZFS. The terminal CPU, memory, and PID caps are supplied explicitly. Hermes
cannot enforce a per-container writable-layer quota with this storage driver.
Hermes's Docker ownership handback skips rootless stores: its legacy Docker
`info` template is not available in native Podman, and the ownership check
treats unavailable information as remapped. Files written as container root
already belong to `hermes` on the host. This does not migrate files left by
the old rootful engine.

Both terminal profiles use IPv4 pasta with a separate guest address, direct DNS
at `10.1.1.8`, and host-loopback mappings disabled. Pasta's outbound sockets
traverse the host output firewall as UID 999. That UID can reach the restricted
SSH endpoints at `10.1.1.8:22` and `10.1.1.10:22`; the existing DNS, HTTPS,
NetBird and private-address rules apply to both profiles. Other local host
addresses are blocked for UID 999. The native gateway can still reach Firecrawl
on loopback. Incoming SSH uses the private-source rules and an interface-scoped
TCP/22 rule for the NetBird `100.86.0.0/16` mesh; NetBird's own ACL still
decides which peers can connect. The forced-command audit key remains mounted
only in the audit profile.
There is no rootful API socket or Docker group.

The `hermes-firecrawl-image-prune.timer` and `hermes-terminal-image-prune.timer`
run weekly, with up to 30 minutes of jitter and catch-up after downtime. They
remove only unused, dangling images whose image creation time is more than
14 days old. They keep tagged images and images with the `org.basn.podman.keep`
label, including the locally built audit image. Keep a tag on other local loads
you want to retain; an untagged import without the keep label is eligible.
Containers, volumes, build caches, and the old Docker store are untouched.

SOPS gives both the audit SSH key and hockey configuration `root:hermes` mode
0440. This newly allows the native gateway and other host processes running as
`hermes` to read the files directly, without giving them write access. Other
members of the `hermes` group would also have read access. The desktop terminal
gets neither file mount, neither value in its environment, and no Podman socket.
Both profiles share a host account; access to that account or authority to add
arbitrary host binds is outside the desktop sandbox boundary.

### Prepare and boot once

1. Keep the previous NixOS generation bootable and have VM console access.
   Verify the exact `hermes` closure is built and available. Coordinate the
   active `nixos-upgrade.timer` and `nixos-upgrade.service` before staging or
   publishing the cutover: the old generation follows `main` and can perform
   a live `switch`. Prevent automatic activation through the verification and
   rollback window, including the first boot. A runtime mask on the old boot
   alone will expire at reboot.
2. Record the current Docker container names, images and mounts without dumping
   their environment. During the maintenance window, quiesce the gateway and
   its terminal containers, then stop the Firecrawl API before its dependencies.
   Take and verify coordinated backups of `osdisk/hermes` and `osdisk/var` while
   the writers are stopped. Keep the old Docker store (`/var/lib/docker`), image
   cache and metadata intact. The persistent Firecrawl binds, Hermes state,
   workspaces and output use the same host paths after the reboot. Container
   writable layers do not move to Podman; export anything needed from them
   before the cutover.
3. Check access as `hermes` to the audit and desktop workspaces, audit output,
   and the configured profiles' `sandboxes/docker` home/workspace trees. The
   Docker generation has root-owned files in `output` and both sandbox trees.
   Review files needed by active sessions and migrate any inaccessible ones from
   the backup into the intended bind paths with the required ownership/mode.
   Keep the originals and avoid recursively changing ownership of `.hermes` or
   Firecrawl data. Rootless Podman cannot take ownership of host-root files.
4. As the operator, stage the verified generation with `nixos-rebuild boot`
   for `#hermes`, then reboot once into it. A live `switch` can start the new
   runtime while the old Docker containers are still holding data or ports.

For step 3, record the bind sources from the old Docker generation, then check
the mutable paths you need to carry over. These commands read metadata only:

```sh
sudo docker ps -a --filter label=hermes-agent=1 --format '{{.ID}} {{.Names}} {{.Status}}'
sudo docker inspect --format '{{range .Mounts}}{{printf "%s -> %s (rw=%t)\n" .Source .Destination .RW}}{{end}}' <container-id>

sudo -u hermes -H find \
  /var/lib/hermes/workspace /var/lib/hermes/output \
  /var/lib/hermes/.hermes/sandboxes/docker \
  /var/lib/hermes/.hermes/profiles/desktop/workspace \
  /var/lib/hermes/.hermes/profiles/desktop/sandboxes/docker \
  -xdev \( -type d \( ! -readable -o ! -writable -o ! -executable \) \
  -o -type f \( ! -readable -o ! -writable \) \) -printf '%M %u:%g %p\n'
```

Inspect the matching mounts for both profiles and leave out any optional
sandbox directory that was never created. Treat `Permission denied` as an
inaccessible subtree. Check a read-only mount such as `cron/output` for read
and directory traversal access only. If a needed file is inaccessible, copy
only the reviewed data from backup into its intended bind path with the needed
permissions while the writers are stopped. Leave unrelated legacy data intact.

### Verify the new generation

```sh
readlink -f /run/current-system
systemctl --failed
systemctl is-active hermes-agent hermes-terminal-image \
  podman-firecrawl-api podman-firecrawl-playwright podman-firecrawl-postgres \
  podman-firecrawl-redis podman-firecrawl-rabbitmq
systemctl show hermes-agent -p User -p NoNewPrivileges -p ProtectSystem -p PrivateTmp
systemctl is-active docker.service docker.socket podman.socket
systemctl list-timers hermes-firecrawl-image-prune.timer hermes-terminal-image-prune.timer
sudo stat -c '%U:%G %a %n' /run/user/999/hermes-podman.sock
sudo stat -Lc '%F %U:%G %a %n' /run/secrets/hermes-audit-ssh /run/secrets/hockey-players
sudo -u hermes -H env XDG_RUNTIME_DIR=/run/user/999 \
  systemctl --user is-active hermes-podman.socket hermes-podman.service
sudo podman info --format '{{.Host.Security.Rootless}} {{.Store.GraphDriverName}} {{.Store.GraphRoot}}'
sudo -u hermes -H hermes-podman info --format '{{.Host.Security.Rootless}} {{.Store.GraphDriverName}} {{.Store.GraphRoot}}'
sudo -u hermes -H hermes-podman ps -a --filter label=hermes-agent=1
sudo podman ps --format '{{.Names}} {{.Image}} {{.Status}}'
```

Expect the three default daemon/socket checks to be inactive or absent; the
dedicated socket should be `hermes:hermes` mode 0600. The stores should report
distinct graph roots and `false`/`true` for rootful/rootless. Confirm Firecrawl
opens the existing database, Redis AOF and `rabbit@hermes` queues. Test both a
scrape through Hermes and a queued crawl. Inspect only focused service logs.
The audit secret paths should resolve to regular files, `root:hermes` mode
0440; check readability as `hermes` without printing secret contents.

Launch a terminal in **each** profile to exercise real mounts and users;
inventory alone does not start a lazily created sandbox. Confirm new files in
each mapped workspace are owned by host `hermes`, the desktop screen/headed
browser works, and its sandbox has no audit mount or forwarded audit secret.
Use `basn-audit` and `ssh -F /etc/ssh/audit_config audit-hermes health` through
the default profile. Confirm public HTTPS, DNS and all three restricted SSH
targets work there, unrelated private addresses and the host's Firecrawl
listener are unreachable from the sandbox, and the [approval
probe](#credentials-and-approvals) and [Webapp/API](#gateway-webapp) still work.
From an authorized NetBird peer, confirm SSH to the Hermes mesh address.
Check the user API and gateway logs for container creation, mount ownership or
resource errors. These checks cover behavior that static configuration and
image-manifest inspection cannot verify.

### Roll back

Quiesce the gateway and Firecrawl before the reboot. Select the previous Docker
generation in the boot menu, keeping the auto-upgrade service out of the
rollback window. The previous generation restores Docker and the old image pin.
It can use the existing Firecrawl bind mounts if the data is compatible. If
startup fails or a writer changed data incompatibly, restore the relevant data
from the coordinated backups with both runtimes stopped; restoring all of
`osdisk/var` also affects unrelated state. Retain the Podman stores and post-cutover
data until recovery is verified. Check the old listeners, gateway, terminal
tools, scrape and queued crawl after rollback.

## State dataset and boot activation

The initrd mounts `osdisk/hermes` at `/var/lib/hermes` before the upstream
`hermes-agent-setup` activation and the subsequent desktop profile activation.
Both write persistent state before ordinary mounts are available; without the
early mount, their writes could land on `osdisk/var` and be hidden when the
Hermes dataset mounts.

The upstream activation regenerates the default profile's
`/var/lib/hermes/.hermes/.env` from declared environment settings and any
configured module environment files. Before the first boot or activation with
the early mount, check for manually added keys that are not declared and
verify that a protected, recoverable backup of `osdisk/hermes` includes the
existing `.env`. Check key names only, without printing values, and migrate
any required unmanaged keys to the appropriate managed environment or secret
source. After boot, verify
`findmnt -rn -o SOURCE,FSTYPE --mountpoint /var/lib/hermes` reports
`osdisk/hermes zfs`, and confirm both profiles and the required environment
keys are present without displaying secrets.

## Desktop profile

The default audit profile and the named `desktop` profile share the existing
gateway (`gateway.multiplex_profiles: true`); there is no second gateway service
or `profile use` operation. The audit image, container key, workspace, mounts,
and messaging routes remain unchanged. Use the Webapp's profile selector,
or run the CLI as the service user:

```sh
sudo -u hermes -H env HOME=/var/lib/hermes HERMES_HOME=/var/lib/hermes/.hermes \
  HERMES_DOCKER_BINARY=/run/current-system/sw/bin/hermes-podman hermes -p desktop
```

Desktop is Webapp/CLI-only: no messaging routes or bot credentials are
declared. `desktop-profile.nix` selectively shares the declared model/fallback,
auxiliary, timezone, approval, security, and compression policy, not the default
profile's complete config. Provider login uses Hermes's supported per-provider
fallback to the root `auth.json`; provisioning never copies or symlinks that file
or `.env`. Named-profile secret scopes scrub secrets injected into the default
gateway's environment. Tools needing their own credentials must be configured
separately in the desktop profile through the normal secret-management process.

State lives under `/var/lib/hermes/.hermes/profiles/desktop`; only its `workspace`
subdirectory is mounted at `/workspace`. The desktop sandbox uses the Docker
Hub `nousresearch/hermes-sandbox:desktop` variant at index digest
`sha256:c012ddb5e6aa3d1489730094d9cc3b7258babd12d7060dfefeaac9e66b6c40ed`
(`linux/amd64` and `linux/arm64`), a distinct `desktop-v1` shared-container
key, persistent storage, the existing resource limits, and DNS `10.1.1.8`.
Both platform images are labeled with revision `296e96501d16a34f83ec73ba05ac52e7a1c703dc`
from the [sandbox publishing workflow](https://github.com/NousResearch/hermes-agent/blob/296e96501d16a34f83ec73ba05ac52e7a1c703dc/.github/workflows/sandbox-image.yml).
The [Dockerfile](https://github.com/NousResearch/hermes-agent/blob/296e96501d16a34f83ec73ba05ac52e7a1c703dc/docker/sandbox-desktop.Dockerfile)
is unchanged from the previous image revision and supplies the desktop stack
and headed Chromium. Upstream rebuilds the image to pick up base-image and apt
updates; the image carries no Hermes runtime.
Automatic host-cwd mounting is disabled. It has no audit SSH key, output or cron
mount, forwarded environment names, or declared credential files. Browser Chrome
is headed, with no host executable configured. `computer_use` and
`bot_desktop.placement: terminal` keep screen/browser interaction inside the
sandbox, not on the gateway host. No host desktop or firewall changes are needed.
Profiles share a Unix account and are not an OS-level security boundary.

Activation runs provisioning as `hermes` after `hermes-agent-setup`, before
tmpfiles. It creates private directories and atomically publishes an owned,
mode-0600 config only after workspace preparation; the gateway discovers it on
its next profile rescan (normally within 30 seconds). Schema version comes from
the pinned module's `mkConfigFiles`. Existing YAML must be a mapping: malformed
config fails activation rather than being silently replaced. Declared keys win,
maps deep-merge, lists replace, unknown runtime keys remain, and unchanged config
is not rewritten. Removing a declared key does **not** remove old runtime values;
review/remove such leftovers explicitly. No auth, environment, database, cron,
or workspace state is overwritten or recursively chowned. Avoid simultaneous
Webapp config edits during activation; its provisioning lock only serializes
provisioning runs, not arbitrary runtime writers.

Upstream `profiles/.deleted/desktop` and `desktop/gateway.parked` markers are
respected: activation skips the profile without clearing either marker. Resume
a parked profile using Hermes's lifecycle command only when intended; a deleted
profile needs an explicit recreation through Hermes before provisioning resumes.
Do not remove lifecycle markers merely to make activation recreate a profile.
The pinned upstream `multi-profile-gateways` multiplexing guidance takes
precedence over older per-profile service instructions.

Offline provisioning tests (Python with PyYAML):

```sh
nix shell --impure --expr 'let f = builtins.getFlake "/home/basn/nixos"; in f.inputs.nixpkgs.legacyPackages.x86_64-linux.python3.withPackages (p: [ p.pyyaml ])' -c python3 -B machines/hermes/test-desktop-profile.py
nixfmt --check machines/hermes/configuration.nix machines/hermes/desktop-profile.nix
git diff --check
nix build .#nixosConfigurations.hermes.config.system.build.toplevel --no-link --no-update-lock-file
```

A build cannot verify image pull/start, screen stream,
headed browser, profile selection, provider login, or absence of runtime secret
leakage. After a separately approved deployment, verify both profiles, confirm
the desktop container's mounts/environment and screen placement without printing
secret values, and check the audit workflow is unchanged. An existing container
cannot adopt a new image in place. On reattach, the locked Hermes backend can
replace a container whose inspected image differs from the explicit pin once
the new image is available locally. Before launching the updated desktop profile,
quiesce its tasks and save anything needed from the container's writable layer
or anonymous volumes; the profile workspace and persistent sandbox home are
host binds and survive replacement. If the image pull fails, Hermes keeps the
old container. Verify the running digest as well as the desktop tools.

## Model routing

The main route is `openai-codex:gpt-6.3-astra`, shared by the default and desktop
profiles. Unnamed delegated children inherit the parent's actual route because
`delegation.provider`, `delegation.model`, and the endpoint override fields
remain unset; the existing delegation concurrency, depth, and orchestrator
settings are unchanged. Review, background review, and planning likewise inherit
the active main route. The default MoA preset keeps its own cloud routes.

### Silicon Valley team

The default operational profile enables the local `team-plugin` delegation
backend. Its tool guidance names the lead **Richard**, retaining the main Astra
route above; it does not provision a head identity or overwrite live `SOUL.md`,
memory, or sessions. Monica and Jared are named routes, not separate profiles or
permission isolation:

- **Monica**: documentation—writes docs, records decisions, and checks docs
  against changes—explicitly
  `openai-codex:gpt-6.2-sol` using the existing Codex authentication.
- **Jared**: routine review and summaries only, on the cheaper
  `openai-codex:gpt-6-luna` route using existing Codex OAuth authentication,
  like the auxiliaries. His explicit empty fallback chain forbids fallback
  escalation; route failure fails his task. Explicit nulls for `base_url`,
  `api_key`, and `api_mode` clear the previous Bandit endpoint, dummy key, and
  transport during the runtime YAML deep-merge; they must not simply be omitted.

For example, use `delegate_task(tasks=[{"goal": "Summarize this supplied report",
"context": "...", "teammate": "jared"}])`, or select `"monica"`. Names are
lowercase and enum-validated; unknown names are rejected, not silently inherited.
Omitting `teammate` returns the existing delegation config unchanged. The
`delegation.backends.silicon-valley-team.members` block is this plugin's schema,
not a built-in Hermes members feature. Existing concurrency 2, depth 1, and
orchestrator behavior stay unchanged.

Hermes core excludes `cronjob_manage` from all children (including Jared);
Richard handles user-approved schedule changes in the parent. No existing cron
jobs, cron model/provider defaults, approvals, security policies, or desktop
settings are changed. Desktop's selective sharing excludes delegation/plugins.
Roles are guidance only: children otherwise retain core's inherited tool policy.

Offline tests use an existing Python with Hermes dependencies (including PyYAML
and `ruamel.yaml` for the runtime merge regression)
and an already available checkout of the locked Hermes source (no Nix evaluation,
dependency installation or build):

```sh
python3 -B machines/hermes/test-team-plugin.py /path/to/locked/hermes-agent
python3 -B machines/hermes/test-desktop-profile.py
nixfmt --check machines/hermes/configuration.nix
git diff --check
```

The team tests exercise real upstream plugin discovery, the ABC/registry/schema
boundary, migration from the old local endpoint using the pinned YAML merger,
and credential/fallback resolution with Codex credential lookup mocked;
they do not authenticate Codex or run live inference. Activation and
live route tests require separate approval. Start a new session after an approved
activation so its cached delegation tool schema includes `teammate`.

Approval, compression, curator, Skills Hub, title generation, and web extraction
are declared on `openai-codex:gpt-6-luna`. At the locked Hermes revision,
`web_extract` no longer uses an auxiliary LLM, so that historical route is
ignored. Vision has no auxiliary override and inherits the active main route.

The top-level fallback route is `openai-codex:gpt-6.2-sol`. Hermes invokes it
only after supported primary-route errors such as exhausted retries, server or
connection failures, or authentication failures. It is availability fallback,
not a quality escalation, and it is turn-scoped according to Hermes's fallback
semantics.

The Hermes Nix module deep-merges declared settings into an existing runtime
`config.yaml`; omitting a previously managed key does not delete it. An existing
`model.openai_runtime: auto` therefore remains but is a runtime no-op. A stale
custom provider may likewise remain after its declaration is removed, but no
configured route references it. `_config_version` is different: the module
generates the current package version on every build and overwrites the existing
value during the merge.

Changing the configured main route does not rewrite model overrides already
stored on existing sessions. Start a new conversation, or explicitly switch an
existing session, when it must use Astra.

The host configuration is in `configuration.nix`; `agent-browser.nix` builds
the browser package used by the agent.

```sh
nix build .#nixosConfigurations.hermes.config.system.build.toplevel --no-link
```

Building only validates the declared system closure. It does not deploy or
restart Hermes or authenticate the Codex fallback.

## VM definition

Create the storage dataset and blank disk on `skullcanyon`:

```sh
sudo zfs create \
  -o mountpoint=legacy \
  -o compression=zstd \
  -o atime=off \
  osdisk/vms/hermes
sudo qemu-img create -f raw /var/lib/libvirt/images/hermes/hermes.raw 120G
```

Build or download a NixOS installer ISO, then create the VM:

```sh
nix build .#nixosConfigurations.minimalIso.config.system.build.isoImage

sudo virt-install \
  --name hermes \
  --memory 12288 \
  --vcpus 4 \
  --cpu host-model \
  --machine q35 \
  --boot uefi \
  --disk path=/var/lib/libvirt/images/hermes/hermes.raw,format=raw,bus=virtio \
  --cdrom result/iso/nixos-minimal-*.iso \
  --network bridge=br7,model=virtio,mac=52:54:00:48:45:52 \
  --graphics spice \
  --video virtio \
  --channel unix,target.type=virtio,target.name=org.qemu.guest_agent.0 \
  --autostart \
  --noautoconsole
```

Install NixOS from the console using:

- GPT
- 1 GiB EFI system partition labelled `boot`
- Remaining space in ZFS pool `osdisk`
- Datasets `root`, `nix`, `var`, `home`, and `hermes`
- `compression=zstd`, `atime=off`, and no deduplication

Clone this repository in the installer, mount the datasets under `/mnt`, and
install the declared configuration:

```sh
sudo nixos-install --flake git+https://codeberg.org/basn/nixos#hermes
```

## Required interactive bootstrap

Set up the Authentik provider as described in
[Authentik prerequisites and cutover](#authentik-prerequisites-and-cutover).

Authenticate the system Hermes instance to the ChatGPT Codex provider:

```sh
sudo -u hermes -H env \
  HOME=/var/lib/hermes \
  HERMES_HOME=/var/lib/hermes/.hermes \
  hermes auth add codex-oauth
```

Then restart the gateway:

```sh
sudo systemctl restart hermes-agent
```

## Checks

```sh
systemctl status hermes-agent hermes-terminal-image podman-firecrawl-api
sudo -u hermes -H env HOME=/var/lib/hermes HERMES_HOME=/var/lib/hermes/.hermes hermes doctor
curl -fsS https://hermes.basn.se/api/status | jq
sudo -u hermes -H hermes-podman ps --filter label=hermes-agent=1
zfs list osdisk/hermes
zfs list -t snapshot -r osdisk/hermes
```

## Flake and runtime audit tools

The terminal image also provides the read-only deterministic `hockey` CLI:
`hockey`, `hockey --json`, or `hockey player-key`. It checks fresh official
Swehockey schedules and rosters; team fixtures are not proof of player participation.
`hockey --match FIXTURE_ID` returns one read-only JSON snapshot for all configured
players (positional keys narrow selection), resolving the exact game link from
the schedule. It separates official panel status/score, lineup and direct goal/
assist evidence; missing sources retain partial results and exit nonzero. Event
keys are deterministic derived keys, not official immutable IDs; reconcile
corrections/removals only using the documented snapshot completeness flags.
This adds no polling, notifications or persistent snapshot state.
See [hockey usage, coverage and mapping renewal](../../docs/hockey.md). This is
terminal-backend only, not a host-shell or desktop-profile command. Existing
manual approvals and unattended/cron deny behavior are unchanged.
Only SOPS-encrypted hockey configuration is stored in the repository; binary
encryption hides selector keys too. Successful activation/boot provisions a
root:hermes mode-0440 runtime secret mounted read-only into the sandbox; builds do
not decrypt or deploy it. Before separately authorized recreation, verify the
secret resolves to a regular file with that ownership and mode, without reading
its contents. Initial migration and renewals need sandbox recreation under the
activation policy below: existing file bind mounts retain the old generation.
See the linked renewal instructions. No plaintext player JSON is packaged in the image.

`terminal-image.nix` builds the audit **terminal backend** image, including
Git, `gh`, `skopeo`, SSH, Python, Node, DNS tools, and `basn-audit`.
`hermes-terminal-image.service` loads it before Hermes starts. The image includes
its own runtime dependencies; it does not mount the host Nix store or Podman
socket. Nix evaluation runs through the restricted SSH validator instead.

The terminal sandbox explicitly uses `10.1.1.8` for DNS. Do not inherit the
host's NetBird-local resolver. The rootless outbound rules allow TCP/22 to
Services and Hermes for the restricted audit commands.

The configured audit profile's `cron/output` directory is explicitly mounted
inside its Podman terminal sandbox at `/cron-output`, read-only. Other profiles
are not mounted automatically, and the rest of `.hermes` (credentials, session
databases, and other state) remains unmounted. For example, the latest saved
report for an audit-profile job can be inspected with:

```sh
ls -1 /cron-output/<job-id>
sed -n '/^## Response/,$p' /cron-output/<job-id>/<timestamp>.md
```

Run this through Hermes's **terminal tool**, after activation:

```text
terminal(command="basn-audit", background=true, notify_on_complete=true)
```

The command resolves GitHub and the configured registry domains, tests GitHub
HTTPS, clones fresh public `basn/nixos` main into a unique
`/workspace/nixos-audit.XXXXXXXX/repo`, and prints `CHECKOUT_COMMIT`. It never
reuses `/workspace/nixos-update-check`. Literal OCI references remain a separate
audit: `basn-audit` inspects the configured PostgreSQL image with `skopeo` and
reads restricted runtime status before requesting a candidate-update analysis
of the same commit on nixos-sov. No registry image layers are pulled by skopeo.

Individual access paths inside the terminal sandbox:

```sh
ssh -F /etc/ssh/audit_config audit-services health
ssh -F /etc/ssh/audit_config audit-hermes health
ssh -F /etc/ssh/audit_config audit-nixos-sov "validate <40-character-main-commit>"
ssh -F /etc/ssh/audit_config audit-nixos-sov "candidate <40-character-main-commit>"
skopeo inspect --format '{{.Digest}}' docker://<configured-image-reference>
```

For an image containing both a tag and digest, remove the tag before passing it
to skopeo. Git and these public registry reads do not require a GitHub token.
`gh` is installed, but authenticated GitHub operations need separately scoped
credentials; no general GitHub token is forwarded into this sandbox.

[`modules/hermes-audit.nix`](../../modules/hermes-audit.nix) supplies a dedicated
account on `hermes`, `services`, and `nixos-sov`. There is no arbitrary shell,
upload/SFTP, forwarding, PTY, Docker-group, or trusted-Nix-user access.
Its [sudo-rs rule](#restricted-audit-sudo) allows only the generated, argument-free
health helper. The helper reports selected systemd properties and container
names, images, and status, not service definitions, logs, or environment
variables. Container unit names come from each target's OCI configuration.

Both validator modes accept only a hexadecimal commit matching a newly fetched
main from `https://github.com/basn/nixos.git`. They run as the unprivileged audit
user, serialize requests with the same lock, and use isolated caches and
temporary checkouts. `validate` preserves the existing main-only check:

```sh
nix flake check --no-build --no-write-lock-file
```

`candidate` additionally evaluates every name declared by
`nixosConfigurations`—including the exact `battlestation`, `services`, and
`hermes` outputs—before and after running `nix flake update` in its disposable
checkout. For each output it compares the evaluated system toplevel derivation
and `config.environment.systemPackages` names and versions. It then runs the same
no-build flake check against both baseline and candidate inputs.

The candidate command returns delimited structured JSON followed by a readable
summary. It includes the checked main commit, both lockfile SHA-256 hashes,
changed locked inputs, per-output derivation and evaluated package differences,
all relevant exit codes and bounded error text, and explicit coverage gaps.
These are evaluated package inventories and derivation paths, **not verified
built closure diffs**. No host system closures are built by default, and
evaluation can still encounter import-from-derivation work.

After a successful `nix flake update`, the exact candidate `flake.lock` is kept
mode 0600 under `/var/lib/hermes-audit/candidate-artifacts/` on nixos-sov. The
report names the fixed artifact path and hash; the ten newest artifacts are
retained. The disposable checkout and cache are always removed. The restricted
SSH command does not provide artifact download or upload access, and neither
mode modifies the real checkout, pushes, deploys, or restarts services.

`NIX_FLAKE_CHECK_EXIT` records the real Nix exit code, which is also returned over
SSH. `VALIDATION_SSH_EXIT=255` means SSH failed, not that evaluation failed.
`ENVIRONMENT_ERROR` identifies a clone failure; `REVISION_CHANGED` means main
advanced between the two fetches and requires a new audit. Otherwise, classify
Nix stderr: option/assertion/evaluation failures belong to the repository;
DNS/fetch/daemon/permission/resource failures belong to the execution environment.
The main-only evaluator is capped at 24 GiB address space and 30 minutes. `--no-build`
does not promise that evaluation will never need an import-from-derivation build.

The candidate evaluator is capped at 24 GiB and 90 minutes because it evaluates
both sides for every declared output. `CANDIDATE_AUDIT_SSH_EXIT` is the real
restricted-SSH result. A zero scheduler or agent exit alone is not proof: the
saved report must contain the candidate JSON, actual per-host results, and the
candidate validation exit code.

### Scheduled flake watcher

The versioned prompt in `cron-update-watch-prompt.md` defines the live
`basn-nixos-flake-update-watch` job. The job must run `basn-audit`, wait for its real
exit status, and base update findings on the candidate report. A newer input
revision or hash alone is not a useful-update finding. The watcher assesses the
reported host derivation and package changes for concrete security, stability,
or performance value and states when evaluation or validation is partial or
blocked. It must not describe evaluated inventories as built closure diffs.

Literal OCI image/tag/digest checks remain a separate part of `basn-audit`; do
not infer container-image changes from `nix flake update`. During acceptance
testing, suppress Home Assistant notifications explicitly and verify the new
saved cron report rather than relying on scheduler `ok`.

### Credentials and approvals

The SSH private key is SOPS-encrypted in `secrets/audit-ssh.yaml` under the
existing Hermes creation rule. SOPS installs it root:hermes, mode 0440, and the
sandbox receives a single read-only bind mount. It is never embedded in the
terminal image. `audit-known-hosts` contains public host keys read over existing,
strictly verified SSH connections; host-key checking remains mandatory.
Replacing the SSH key requires rotating both the SOPS secret and the public key
in `../../modules/hermes-audit-key.pub`, then recreating the sandbox's secret
mount as part of an approved activation.

The default operational profile enables `cron.allow_agent_scheduling`: agents
using that profile can create and manage scheduled jobs, not just this session.
This does not enable scheduling in the separate desktop profile or relax approvals.

Manual approvals remain enabled. The response window is 300 seconds; cron and
unattended approval requests deny rather than wait for an absent operator.
No Python, shell, or `execute_code` wildcard is allowlisted. In the Webapp
chat or terminal TUI, review the approval card and choose **Once**. In a
messaging session, approve the pending request in that same conversation.
An unanswered request or explicit denial must not be retried through another
tool. A standalone Python import of a Hermes tool is not a complete interactive
frontend: script approval needs the frontend's callback/transport.

To verify the real approval flow, ask Hermes in its interactive interface to run
this exact harmless `execute_code` script and choose **Once** on its prompt:

```python
print("HERMES_APPROVAL_PROBE_OK")
```

Success requires the marker in the tool result, a successful tool status, and
no unanswered approval timeout. A dry-run verdict is not proof of that flow.

### Activation boundary

Building these configurations does not activate the audit access. Obtain explicit
approval to activate the SSH accounts on the two remote targets and Hermes,
reload Hermes's firewall/SSH configuration, and restart Hermes and its terminal
sandbox. First check each target's auto-upgrade service/timer and compare the
proposed generation with live application unit paths. Abort if activation would
restart unrelated application containers.

For the runtime migration, use the [one-reboot cutover](#podman-boot-cutover-and-rollback).
Changing image or DNS settings does not retrofit an already-running container.
For an image-pin update in Podman, see the replacement behavior documented under
[Desktop profile](#desktop-profile).

After activation, run `basn-audit` and the approval probe through Hermes, confirm
the active generations, and check failed units. Do not use host-side commands
as substitutes for these backend acceptance tests.

Offline security/exit-status tests, after building the nixos-sov output:

```sh
python3 tests/hermes-audit.py /nix/store/<built-dispatcher>/bin/hermes-audit-dispatch
```

Resolve the dispatcher path from the evaluated audit user's authorized key or
the built SSH configuration; do not substitute an arbitrary user command.

### Restricted audit sudo

After authorized activation, verify that `ssh -F /etc/ssh/audit_config
<audit-target> health` succeeds from the Hermes terminal sandbox for
`audit-hermes`, `audit-services`, and `audit-nixos-sov`. On each target, as
root, use `sudo -l -U hermes-audit` to verify that the only entry is the exact
store path of `hermes-runtime-health`, marked `NOPASSWD` and followed by `""`
(no arguments). Use `sudo -l -U hermes-audit -- <helper-path> extra` and
`sudo -l -U hermes-audit -- /run/current-system/sw/bin/id` to confirm both
are denied by sudo-rs without executing either command.
