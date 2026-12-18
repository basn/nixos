{ config, ... }:
let
  authentikSecrets = config.sops.secrets.authentik.path;
  authentikImage = "ghcr.io/goauthentik/server:2026.11.1@sha256:14657b22a2a406c7f33bf4884c6bef5ae69ac328fd9e8df183adccd9b28f1c9d";
  authentikBaseUrl = "https://auth.basn.se";
in
{
  sops.templates.authentik-pinepods-env = {
    content = ''
      PINEPODS_OIDC_CLIENT_SECRET=${config.sops.placeholder.pinepods-oidc-client-secret}
    '';
    mode = "0400";
  };
  sops.templates.authentik-silo-env = {
    content = ''
      SILO_OIDC_CLIENT_SECRET=${config.sops.placeholder.silo-oidc-client-secret}
    '';
    mode = "0400";
  };
  sops.templates.authentik-miniflux-env = {
    content = ''
      MINIFLUX_OIDC_CLIENT_SECRET=${config.sops.placeholder.miniflux-oidc-client-secret}
    '';
    mode = "0400";
  };

  # Use the upstream images so flake updates do not build Authentik's Node/V8
  # web assets locally.  The native PostgreSQL 14 data remains untouched as a
  # rollback source; the restore unit imports its pre-cutover dump once.
  systemd.tmpfiles.rules = [
    "d /docker/authentik 0750 root root - -"
    "d /docker/authentik/backups 0700 root root - -"
    # PostgreSQL's container user is UID 999. Keep the bind-mount root
    # accessible to it across activation, rather than resetting it to root.
    "d /docker/authentik/postgres 0700 999 root - -"
    "d /docker/authentik/redis 0700 root root - -"
    "d /docker/authentik/media 0750 root root - -"
  ];

  systemd.services.authentik-network = {
    description = "Authentik Podman network";
    wantedBy = [ "multi-user.target" ];
    before = [
      "podman-authentik-postgres.service"
      "podman-authentik-redis.service"
      "podman-authentik-server.service"
      "podman-authentik-worker.service"
    ];
    path = [ config.virtualisation.podman.package ];
    serviceConfig.Type = "oneshot";
    script = "podman network create --ignore authentik";
  };

  virtualisation.oci-containers = {
    backend = "podman";
    containers = {
      authentik-postgres = {
        image = "docker.io/library/postgres:17.12@sha256:2c8b5bd9fc09bfde001dd6a6f7cd19294a20be098d555b64c945a1de8a233a49";
        networks = [ "authentik" ];
        environment = {
          POSTGRES_DB = "authentik";
          POSTGRES_USER = "authentik";
        };
        environmentFiles = [ authentikSecrets ];
        volumes = [ "/docker/authentik/postgres:/var/lib/postgresql/data:U" ];
      };

      authentik-redis = {
        image = "docker.io/library/redis:7.4.12-alpine@sha256:7f7d30b7fdd09467bac58198a1f166dd69789d348d4fe859cccb20e0cf287fbe";
        networks = [ "authentik" ];
        cmd = [
          "redis-server"
          "--appendonly"
          "yes"
          "--save"
          "60"
          "1"
        ];
        volumes = [ "/docker/authentik/redis:/data:U" ];
      };

      authentik-server = {
        image = authentikImage;
        cmd = [ "server" ];
        networks = [ "authentik" ];
        dependsOn = [
          "authentik-postgres"
          "authentik-redis"
        ];
        ports = [
          "127.0.0.1:9000:9000"
          "127.0.0.1:9443:9443"
        ];
        environment = {
          AUTHENTIK_AVATARS = "initials";
          AUTHENTIK_DISABLE_STARTUP_ANALYTICS = "true";
          AUTHENTIK_EMAIL__FROM = "authentik@basn.se";
          AUTHENTIK_EMAIL__HOST = "virtmx.lan2k.org";
          AUTHENTIK_EMAIL__PORT = "587";
          AUTHENTIK_EMAIL__USERNAME = "authentik@basn.se";
          AUTHENTIK_EMAIL__USE_SSL = "false";
          AUTHENTIK_EMAIL__USE_TLS = "true";
          AUTHENTIK_LISTEN__HTTP = "0.0.0.0:9000";
          AUTHENTIK_LISTEN__HTTPS = "0.0.0.0:9443";
          AUTHENTIK_POSTGRESQL__HOST = "authentik-postgres";
          AUTHENTIK_POSTGRESQL__NAME = "authentik";
          AUTHENTIK_POSTGRESQL__PASSWORD = "env://POSTGRES_PASSWORD";
          AUTHENTIK_POSTGRESQL__USER = "authentik";
          AUTHENTIK_REDIS__HOST = "authentik-redis";
          AUTHENTIK_WEB__BASE_URL = authentikBaseUrl;
        };
        environmentFiles = [ authentikSecrets ];
        volumes = [ "/docker/authentik/media:/media:U" ];
      };

      authentik-worker = {
        image = authentikImage;
        cmd = [ "worker" ];
        networks = [ "authentik" ];
        dependsOn = [
          "authentik-postgres"
          "authentik-redis"
        ];
        environment = {
          AUTHENTIK_AVATARS = "initials";
          AUTHENTIK_DISABLE_STARTUP_ANALYTICS = "true";
          AUTHENTIK_EMAIL__FROM = "authentik@basn.se";
          AUTHENTIK_EMAIL__HOST = "virtmx.lan2k.org";
          AUTHENTIK_EMAIL__PORT = "587";
          AUTHENTIK_EMAIL__USERNAME = "authentik@basn.se";
          AUTHENTIK_EMAIL__USE_SSL = "false";
          AUTHENTIK_EMAIL__USE_TLS = "true";
          AUTHENTIK_POSTGRESQL__HOST = "authentik-postgres";
          AUTHENTIK_POSTGRESQL__NAME = "authentik";
          AUTHENTIK_POSTGRESQL__PASSWORD = "env://POSTGRES_PASSWORD";
          AUTHENTIK_POSTGRESQL__USER = "authentik";
          AUTHENTIK_REDIS__HOST = "authentik-redis";
          AUTHENTIK_WEB__BASE_URL = authentikBaseUrl;
        };
        environmentFiles = [
          authentikSecrets
          config.sops.templates.authentik-pinepods-env.path
          config.sops.templates.authentik-silo-env.path
          config.sops.templates.authentik-miniflux-env.path
        ];
        volumes = [
          "/docker/authentik/media:/media:U"
          "${./authentik-blueprints/pinepods.yaml}:/blueprints/pinepods.yaml:ro"
          "${./authentik-blueprints/silo.yaml}:/blueprints/silo.yaml:ro"
          "${./authentik-blueprints/miniflux.yaml}:/blueprints/miniflux.yaml:ro"
        ];
      };
    };
  };

  systemd.services.podman-authentik-postgres = {
    requires = [ "authentik-network.service" ];
    after = [ "authentik-network.service" ];
  };
  systemd.services.podman-authentik-redis = {
    requires = [ "authentik-network.service" ];
    after = [ "authentik-network.service" ];
  };
  systemd.services.podman-authentik-server = {
    requires = [ "authentik-network.service" ];
    after = [ "authentik-network.service" ];
  };
  systemd.services.podman-authentik-worker = {
    requires = [ "authentik-network.service" ];
    after = [ "authentik-network.service" ];
  };
}
