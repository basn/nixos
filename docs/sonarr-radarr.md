# Sonarr and Radarr: strict ingress on Services

The `services` nginx routes for `https://sonarr.basn.se` and
`https://radarr.basn.se` require Authentik for UI, API and WebSocket requests
from both LAN and public networks. The `/outpost.goauthentik.io` locations
serve the Authentik protocol only. Services passes application credentials to
Sonarr or Radarr after Authentik admits the request. The deployed nginx change
keeps the existing Authentik application groups: `sonarr` for Sonarr and
`radarr` for Radarr. Group policy is managed in Authentik.

The Services upstreams and direct Bandit endpoints are
`http://192.168.180.10:8989` (Sonarr) and `http://192.168.180.10:7878` (Radarr).
The [Bandit authentication trials](#bandit-external-authentication-trials)
keep the listeners, firewall, client URLs and native API keys in place. Direct
API clients, including Muxarr, continue to use their keys without an Authentik
session. The Authentik group gate applies to the Services hostnames.

## Original strict ingress rollout

These steps describe the Services rollout with native login still enabled on
both apps, before the separate Bandit trials.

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

## Bandit External authentication trials

Sonarr already runs in `External` mode. The Radarr trial applies the same
settings to Radarr. Each Services hostname uses Authentik as the only UI
login, with its own existing application group. Bandit accepts login-free
direct UI access from approved trusted local clients. In practice any source
that can reach the raw listener can open the UI: TCP/8989 for Sonarr and
TCP/7878 for Radarr. Protected API requests still check the native key, but
browsers that can open the UI can obtain it from the UI bootstrap. Treat
reachability of either raw port as full access to that app.

Both Bandit service definitions set `auth.method = "External"` and
`auth.enabled = false`. The second setting takes precedence over a legacy
`AuthenticationEnabled=true` in `config.xml`, which would otherwise force
Forms authentication.

1. Before switching, record Bandit's running and profile closures and check
   the auto-upgrade timer and service for a possible race. Verify a restorable
   private backup of the app's `config.xml`; record its current auth method,
   local bypass policy and direct UI/API behavior for rollback. For the Radarr
   trial, retain the previous generation with Sonarr's working `External`
   configuration. Verify that `sonarr.basn.se` enforces `sonarr` and
   `radarr.basn.se` enforces `radarr`.
2. Review firewall, forwarding and alternate ingress. Test the app's raw
   port from a separate Internet connection over IPv4 and any configured
   public IPv6. For Radarr, test TCP/7878 separately: a passed test for
   TCP/8989 or for `https://radarr.basn.se` does not cover the raw Radarr
   listener. Review guest and other known routed paths and test NetBird or
   other VPN paths separately. Record the tested paths and stop if any known
   unapproved source can reach the port.
3. Before an authorized switch, compare the built closure with the running
   Bandit generation. The Radarr trial should only change Radarr's runtime
   configuration; stop if other runtime changes are present. Check whether
   the switch or rollback could restart Silo directly or through rclone,
   and record whether `/run/silo/public-ready` is present. A Silo restart
   clears that file; if Silo was publicly available, plan for an interruption
   and follow its [private verification and release procedure](silo.md#private-verification-release-and-recovery)
   before any authorized reopening.
4. After the switch, confirm the expected Bandit generation, the app's service
   (`radarr.service` for this trial), and its listener. Run these checks
   without logging keys, cookies or the UI bootstrap response:

   | Path | Expected result |
   | --- | --- |
   | Direct app URL from an approved local client | A fresh browser opens the UI without native login. In standalone requests to `/api/v3/diskspace`, missing and wrong keys are rejected; the existing valid key returns JSON. |
   | Muxarr's existing direct API connection | From Muxarr, complete a real native API read using its existing Radarr URL and credentials. Login HTML, a redirect or cached results do not prove the integration works. |
   | Both HTTPS names from LAN and outside | Authentik intercepts anonymous UI, API and WebSocket requests, even with a valid native key. A signed-in user outside the relevant app group is denied; a member opens the UI without a second login and gets SignalR updates. |
   | Raw Radarr TCP/7878 from an unapproved network | Unreachable. Repeat the pre-switch test from an independent Internet connection. |
   | Sonarr during the Radarr trial | Direct UI and API behavior still matches the working Sonarr baseline. |

If exposure or authentication differs from these expectations, keep affected
access restricted and restore the recorded previous Bandit generation. For
Radarr rollback, verify its prior native auth and local bypass policy, Sonarr's
working `External` mode, and existing native API clients, including Muxarr.
If rollback does not restore the affected app's auth policy, restore its
pre-trial authentication settings privately from the backup and recheck them.
Remove only the affected app's trial override before the next deployment.

## Repository checks

Run `nixfmt --check machines/bandit/services/{sonarr,radarr}.nix` and
`git diff --check`. The [documented flake validator](../README.md#standalone-validation-local-or-ci)
can evaluate the changed `bandit` output with import-from-derivation disabled
and lock writes and updates forbidden:

```sh
bash scripts/validate-flake.sh --host bandit
```

Evaluation does not verify live group bindings, direct-path exposure or client
operations.
