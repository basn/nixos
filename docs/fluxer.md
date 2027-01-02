# Fluxer on nixos-sov2

`fluxer.basn.se` is staged on [Cygate2](../machines/cygate2/README.md).
[The host configuration](../machines/cygate2/configuration.nix) sets all
three `services.cygate2Fluxer` switches to `false`: `enable`, `media.enable`
and `oidc.enable`. Start with just `enable`. It controls the mount declaration,
container (including backups), and Fluxer Nginx vhost. The existing Kuma
vhost is `cygate2.basn.se`.

[The service](../machines/cygate2/services/fluxer.nix) pins the upstream
[all-in-one release 2026.1231.64307](https://github.com/fluxerapp/fluxer/releases/tag/fluxer-release%402026.1231.64307)
by image manifest digest. Podman runs the image with its default user
(`65532:65532`) and the upstream 130-second stop grace period for PostgreSQL.
Nginx terminates HTTPS with ACME and proxies `/`, including WebSockets, to
`127.0.0.1:18080`. It accepts request bodies up to 512 MiB, streams uploads,
and replaces the incoming `X-Forwarded-For` with the peer address.

## Before activating web and chat

1. Coordinate publishing the enable change with `nixos-upgrade.timer` and
   `nixos-upgrade.service`: this host can activate `main` overnight. Confirm a
   successful build of the intended revision for `nixosConfigurations.nixos-sov2`.
2. Verify CPU, RAM and disk capacity against the [upstream requirements](https://docs.fluxer.com/operator/docker/).
   Allow for database and upload growth, backups and restore scratch space
   within the proposed 40 GiB quota, and room in the host's container storage
   for the image. `osdisk` also serves the host and its other services.
3. Manually provision the dedicated `osdisk/fluxer` dataset with
   `mountpoint=legacy` and `quota=40G`. If it already exists, inspect its
   properties, mount and contents before making changes. Before mounting,
   verify that `/var/lib/fluxer` has no pre-existing files on the underlying
   filesystem. For a new dataset:

   ```sh
   sudo zfs create -o mountpoint=legacy -o quota=40G osdisk/fluxer
   sudo mkdir -p /var/lib/fluxer
   sudo mount -t zfs osdisk/fluxer /var/lib/fluxer
   findmnt -rn -M /var/lib/fluxer -o TARGET,SOURCE,FSTYPE,FSROOT
   ```

   Only after `findmnt` reports
   `/var/lib/fluxer osdisk/fluxer zfs /`, create the private data directory:

   ```sh
   sudo install -d -o 65532 -g 65532 -m 0700 /var/lib/fluxer/data
   ```

   The enabled system configuration takes over mounting the dataset. Fluxer
   requires that exact mount and a real `data` directory on it with the
   stated ownership and mode. It fails to start if either prerequisite is
   missing and stops on loss of the mount unit.
4. Set the public `A` record for `fluxer.basn.se` to the intended ingress IPv4
   address and route TCP 80/443 to Cygate2 for ACME HTTP-01 and HTTPS. Verify
   public and internal name resolution from intended clients. The host has
   IPv6 disabled; do not publish an `AAAA` record for this origin. Arrange the
   encrypted off-host copy and recovery described below before relying on this
   instance for real data.

## First boot and checks

- Check `var-lib-fluxer.mount`, `podman-fluxer.service`, Nginx, and the
  `fluxer.basn.se` ACME units. Once healthy, test the upstream with
  `curl --fail -H 'Host: fluxer.basn.se' http://127.0.0.1:18080/_health`,
  then test `https://fluxer.basn.se/_health` from a client. Verify the
  certificate, HTTP-to-HTTPS redirect, and that Kuma still loads with its own
  certificate. Port 18080 must not be reachable from other machines.
- In a private administrative terminal, run
  `sudo podman exec fluxer fluxerd setup-token`. Keep the token out of
  transcripts, logs and tickets. Open `https://fluxer.basn.se/` and use the
  wizard to create the first local administrator. The wizard's username vs.
  email sign-in choice cannot be changed after the first account exists.
  Email sign-in needs working mail delivery for normal verification and
  resets; mail delivery is not configured here.
- Set **Registration** to **Closed** in the Fluxer admin panel immediately
  after setup. From a signed-out browser, verify local sign-up and invite
  registration are blocked, and verify local admin sign-in and recovery.
  Sign in from a client, send a message and upload and download a file;
  verify the gateway stays connected over WebSockets.

## Optional Authentik sign-in

Use Fluxer's native **Single Sign-On (SSO)**. No Authentik proxy or Nginx
authentication layer is needed.

1. In Fluxer's **Instance Config → Single Sign-On (SSO)**, copy the exact
   **Redirect URI** shown. Register that URI verbatim as a strict redirect
   in an Authentik confidential OAuth2/OIDC provider. Use the `fluxer`
   application slug and client ID `fluxer`, matching the issuer
   `https://auth.basn.se/application/o/fluxer/`. Verify discovery is reachable
   from the container with HTTPS. Use the `openid email profile` scopes and,
   for email sign-in, ensure the provider supplies a trustworthy
   `email_verified` claim. Keep userinfo signing off.
2. Bind an access policy on the Authentik application that permits only the
   intended Fluxer group. Give that policy and group an explicit denial test
   with an account outside the group. Closed local registration does not
   prevent OIDC account creation if automatic provisioning is enabled.
3. From the repository root, create the host's `secrets/` directory and edit
   `machines/cygate2/secrets/fluxer.yaml` through `sops` using the existing
   age recipients in [`.sops.yaml`](../.sops.yaml). Set `oidc_client_secret`
   inside the SOPS editor. Verify the file is encrypted and the host can
   decrypt it before enabling `oidc.enable`. The service reads only the
   runtime file through `FLUXER_SSO_CLIENT_SECRET_FILE`; leave the admin
   panel's client secret field alone. Saved admin settings can override the
   environment, so check effective settings before assuming a switch or
   secret rotation took effect.
4. Keep **Require SSO** and **Automatically provision users on first SSO
   login** off initially. Link the existing admin account from the web app's
   account settings and test sign-in, group denial, and local recovery.
   Consider enabling provisioning only after group access works and existing
   users have linked their accounts. Keep the local admin recovery credential
   offline. Before any separately approved enforcement, test an Authentik
   admin sign-in and Fluxer's independent recovery using an Admin API key
   with `instance:config:update`, following the
   [upstream recovery procedure](https://docs.fluxer.com/operator/sign-in/#require-sso).

## Optional voice and video

Enable `media.enable` only after deciding how to deliver TCP 7881 and UDP
7882 directly to the host. This starts LiveKit, publishes the two Podman ports
and opens the matching NixOS firewall ports. Forward both on the upstream
firewall or NAT if needed; Nginx does not proxy those ports. Check the public
address advertised by LiveKit. If STUN detects the wrong address, configure
`FLUXER_LIVEKIT_NODE_IP` with the intended external IPv4 address. Test a call
between clients on different external networks, including UDP media and TCP
fallback.

## Backups, monitoring and recovery

- Fluxer itself schedules a full backup daily at **03:00 UTC** while running.
  It keeps the latest **three** successful scheduled backups under
  `/var/lib/fluxer/data/backups`; native pre-upgrade database backups have
  separate retention. During backup the app may briefly serve a maintenance
  page. The native scheduler estimates the free space it needs before
  writing, writes private `0600` archives in the `0700` directory, and
  renames a completed archive into place before pruning. Keep room for a
  new archive and its temporary database dump in addition to the retained
  copies. Account for snapshots and other usage in the same pool.
- Monitor the public `/_health` endpoint (allow for maintenance), systemd
  failures, logs via `journalctl -u podman-fluxer.service`, `scheduled backup
  failed:` messages, archive age, and ZFS pool and dataset headroom. A missed
  scheduled hour while the container is down is not a successful backup.
  For a manual end-to-end backup check, use `sudo podman exec fluxer fluxerd backup`
  and validate the resulting archive with `fluxerd restore --check` as shown
  in the [upstream backup guide](https://docs.fluxer.com/operator/backups/).
  Manual archives are outside scheduled retention.
- The off-host destination is undecided. Before production use, choose a
  destination independent of `osdisk`, arrange a monitored transfer of
  completed archives with encryption before they leave the machine, and
  verify retention, retrieval and decryption. Keep decryption credentials
  independently recoverable. Archives contain database contents, uploads
  and instance secrets; the local copies are private but unencrypted.
- Rehearse a restore on an isolated dataset with the recorded image digest
  and deployment settings. Verify logins, messages, uploads and search
  after restoration. For production recovery, coordinate automatic upgrades,
  check the exact mount and permissions, preserve the current state if
  possible, and stop `podman-fluxer.service` before using the upstream Podman
  restore procedure with the image digest and `/var/lib/fluxer/data` as its
  data bind. Check free space for the archive and restore staging first.
  Restore data from the same or an earlier Fluxer release than the running
  image. Reapply runtime settings and SOPS credentials from the host
  configuration as needed and repeat the service checks.
- To take Fluxer offline, revert `enable` to `false` in the revision the
  host follows, then activate the matching configuration. Preserve the
  dataset. For version rollback, retain a verified pre-upgrade full backup
  and restore compatible data along with the prior image: switching NixOS
  generations alone does not undo a Fluxer database migration.
