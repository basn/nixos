{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.services.cygate2Fluxer;
  stateMount = "/var/lib/fluxer";
  dataset = "osdisk/fluxer";
  stateDir = "${stateMount}/data";
  oidcSecret = config.sops.secrets.fluxer-oidc-client-secret.path;
in
{
  options.services.cygate2Fluxer = {
    enable = lib.mkEnableOption "the Fluxer instance on nixos-sov2";
    media.enable = lib.mkEnableOption "public Fluxer voice and video ports";
    oidc.enable = lib.mkEnableOption "Fluxer sign-in through Authentik";
  };

  config = lib.mkIf cfg.enable {
    fileSystems.${stateMount} = {
      device = dataset;
      fsType = "zfs";
      options = [ "nofail" ];
    };

    virtualisation.podman.enable = true;
    virtualisation.oci-containers = {
      backend = "podman";
      containers.fluxer = {
        # Upstream all-in-one release 2026.1231.64307 (multi-platform manifest).
        image = "ghcr.io/fluxerapp/fluxer@sha256:ba5c91778ab2f2cec16d2f12aa4859389d67e2676ee86e1fbe027e6867179562";
        extraOptions = [ "--stop-timeout=130" ];
        ports = [
          "127.0.0.1:18080:8080/tcp"
        ]
        ++ lib.optionals cfg.media.enable [
          "7881:7881/tcp"
          "7882:7882/udp"
        ];
        volumes = [
          "${stateDir}:/var/lib/fluxer"
        ]
        ++ lib.optional cfg.oidc.enable "${oidcSecret}:/run/secrets/fluxer-oidc-client-secret:ro";
        environment = {
          FLUXER_DOMAIN = "fluxer.basn.se";
          FLUXER_EDGE_MODE = "proxy";
          FLUXER_LIVEKIT_ENABLED = if cfg.media.enable then "true" else "false";
          FLUXER_BACKUP_SCHEDULE = "daily";
          FLUXER_BACKUP_HOUR = "3";
          FLUXER_BACKUP_KEEP = "3";
          FLUXER_SSO_ENFORCED = "false";
        }
        // lib.optionalAttrs cfg.oidc.enable {
          FLUXER_SSO_ENABLED = "true";
          FLUXER_SSO_ISSUER = "https://auth.basn.se/application/o/fluxer/";
          FLUXER_SSO_CLIENT_ID = "fluxer";
          FLUXER_SSO_CLIENT_SECRET_FILE = "/run/secrets/fluxer-oidc-client-secret";
          FLUXER_SSO_DISPLAY_NAME = "Authentik";
          FLUXER_SSO_AUTO_PROVISION = "false";
        };
      };
    };

    systemd.services.podman-fluxer = {
      bindsTo = [ "var-lib-fluxer.mount" ];
      after = [ "var-lib-fluxer.mount" ];
      path = [
        pkgs.coreutils
        pkgs.util-linux
      ];
      serviceConfig.TimeoutStopSec = lib.mkForce "150s";
      preStart = ''
        expected="${stateMount} ${dataset} zfs /"
        columns=TARGET,SOURCE,FSTYPE,FSROOT
        if [[ "$(findmnt -krn -M '${stateMount}' -o "$columns")" != "$expected" ]]; then
          echo 'Fluxer needs ${dataset} mounted on ${stateMount}' >&2
          exit 1
        fi

        # Only bind the manually provisioned directory on this dataset.
        if [[ ! -d '${stateDir}' || "$(realpath -e '${stateDir}')" != '${stateDir}' ||
              "$(findmnt -krn -T '${stateDir}' -o "$columns")" != "$expected" ||
              "$(stat -c '%u:%g:%a' '${stateDir}')" != '65532:65532:700' ]]; then
          echo 'Fluxer needs ${stateDir} on ${dataset} with owner 65532:65532 and mode 0700' >&2
          exit 1
        fi
      '';
    };

    sops.secrets.fluxer-oidc-client-secret = lib.mkIf cfg.oidc.enable {
      sopsFile = ../secrets/fluxer.yaml;
      format = "yaml";
      key = "oidc_client_secret";
      uid = 65532;
      gid = 65532;
      mode = "0400";
      restartUnits = [ "podman-fluxer.service" ];
    };

    networking.firewall = lib.mkIf cfg.media.enable {
      allowedTCPPorts = [ 7881 ];
      allowedUDPPorts = [ 7882 ];
    };
  };
}
