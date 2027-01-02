# Services

Flake output: `services`.

Services is the general application host. It runs Podman workloads, Blocky,
Nginx, Uptime Kuma, py-kms, Vaultwarden, Vikunja, the AC service, monitoring,
Authentik, Miniflux, SearxNG, the network optimizer, and ZnapZend. Service
modules live in `services/`; SOPS declarations are in `sops.nix`.

The Hermes API ingress `api.hermes.basn.se` proxies only the exact model-list
and chat-completion routes to Hermes, using its bearer auth rather than the
Authentik helper. Blocky maps it to `10.1.1.8` internally. Public DNS and ACME
validation remain deployment prerequisites. See
[Hermes API details](../hermes/README.md#opencode-api).

`hermes.basn.se` proxies the gateway Webapp on `10.1.1.10:9119` with WebSocket
upgrades and Authentik OIDC in Hermes. Nginx sets the trusted forwarding
headers and denies browser host-terminal routes.
See the [Webapp cutover and validation](../hermes/README.md#gateway-webapp).

## Configured services

- Podman and managed container refresh/prune jobs; Blocky; Nginx; and Uptime
  Kuma.
- Authentik, Vaultwarden, Vikunja, native Miniflux, SearxNG,
  py-kms, the AC service, and the network optimizer.
- Prometheus/Grafana monitoring, ZnapZend, OpenSSH, ZFS auto-scrub, and TRIM.

[`services/monitoring.nix`](services/monitoring.nix) uses Grafana from the
locked `nixos-26.11-small` input, which now includes 13.3.3 and the fixes
previously supplied by the [local backport](https://github.com/NixOS/nixpkgs/pull/600760).

Vikunja deployment prerequisites, authentication policy, backup, and restore
procedures are documented in [`../../docs/vikunja.md`](../../docs/vikunja.md).
Native [Miniflux](services/miniflux.nix) is available at `rss.basn.se` to the
existing `basn` account via Authentik OIDC. The `miniflux-postgres-backup.timer`
writes daily logical dumps to `/var/lib/miniflux-backups`; these are local copies.
The retired `freshrss.basn.se` hostname rejects HTTPS and returns HTTP 410.
The PinePods public ingress and declarative Authentik application are documented
in [`../../docs/pinepods.md`](../../docs/pinepods.md).
The Muxarr public ingress and manual Authentik prerequisites are documented in
[`../../docs/muxarr.md`](../../docs/muxarr.md).
Sonarr and Radarr's strict ingress and existing per-app Authentik groups are
documented in [the ingress runbook](../../docs/sonarr-radarr.md).
Services proxies gated native Silo ingress at `silo.basn.se`, with an Authentik
OIDC application limited to direct `friends` members. See the
[Silo rollout, public gate and recovery checks](../../docs/silo.md).
The repository no longer configures a vhost for `jellyfin.basn.se`; see the
[retirement verification and rollback notes](../../docs/silo.md#jellyfin-retirement).
TypeType's public TLS and Authentik ingress remains here and relays to Bandit.
During the [2026-12-21 TypeType upgrade](../../docs/typetype.md#2026-12-21-upgrade--typetype-go-1241),
the Services relay returned HTTP 200 and public HTTPS returned an Authentik
HTTP 302 redirect. Authenticated functionality was not tested for that upgrade.

## Network Optimizer 2.12.13 upgrade

The repository pins Network Optimizer and its companion speed-test image to
[2.12.13](https://github.com/Ozark-Connect/NetworkOptimizer/releases/tag/v2.12.13).
Both GHCR indexes, Linux/amd64 manifests and image configs were checked by
SHA-256 and match the
[release revision](https://github.com/Ozark-Connect/NetworkOptimizer/tree/41f0a72d2076980d7e94b76cad8e713838233db4).
The application binds to loopback port 8042 behind Authentik at
`network.basn.se`; speed-test publishes only `127.0.0.1:3005`.

Upstream supports an in-place container upgrade. From the previous repository
pin, 2.12.11, startup applies the
[2.12.12 AP tilt and height migration](https://github.com/Ozark-Connect/NetworkOptimizer/blob/v2.12.13/src/NetworkOptimizer.Storage/Migrations/20261228040000_AddApTiltAndPlannedApHeight.cs).
Before deployment, verify a usable pre-upgrade backup of
`/docker/networkoptimizer`, the credential key, and any external monitoring
datastore in use. Roll back both images together with compatible persisted
state if needed; reverting image pins cannot undo changes made to UniFi.

2.12.13 can toggle SNMP off and back on for a device that stops reporting
traffic, using a UniFi account with permission to change device settings.
Upstream notes that idle interfaces can trigger an unnecessary restart.
Review the SNMP alerts as well as LAN Health and speed tests after deployment.
The optional On-Site/On-Gateway Agent is a separate upgrade; upstream's Agent
is unchanged from 2.12.10 through 2.12.13.

### Network Optimizer 2.12.8 upgrade

The earlier repository update pinned both images to
[2.12.8](https://github.com/Ozark-Connect/NetworkOptimizer/releases/tag/v2.12.8).
Both GHCR indexes, Linux/amd64 manifests and image configs were checked by
SHA-256 and match the
[release revision](https://github.com/Ozark-Connect/NetworkOptimizer/tree/514432fb11bcb55b1913a5caf8963ba255bccd19).
The application binds to loopback port 8042 behind Authentik at
`network.basn.se`; speed-test publishes only `127.0.0.1:3005`. The data and log
paths and read-only SSH-key mount are unchanged.

Upstream documents an in-place container upgrade. The
[2.12.6–2.12.8 comparison](https://github.com/Ozark-Connect/NetworkOptimizer/compare/v2.12.6...v2.12.8)
adds no database schema migration files. [2.12.7](https://github.com/Ozark-Connect/NetworkOptimizer/releases/tag/v2.12.7)
persists InfluxDB rollup progress and can do one last full pass on first start
on installations with less than 30 days of monitoring history. The 2.12.8
zone-based firewall checks can raise new findings, including modem-management
exposure or VPN kill switch gaps. The modem-management fix drafts a Change
Control plan for review.

For deployments coming from an older release, the
[2.12.6 migration](https://github.com/Ozark-Connect/NetworkOptimizer/blob/v2.12.6/src/NetworkOptimizer.Storage/Migrations/20261221133537_AddHealthCheckPortCycle.cs)
adds fields to existing health-check definitions. The new disconnected-device
check can bounce an upstream switch or gateway port if the remedy is configured.
[2.12.5](https://github.com/Ozark-Connect/NetworkOptimizer/releases/tag/v2.12.5)
adds optional scheduled full exports. If you omit the credential key from an
export, keep it separately; restoring without it loses saved credentials and
Change Control snapshots and disables authenticator-based two-factor login.

The [2.12.4](https://github.com/Ozark-Connect/NetworkOptimizer/releases/tag/v2.12.4)
VPN Kill Switch audit can flag routes that lack WAN blocking; it does not
apply gateway rules. That release also adds
Wi-Fi client Satisfaction Reasons (per-reason scores require AP Telemetry),
corrects false Link Errors on busy links and extends Performance Tweaks support
to UniFi OS 6.1.12 EA on UCG devices.

Before any push that could reach the Services nightly auto-upgrade, confirm
the running version and verify recovery from a backup of
`/docker/networkoptimizer` and any external monitoring datastore in use.
[CI is not a deployment gate](../../docs/github-build-cache.md#scheduling-and-failure-behavior).
If the live install is still on 2.11.5, it can upgrade in place, but startup can
migrate persisted state. Restoring the prior image alone cannot undo data or
gateway changes. Review these effects for the sites in use:

- [2.11.6](https://github.com/Ozark-Connect/NetworkOptimizer/releases/tag/v2.11.6)
  replaces custom labels on UniFi-discovered device targets once. Record those
  labels if needed; manually added targets keep theirs. Automatic Blocking can
  replace a gateway policy that references a missing UniFi list.
- [2.12.0](https://github.com/Ozark-Connect/NetworkOptimizer/releases/tag/v2.12.0)
  backfills 14 days of LAN Health from recorded data on first start, adding
  InfluxDB load. Security Audit history and PDFs now default to 90-day
  retention, with the latest audit kept. The
  [floor-plan migration](https://github.com/Ozark-Connect/NetworkOptimizer/blob/v2.12.3/src/NetworkOptimizer.Storage/Migrations/20261201090000_ClearImportedWallBands.cs)
  clears legacy wall-height bands on wall segments without a reverse
  migration; doors, windows and guardrails keep theirs. Re-import or set
  the height again where needed.
- [2.12.1](https://github.com/Ozark-Connect/NetworkOptimizer/releases/tag/v2.12.1)
  corrects the buckets used by secondary sites when the main site uses custom
  InfluxDB bucket names. Historical points in the default buckets stay there.
  [2.12.2](https://github.com/Ozark-Connect/NetworkOptimizer/releases/tag/v2.12.2)
  changes the default periodic UniFi block-list update interval to two hours
  on sites without an On-Gateway Agent; **Update UniFi Network every** still
  controls it per site.
- 2.12.3 moves existing **Fast** firmware rollout and Autopilot pace settings
  to **Balanced** because the new **Fast** can reboot an entire Wi-Fi wave at
  once. It also lowers stored unsigned blocked incoming medium-risk flow
  events from High to Low and assigns missing rule order to existing Change
  Control DNS redirects while a site is on UniFi Network 11.1. Review the Audit
  Log and re-accept any Change Control baseline that did not stick. Review
  gateway settings and authorize any applicable automatic UniFi policy or NAT
  writes before deployment.

After an authorized deployment, verify both containers, the authenticated UI,
persisted state, speed tests, RTT/traceroute results and enabled blocking
policies. Review new VPN Kill Switch findings where applicable. The optional
On-Site/On-Gateway Agent is upgraded separately. Its 2.12.8 update fixes false
WAN Flood Protection alerts and retains 2.12.6 support for UniFi 5G or LTE
modems plugged into a gateway WAN port.

Earlier 2.11 upgrade context: the
[2.11.5 release](https://github.com/Ozark-Connect/NetworkOptimizer/releases/tag/v2.11.5)
adds Path Map and fixes monitoring, Change Control, SQM and audit behavior.
Startup adds nullable route history columns to persisted state.
Previously acknowledged **Threat: Actively Targeted Port Forward** findings
must be acknowledged once more after upgrading. The optional On-Site/On-Gateway
Agent update mitigates Live Traffic out-of-memory failures on EFG/UDM-Beast;
it is not included here. Review affected AP Group WLANs created by earlier
Change Control versions: upstream requires manually choosing Group under
Broadcasting APs in UniFi. Any live corrections require separate authorization.
The preceding [2.11.4 release](https://github.com/Ozark-Connect/NetworkOptimizer/releases/tag/v2.11.4)
fixes gateway public-block-list policies, traceroutes, invalid RTT samples and
Wi-Fi recommendations. Already persisted bad RTT values remain; upgrading does
not repair them. If gateway Automatic Blocking is enabled, existing UniFi
policies are corrected automatically within minutes of upgrading: review live
settings and authorize that policy mutation before deployment.
Review the [2.11.3](https://github.com/Ozark-Connect/NetworkOptimizer/releases/tag/v2.11.3),
[2.11.2](https://github.com/Ozark-Connect/NetworkOptimizer/releases/tag/v2.11.2),
[2.11.0](https://github.com/Ozark-Connect/NetworkOptimizer/releases/tag/v2.11.0)
and [2.11.1](https://github.com/Ozark-Connect/NetworkOptimizer/releases/tag/v2.11.1)
notes before deployment; back up persisted
state at `/docker/networkoptimizer` and test recovery first (see backups below).
The invalid-RTT fix needs no Agent upgrade. The optional On-Site Agent update
from 2.11.3 fixes Upstream Path Discovery; agent upgrades and gateway traceroute
installation remain separate live operations.
2.11 adds Change Control writes and optional CAKE shaping; do not apply plans or
deploy shaping without separate authorization (the first Adaptive SQM deploy
after upgrading can drop packets on every WAN for about a second). Review the
default-enabled per-site Live Traffic/DNS capture setting before upgrading an
On-Gateway Agent; flows and lookups are held in memory while the page is open.

Earlier upgrade context: the
[2.10.7 release notes](https://github.com/Ozark-Connect/NetworkOptimizer/releases/tag/v2.10.7)
cover connection recovery, Multi-WAN tracing, monitoring and alert fixes, Go
security updates, and Alpine brotli/curl/expat security fixes in the speed-test
image. AP Agents receive rebuilt binaries automatically after deployment.
The optional 2.10.7 On-Site Agent update fixes Multi-WAN source-bound traces on
UniFi gateways without traceroute; it is not performed here. The separately
managed netopt-waf 1.0.4 update fixes blank pages behind WAF Block mode and is
offered in the application's WAF page, not deployed by these pins. The preceding
[2.10.6 release notes](https://github.com/Ozark-Connect/NetworkOptimizer/releases/tag/v2.10.6)
cover Path Localization, server-side logout, and nginx security updates in the
speed-test image. The intervening
[2.10.5 release notes](https://github.com/Ozark-Connect/NetworkOptimizer/releases/tag/v2.10.5)
also describe alert behavior changes, including automatically enabling WAN
degradation alerts on a site's first successful WAN speed test unless customized.
Existing 2.10.3–2.10.6 On-Site Agents remain compatible; older agents may still
use three rather than five probes for Path Localization, and the Multi-WAN
tracing fix requires the 2.10.7 Agent.
The accepted rolling license policy remains documented in the
[2.10.4 release notes](https://github.com/Ozark-Connect/NetworkOptimizer/releases/tag/v2.10.4):
each release converts to Apache 2.0 three years after publication.

## UEFI boot migration

The host configuration uses systemd-boot on the existing 512 MiB FAT ESP at
`/boot` (UUID `E86D-4688`). The GPT partition already has the EFI System type;
do not repartition or reformat it. EFI boot order is left alone: the VM boots
from the UEFI disk's fallback path, `EFI/BOOT/BOOTX64.EFI`. The configuration
restricts the FAT mount to root (`umask=0077`) and limits systemd-boot to five
generations in the main system profile; check actual payload sizes and free
space before staging. The first install can replace the GRUB fallback binary,
so retaining `/boot/grub` on the ESP is not a recovery plan.

Before any push that could auto-activate this change or any disk, profile, or
ESP change on the guest:

1. Recheck the live NixOS release against the exact candidate. Stop on a
   release mismatch; a bootloader migration does not authorize an OS upgrade.
   Verify that neither the auto-upgrade timer nor its service can race the
   change. Do not change their state as part of this migration.
2. Verify hypervisor console access and independent, bootable ZFS-capable
   rescue media or an equivalent rescue VM with access to the disk. Save and
   verify the complete boot tree and GPT metadata off the guest. Verify a
   libvirt-managed point-in-time backup of only this VM's two disks; it does
   not include live EFI variables, vTPM state, or RAM.
3. Check `tank` health and headroom. Take one named snapshot operation for
   `tank/root` (`/`, `/nix`, and ordinary `/var`), `tank/docker` (including
   Authentik PostgreSQL), `tank/dayzweb`, `tank/vaultwarden`, and `tank/vikunja`.
   Verify the exact snapshot names and their shared creation transaction
   group. Do not recursively snapshot the pool or unrelated backup replicas.
   This is a crash-consistent restore point, not a database backup or
   authorization to roll back application state. Prefer booting the prior
   generation; if data recovery is needed, use verified application backups
   or inspect a clone. Verify PostgreSQL backup/restore separately if recovery
   depends on it. ZFS snapshots do not cover the ESP or GPT.
4. After the snapshot, verify durable GC roots for the prior running and booted
   closures if they differ; `/run/booted-system` alone does not survive a reboot.
   Record which prior closure is actually selectable from the backed-up GRUB
   menu. Build only the exact authorized `services`
   revision, copy its trusted closure and stage it with boot-only activation,
   using `NIXOS_INSTALL_BOOTLOADER=1` for the first installation. Before
   rebooting, verify the fallback binary is systemd-boot, the default entry
   targets the intended store closure, and the referenced kernel and initrd are
   present and intact on the ESP. If needed, use independent rescue to restore
   the GRUB boot tree and select the prior closure; restore GPT metadata only
   if it is damaged and a separate recovery decision authorizes it.
5. After reboot, verify the boot ID changed, `bootctl status` identifies the
   current loader as systemd-boot, and the booted, running, and profile
   closures match. Recheck ESP identity and permissions, ZFS health and
   mounts, systemd failures, Authentik readiness and PostgreSQL connectivity,
   Vaultwarden, Vikunja, DayZWeb, and the other ingress/monitoring baselines.

## Container upgrade backups

`tank/docker`, including the persisted Authentik, Network Optimizer and
Red-DiscordBot state, is not covered by the configured ZnapZend datasets.
Before deploying an image upgrade for these services, create and verify
recoverable backups of their persisted state.

## Red-DiscordBot startup update

The PhasecoreX `latest` (`core-audio`) image is pinned to the Docker Hub
[base-image rebuild](https://github.com/PhasecoreX/docker-red-discordbot/actions/runs/50551005974)
of [commit `dec9805`](https://github.com/PhasecoreX/docker-red-discordbot/commit/dec9805205c33516a76629ee39a439550e6be497).
The index, Linux/amd64 manifest and config were checked by SHA-256 on 2026-12-22.
The image keeps Python 3.11 and the existing `/docker/redbot` to `/data` and
read-only local-time mounts. Preserve the existing config, bot credentials,
settings and cogs in `/data`; if the configured datastore is external, back
it up separately.

Without a `REDBOT_VERSION` override, the default automatic-update policy now
runs `redbot-update --no-prompt` on startup and on bot-requested restart.
If an installed older bot lacks the native updater, the image first installs
3.5.25. It can recreate `/data/venv` if the expected Python executable is
missing and records the installed package version in `/data/core/.redbotversion`.
The image digest pins the container, while the updater resolves the bot package
at runtime; [3.5.26](https://github.com/Cog-Creators/Red-DiscordBot/releases/tag/3.5.26)
was the current stable bot release when the image was checked. The existing
weekly container refresh also triggers this update path. Upstream still
supports `REDBOT_VERSION` as a pip version constraint if a fixed bot version
is needed; this host leaves it unset.

Verify Discord login, commands and loaded cogs after an authorized deployment.
Retain the prior image digest and the full pre-upgrade data backup, including
the virtual environment; reverting the digest alone leaves the updated bot and
its persisted data in place.

## Authentik 2026.11 upgrade preflight

Server and worker are pinned to the same official GHCR image index for
[2026.11.1](https://github.com/goauthentik/authentik/releases/tag/version/2026.11.1).
On 2026-12-17, the index, Linux amd64 and arm64 manifests, and image configs
were verified by SHA-256. GitHub's signed release attestation links the index
to the release commit. The
[patch notes](https://version-2026-11.goauthentik.io/releases/2026.11/#fixed-in-2026111)
cover fixes to flow stage ordering, application dashboard caching, and outpost
reconnects, among other changes.

The 2026.11 series is the next stable series after 2026.8.7.
Read the [upstream breaking changes](https://version-2026-11.goauthentik.io/releases/2026.11/#breaking-changes)
before any push that could auto-deploy this upgrade.

- Verify an independent, restorable pre-upgrade backup of the Authentik
  PostgreSQL database and cluster roles/globals, plus persisted media.
  Authentik does not support downgrading a migrated database; retain the
  previous image pin and a tested restore plan. Schedule a maintenance window:
  the event-index migration blocks writes to the events table.
- Under **System → Settings**, verify **Base URL** is `https://auth.basn.se`.
  Authentik requires a Base URL to start after initial setup. Both containers
  supply `AUTHENTIK_WEB__BASE_URL` as a fallback; it does not overwrite a saved
  value.
- Review live integrations and role membership: upgrade any external outposts
  in lockstep, review members of **authentik Read-only** (now granted access to
  the Admin interface), and ensure custom property mappings return a dictionary
  or `None`. Check the release notes for any SAML, Entra ID, RAC, additional
  tenants, or API clients in use; the repository does not establish their live
  inventory.

After an authorized deployment, verify server and worker readiness, the
embedded outpost's forward auth, and OIDC login for configured clients.
Confirm the PinePods blueprint reconciles and test both allowed and denied
PinePods OIDC access. Its blueprint remains version 1; only its editor schema
reference changed.

## PostgreSQL security maintenance gate

Authentik and TypeType share the refreshed Docker Hub PostgreSQL 17.12
image on Debian Trixie. The rebuild updates the base layers and retains
the PostgreSQL package version, entrypoint, and data path. Authentik's
Redis 7.4.12 on Alpine 3.22 still matches its existing pin. Both registry
indexes, Linux/amd64 manifests, and configs were checked by SHA-256 on
2026-12-22.

The original PostgreSQL upgrade from 17.11 to 17.12 fixes
[CVE-2026-6460](https://www.postgresql.org/support/security/CVE-2026-6460/)
(also fixed in 18.7). The [17.12](https://www.postgresql.org/docs/release/17.12/)
and [18.7](https://www.postgresql.org/docs/release/18.7/) release notes require
these gates when crossing that version boundary for Authentik,
[TypeType](../../docs/typetype.md) or [PinePods](../../docs/pinepods.md):

- Before deployment, obtain fresh recoverable backups of every application
  database and cluster roles/globals; test restoration with the target image and
  retain independent recovery copies. Authentik's `/docker/authentik/backups`
  directory is provisioned, but no recurring backup is configured here.
- Inventory extensions and C-language functions in **every database**, plus
  shared/session/local preloads and their libraries. No custom extensions or
  preloads are declared here; the live inventory is unknown. Rebuild C extensions
  against the target PostgreSQL release for full protection; some require source
  changes. Verify target builds and compatibility before switching. Do not disable
  `composite_type_mismatch` protections to make an extension work.
- Minor upgrades within each major do not require dump/restore. Review affected
  indexes and plan authorized `REINDEX` after updating: unconstrained `bpchar`
  btree columns (not `CHAR(n)`), suspected GIN vacuum/page-split corruption, and
  TOAST indexes affected by concurrent reindexing/"missing chunk" errors.
  PostgreSQL 18 also needs review of parallel GIN builds with keys over 65535 bytes.
- No PostgreSQL incremental backup is configured here, but verify live usage.
  Existing incremental files are untrusted; if used, take a new full backup
  **after updating** as the next incremental baseline. Updating alone does not
  repair existing WAL summaries. PinePods' logical dumps are not incremental.

All backups, restores, reindexing, restarts and deployment require explicit live
authorization. This repository patch performs none and is not live remediation.

## Build

```sh
nix build .#nixosConfigurations.services.config.system.build.toplevel --no-link
```
