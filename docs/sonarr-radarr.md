# Sonarr and Radarr: strict ingress on Services

The `services` nginx routes for `https://sonarr.basn.se` and
`https://radarr.basn.se` require Authentik for UI, API and WebSocket requests
from both LAN and public networks. The `/outpost.goauthentik.io` locations
serve the Authentik protocol only. Services passes application credentials to
Sonarr or Radarr after Authentik admits the request. The deployed nginx change
keeps the existing Authentik application groups: `sonarr` for Sonarr and
`radarr` for Radarr. Group policy is managed in Authentik.

The Services upstreams and native Bandit endpoints remain
`http://192.168.180.10:8989` (Sonarr) and `http://192.168.180.10:7878` (Radarr).
Bandit's listeners, firewall and native authentication are unchanged so existing
clients, including Muxarr, can continue using their current URLs and API keys
without an Authentik session. Direct connections are still subject to the apps'
own authentication. A browser with network access to Bandit can still reach
the native login on the direct URL; the Authentik group gate applies to the
Services hostnames. The strict ingress retains native login and API access
on Bandit.

## Strict ingress with existing Authentik groups and native login

These are rollout and verification steps for future use.

1. Before an authorized rollout, record the running Services generation and
   check `nixos-upgrade.timer` and `nixos-upgrade.service` so an automatic
   switch cannot undo the verified ingress. Confirm a restorable Authentik
   database backup, administrator access, and required native login on both
   apps, including direct access. Stop if native login is disabled or
   bypassed for the upstream requests. Check LAN and public DNS resolve each
   hostname to Services and ensure Bandit's native ports are not published
   through public DNS, port forwarding or another public ingress. Keep
   credentials and full configuration files private.
2. Coordinate an ingress hold for these two hostnames, on LAN and public
   paths, while applying the Services generation. In Authentik,
   confirm each existing **Proxy Provider** uses **Forward auth (single
   application)** with its exact HTTPS hostname, attached to its own existing
   application and assigned to the embedded outpost. Preserve the existing
   objects and assignments. Verify unauthenticated paths are empty,
   Authorization-header interception and HTTP Basic credential generation
   are disabled, and no competing provider or broad domain-level fallback
   can admit unintended users.
3. In each application's **Policy / Group / User Bindings**, verify its
   existing enforcing, enabled, non-negated, non-dry-run group binding:
   `sonarr` or `radarr` respectively. Review effective membership, including
   any membership inherited from child groups.
4. Activate the approved `services` closure. Verify `/run/current-system`,
   `nginx -t`, and the nginx unit on Services. There is no Bandit switch or
   client migration for this change. Before lifting the ingress hold, verify:

   | Path | Expected result |
   | --- | --- |
   | Both HTTPS names, from LAN and outside | Anonymous UI, API and WebSocket requests are intercepted, even with a valid native API key. A signed-in user outside the relevant app group is denied. |
   | Each HTTPS name, signed in as a member of its app group | The app's native login still appears. Complete native login and verify the UI, SignalR updates and a protected API request. |
   | Bandit's existing direct URLs | The UI still requires native login. Existing authorized API clients, including Muxarr, can perform real operations using their current URLs and credentials. A redirect, login HTML or cached result does not prove API success. |

If verification fails, keep the two hostnames held until the strict ingress
and effective group policies can be verified. Restore an earlier Services
generation only while they are held because the previous generation bypasses
Authentik for LAN requests.

## Optional Authentik group migration

Moving Sonarr and Radarr to `friends` is a separate, optional Authentik change.
If approved later, review direct and inherited group membership, then edit
each existing application binding in place to use `friends`, preserving
binding order and enforcement. Recheck allowed and denied access, including
existing outpost sessions, and expire sessions as needed. Any binding rollback
must be done separately in Authentik; a Services generation rollback does not
revert Authentik database state.

## Future single-login option

Keep required native authentication. The existing direct endpoints carry both
the UI and API on the same listeners. Enabling External would remove native UI
login from direct connections too, allowing browsers that can reach Bandit to
avoid the Authentik group policy on Services. Keep External disabled until a separate
backend boundary is approved and verified.

A possible follow-up is to keep the old IP and port for an API-only relay on
Bandit, move the real apps to loopback, and give Services a separate trusted
upstream. The relay would admit only host-local and Podman-bridge traffic to
the old IP, and require the client's original `X-Api-Key` on every permitted
request. A separate fixed `GET /api/v3/diskspace` check could validate the key
against the app without cookies, Authorization, client query parameters, or a
stored copy of the key. It would have no UI fallback and no public API route.
The host firewall would need to reject LAN and VPN traffic independently of
NetBird's `wt0` accept rule. The bridge interface is an additional restriction;
membership on the shared bridge is not a client identity.

The pinned Muxarr client uses `X-Api-Key` on `/api/v3/` reads and writes, and
Prowlarr's Sonarr and Radarr clients use that header for status and indexer
operations. This supports investigating the relay, but does not establish
compatibility for every current client. An existing native client arriving
from LAN or VPN would lose access, and a client using only query or bearer
credentials would not pass this header-only check. Before accepting a relay
cutover, verify the client inventory, real reads and writes from each existing
runtime, and the auth check on the installed versions: valid key succeeds,
missing or wrong key is denied even with a browser session, and no UI or
alternate ingress is reachable. These results have not been established, so
this patch retains the current endpoints and native login.

## Repository checks

Run `nixfmt --check machines/services/services/nginx.nix` and
`git diff --check`. The [documented flake validator](../README.md#standalone-validation-local-or-ci)
can evaluate the changed `services` output with import-from-derivation disabled
and lock writes and updates forbidden:

```sh
bash scripts/validate-flake.sh --host services
```

Evaluation does not verify live group bindings, direct-path exposure or client
operations.
