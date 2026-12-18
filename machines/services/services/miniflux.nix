{
  config,
  lib,
  pkgs,
  ...
}:
let
  openIngress = config.basn.miniflux.openIngress;
  host = "rss.basn.se";
  listenAddress = "127.0.0.1:18082";
  baseUrl = "https://${host}";
in
{
  options.basn.miniflux.openIngress = lib.mkEnableOption "Miniflux HTTP after verifying its Authentik admission policy";

  config = {
    services.miniflux = {
      enable = true;
      config = {
        BASE_URL = baseUrl;
        LISTEN_ADDR = listenAddress;
        POLLING_FREQUENCY = 5;
        POLLING_SCHEDULER = "entry_frequency";
        SCHEDULER_ENTRY_FREQUENCY_MIN_INTERVAL = 5;
        SCHEDULER_ENTRY_FREQUENCY_MAX_INTERVAL = 360;
        SCHEDULER_ENTRY_FREQUENCY_FACTOR = 2;
        CREATE_ADMIN = false;
        DISABLE_HTTP_SERVICE = if openIngress then 0 else 1;
        DISABLE_LOCAL_AUTH = 1;
        AUTH_PROXY_HEADER = "";
        AUTH_PROXY_USER_CREATION = 0;
        WEBAUTHN = 0;
        DISABLE_API = 1;
        MEDIA_PROXY_MODE = "none";
        FETCHER_ALLOW_PRIVATE_NETWORKS = 0;
        FETCHER_ALLOW_PRIVATE_FEED_PROXY = 0;
        INTEGRATION_ALLOW_PRIVATE_NETWORKS = 0;
        OAUTH2_PROVIDER = "oidc";
        OAUTH2_OIDC_PROVIDER_NAME = "Authentik";
        OAUTH2_OIDC_DISCOVERY_ENDPOINT = "https://auth.basn.se/application/o/miniflux/";
        OAUTH2_CLIENT_ID = "miniflux";
        OAUTH2_CLIENT_SECRET_FILE = "%d/oidc-client-secret";
        OAUTH2_REDIRECT_URL = "${baseUrl}/oauth2/oidc/callback";
        OAUTH2_USER_CREATION = 0;
        OAUTH2_GROUP_CLAIM = "";
        OAUTH2_ADMIN_GROUP = "";
      };
    };

    systemd.services.miniflux.serviceConfig.LoadCredential =
      "oidc-client-secret:${config.sops.secrets.miniflux-oidc-client-secret.path}";

    # The Miniflux module creates and owns its named database through peer auth.
    # Keep this native cluster separate from Authentik and the old PostgreSQL 14 data.
    services.postgresql = {
      package = pkgs.postgresql_18;
      enableTCPIP = false;
      settings.listen_addresses = lib.mkForce "";
      authentication = lib.mkForce ''
        local all      postgres peer
        local miniflux miniflux peer
        local all      all      reject
      '';
    };

    services.blocky.settings.customDNS.mapping.${host} = "10.1.1.8";

    services.nginx.virtualHosts.${host} = {
      enableACME = true;
      forceSSL = true;
      # The callback URL carries an authorization code.
      extraConfig = "access_log off;";
      locations =
        if openIngress then
          {
            # DISABLE_API covers only the REST API. Deny the other client APIs,
            # public shares and share creation separately at the edge.
            "~ ^/(?:accounts/ClientLogin|entry/share|fever|proxy|reader/api|share|v1)(?:/|$)".return = 404;
            "/" = {
              proxyPass = "http://${listenAddress}/";
              recommendedProxySettings = false;
              extraConfig = ''
                proxy_set_header Host ${host};
                proxy_set_header X-Forwarded-Host ${host};
                proxy_set_header X-Forwarded-Proto https;
                proxy_set_header X-Real-IP $remote_addr;
                proxy_set_header X-Forwarded-For $remote_addr;
                proxy_set_header Forwarded "";
                proxy_set_header Authorization "";
              '';
            };
          }
        else
          {
            "/".return = 503;
          };
    };

    systemd.timers.miniflux-postgres-backup = {
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnCalendar = "daily";
        Persistent = true;
      };
    };

    systemd.services.miniflux-postgres-backup = {
      description = "Back up the Miniflux PostgreSQL database";
      requires = [ "postgresql.target" ];
      after = [
        "postgresql.target"
        "miniflux.service"
      ];
      path = [
        config.services.postgresql.package
        pkgs.coreutils
        pkgs.findutils
      ];
      serviceConfig = {
        Type = "oneshot";
        User = "postgres";
        Group = "postgres";
        StateDirectory = "miniflux-backups";
        StateDirectoryMode = "0700";
        UMask = "0077";
        NoNewPrivileges = true;
        PrivateTmp = true;
        ProtectHome = true;
        ProtectSystem = "strict";
        RestrictAddressFamilies = [ "AF_UNIX" ];
      };
      script = ''
        set -euo pipefail

        cd "$STATE_DIRECTORY"
        dump="miniflux-$(date -u +%Y%m%dT%H%M%SZ).dump"
        tmp=$(mktemp .miniflux-XXXXXX)
        trap 'rm -f -- "$tmp"' EXIT

        pg_dump --host=/run/postgresql --username=postgres --dbname=miniflux \
          --format=custom --file="$tmp"
        pg_restore --list "$tmp" >/dev/null
        mv -T -- "$tmp" "$dump"
        find . -maxdepth 1 -type f -name 'miniflux-*.dump' -mtime +13 -delete
      '';
    };
  };
}
