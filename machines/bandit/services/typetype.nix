{
  config,
  lib,
  pkgs,
  ...
}:
let
  typetypeSecrets = config.sops.secrets.typetype.path;
  typetypeStorageGuard = pkgs.writeShellScript "typetype-storage-guard" (
    builtins.readFile ./typetype-storage-guard.sh
  );
  typetypeDownloaderEnv = "/run/typetype-downloader/s3.env";
  # Generate aliases until sops-nix supports selecting dotenv keys.
  typetypeDownloaderEnvScript = pkgs.writeShellScript "typetype-downloader-env" ''
    set -eu
    for key in DOWNLOADER_S3_ACCESS_KEY DOWNLOADER_S3_SECRET_KEY; do
      [ "$(grep -c "^$key=" "$1")" = 1 ]
    done
    umask 077
    sed -n 's/^DOWNLOADER_S3_ACCESS_KEY=/S3_ACCESS_KEY=/p; s/^DOWNLOADER_S3_SECRET_KEY=/S3_SECRET_KEY=/p' "$1" > "$2"
  '';
  typetypeNginx = pkgs.writeText "typetype-nginx.conf" ''
    map $http_upgrade $connection_upgrade {
      default upgrade;
      ''' close;
    }

    resolver 10.91.0.1 valid=10s ipv6=off;

    upstream typetype_server_backend {
      zone typetype_server_backend 64k;
      server typetype-server:8080 resolve;
    }
    upstream typetype_token_backend {
      zone typetype_token_backend 64k;
      server typetype-token:8081 resolve;
    }
    upstream typetype_downloader_backend {
      zone typetype_downloader_backend 64k;
      server typetype-downloader:18093 resolve;
    }

    server {
      listen 80;
      root /usr/share/nginx/html;
      index index.html;
      client_max_body_size 2g;

      gzip on;
      gzip_types text/plain text/css application/javascript application/json image/svg+xml;

      location = /api/version {
        alias /usr/share/nginx/html/version.json;
        default_type application/json;
        add_header Cache-Control "no-cache";
      }
      location = /api/version/web {
        alias /usr/share/nginx/html/version-web.json;
        default_type application/json;
        add_header Cache-Control "no-cache";
      }
      location = /api/version/server {
        proxy_pass http://typetype_server_backend/version;
        add_header Cache-Control "no-cache";
      }
      location = /api/version/token {
        proxy_pass http://typetype_token_backend/version;
        add_header Cache-Control "no-cache";
      }
      location = /api/version/downloader {
        proxy_pass http://typetype_downloader_backend/version;
        add_header Cache-Control "no-cache";
      }
      location ^~ /api/ {
        proxy_pass http://typetype_server_backend/;
        proxy_http_version 1.1;
        proxy_set_header Upgrade $http_upgrade;
        proxy_set_header Connection $connection_upgrade;
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_read_timeout 300;
        proxy_send_timeout 300;
        proxy_buffering off;
      }
      location ^~ /sabr/ {
        proxy_pass http://typetype_server_backend/sabr/;
        proxy_http_version 1.1;
        proxy_set_header Upgrade $http_upgrade;
        proxy_set_header Connection $connection_upgrade;
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_read_timeout 300;
        proxy_send_timeout 300;
        proxy_buffering off;
      }
      location ^~ /streams/ {
        proxy_pass http://typetype_server_backend/streams/;
        proxy_http_version 1.1;
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_read_timeout 300;
        proxy_send_timeout 300;
        proxy_buffering off;
      }
      location = /proxy {
        proxy_pass http://typetype_server_backend/proxy;
        proxy_http_version 1.1;
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_read_timeout 300;
        proxy_send_timeout 300;
        proxy_buffering off;
      }
      location ^~ /proxy/ {
        proxy_pass http://typetype_server_backend/proxy/;
        proxy_http_version 1.1;
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_read_timeout 300;
        proxy_send_timeout 300;
        proxy_buffering off;
      }
      location / {
        try_files $uri $uri/ /index.html;
      }
      location ~* \.(js|css|png|jpg|jpeg|gif|ico|svg|woff|woff2)$ {
        expires 1y;
        add_header Cache-Control "public, immutable";
      }
    }
  '';
  garageConfig = pkgs.writeText "typetype-garage.toml" ''
    metadata_dir = "/var/lib/garage/meta"
    data_dir = "/var/lib/garage/data"
    db_engine = "sqlite"
    replication_factor = 1
    rpc_bind_addr = "[::]:3901"
    rpc_public_addr = "127.0.0.1:3901"

    [s3_api]
    s3_region = "garage"
    api_bind_addr = "[::]:3900"
  '';
in
{
  system.build.typetypeDownloaderEnvTest = pkgs.runCommand "typetype-downloader-env-test" { } ''
    printf 'OTHER=ignored\nDOWNLOADER_S3_ACCESS_KEY=test-access\nDOWNLOADER_S3_SECRET_KEY=test-secret\n' > input
    ${typetypeDownloaderEnvScript} input result
    printf 'S3_ACCESS_KEY=test-access\nS3_SECRET_KEY=test-secret\n' > expected
    cmp expected result
    test "$(stat -c %a result)" = 600
    printf 'DOWNLOADER_S3_ACCESS_KEY=duplicate\n' >> input
    if ${typetypeDownloaderEnvScript} input result; then exit 1; fi
    printf 'DOWNLOADER_S3_ACCESS_KEY=missing-secret\n' > input
    if ${typetypeDownloaderEnvScript} input result; then exit 1; fi
    touch "$out"
  '';

  system.build.typetypeStorageGuardTest = pkgs.runCommand "typetype-storage-guard-test" { } ''
    ${pkgs.bash}/bin/bash ${./typetype-storage-guard-test.sh} ${./typetype-storage-guard.sh}
    touch "$out"
  '';

  system.build.typetypeGarageVerifyTest = pkgs.runCommand "typetype-garage-verify-test" { } ''
    ${pkgs.bash}/bin/bash ${./typetype-garage-verify-test.sh} ${./typetype-garage-verify.sh}
    touch "$out"
  '';

  systemd.services.typetype-storage = {
    description = "Verify the TypeType dataset mount";
    unitConfig.RequiresMountsFor = [ "/data/typetype" ];
    serviceConfig.Type = "oneshot";
    path = [ pkgs.util-linux ];
    script = "exec ${typetypeStorageGuard}";
  };

  systemd.services.typetype-network = {
    description = "TypeType Podman network";
    wantedBy = [ "multi-user.target" ];
    before = [
      "podman-typetype.service"
      "podman-typetype-server.service"
      "podman-typetype-token.service"
      "podman-typetype-downloader.service"
      "podman-typetype-postgres.service"
      "podman-typetype-dragonfly.service"
      "podman-typetype-garage.service"
    ];
    serviceConfig.Type = "oneshot";
    path = [ config.virtualisation.podman.package ];
    script = "podman network create --ignore --subnet 10.91.0.0/24 --gateway 10.91.0.1 typetype";
  };

  systemd.services.typetype-postgres-init = {
    description = "Verify the existing TypeType PostgreSQL databases";
    requiredBy = [
      "podman-typetype-server.service"
      "podman-typetype-downloader.service"
    ];
    requires = [ "podman-typetype-postgres.service" ];
    after = [ "podman-typetype-postgres.service" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      TimeoutStartSec = "90s";
    };
    path = [
      config.virtualisation.podman.package
      pkgs.coreutils
    ];
    script = ''
      # Use TCP so the probe cannot pass against the image's temporary init server.
      postgres_check() {
        timeout --kill-after=1s 2s podman exec typetype-postgres sh -ec '
          export PGPASSWORD="$POSTGRES_PASSWORD"
          exec psql -X -w -h 127.0.0.1 -U "$POSTGRES_USER" -d "$1" -v ON_ERROR_STOP=1 -Atc "$2"
        ' sh "$1" "$2" 2>/dev/null
      }

      for attempt in {1..20}; do
        if postgres_check typetype 'SELECT 1' > /dev/null; then
          break
        fi
        if [ "$attempt" -eq 20 ]; then
          echo 'TypeType PostgreSQL did not accept connections to typetype' >&2
          exit 1
        fi
        sleep 1
      done

      if ! users=$(postgres_check typetype "SELECT to_regclass('public.users') IS NOT NULL") ||
        ! jobs=$(postgres_check typetype_downloader "SELECT to_regclass('public.downloader_jobs') IS NOT NULL") ||
        [ "$users" != t ] || [ "$jobs" != t ]; then
        echo 'TypeType PostgreSQL schema is incomplete; verify both restored databases before starting' >&2
        exit 1
      fi
    '';
  };

  systemd.services.typetype-garage-init = {
    description = "Verify TypeType download storage";
    requiredBy = [ "podman-typetype-downloader.service" ];
    requires = [ "podman-typetype-garage.service" ];
    after = [ "podman-typetype-garage.service" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      TimeoutStartSec = "90s";
    };
    path = [
      config.virtualisation.podman.package
      pkgs.coreutils
    ];
    script = ''
      exec ${pkgs.bash}/bin/bash ${./typetype-garage-verify.sh} ${typetypeSecrets}
    '';
  };

  virtualisation.oci-containers = {
    backend = "podman";
    containers = {
      typetype = {
        image = "ghcr.io/typetype-video/typetype:1.24.1@sha256:6e68f0482a7b26126c527f7be7a6860ab73c3d7e663fe342c0e7cfcdb5ceefc0";
        networks = [ "typetype" ];
        ports = [ "127.0.0.1:18082:80" ];
        volumes = [ "${typetypeNginx}:/etc/nginx/templates/default.conf.template:ro" ];
        dependsOn = [ "typetype-server" ];
      };

      typetype-server = {
        image = "ghcr.io/typetype-video/typetype-server-go:1.24.1@sha256:9263b8d99c5610f925c8c2c4d674aa4619e708a1aeb230e55be061552e7739c7";
        networks = [ "typetype" ];
        podman.sdnotify = "healthy";
        extraOptions = [
          ''--health-cmd=["/ko-app/typetype-server","health"]''
          "--health-interval=5s"
          "--health-timeout=3s"
        ];
        environment = {
          ALLOWED_ORIGINS = "https://tube.basn.se";
          DATABASE_URL = "jdbc:postgresql://typetype-postgres:5432/typetype";
          DATABASE_USER = "typetype";
          DRAGONFLY_URL = "redis://typetype-dragonfly:6379";
          DOWNLOADER_SERVICE_URL = "http://typetype-downloader:18093";
          SUBTITLE_SERVICE_URL = "http://typetype-token:8081";
          YOUTUBE_REMOTE_LOGIN_ENABLED = "false";
          YOUTUBE_REMOTE_LOGIN_SERVICE_URL = "http://typetype-token:8081";
          YOUTUBE_REMOTE_LOGIN_CALLBACK_BASE_URL = "http://typetype-server:8080";
        };
        environmentFiles = [ typetypeSecrets ];
        dependsOn = [
          "typetype-postgres"
          "typetype-dragonfly"
          "typetype-token"
          "typetype-downloader"
        ];
      };

      typetype-downloader = {
        image = "ghcr.io/typetype-video/typetype-downloader:1.24.1@sha256:2be7a97f8d16481f2e16e1b8103165315f097d270bab03b685e820cfdd6548dd";
        networks = [ "typetype" ];
        environment = {
          HTTP_PORT = "18093";
          PUBLIC_BASE_URL = "/api/downloader";
          TYPETYPE_API_BASE = "http://typetype-server:8080";
          REDIS_HOST = "typetype-dragonfly";
          REDIS_PORT = "6379";
          REDIS_QUEUE_KEY = "downloader:queue";
          MAX_CONCURRENT_WORKERS = "2";
          MAX_QUEUE_SIZE = "100";
          DOWNLOAD_WORKERS = "8";
          DOWNLOAD_CHUNK_SIZE = "10485760";
          DOWNLOAD_RANGE_MODE = "query";
          MUXER = "avformat";
          STORAGE_BACKEND = "s3";
          S3_ENDPOINT = "http://typetype-garage:3900";
          S3_PUBLIC_ENDPOINT = "http://typetype-garage:3900";
          S3_REGION = "garage";
          S3_BUCKET = "typetype-downloads";
          S3_ARTIFACT_TTL_SECONDS = "7200";
        };
        environmentFiles = [
          typetypeSecrets
          typetypeDownloaderEnv
        ];
        dependsOn = [
          "typetype-dragonfly"
          "typetype-garage"
          "typetype-token"
        ];
      };

      typetype-token = {
        image = "ghcr.io/typetype-video/typetype-token:1.24.1@sha256:5f2caa09bd597bba0fa5b9ddfe3ca46c9a169c350e4e171e5f1cfbcfc88b3b1d";
        networks = [ "typetype" ];
        extraOptions = [ "--ipc=host" ];
        environment = {
          NODE_ENV = "production";
          YOUTUBE_REMOTE_LOGIN_ENABLED = "false";
          YOUTUBE_REMOTE_LOGIN_CALLBACK_ORIGIN = "http://typetype-server:8080";
        };
        environmentFiles = [ typetypeSecrets ];
      };

      typetype-postgres = {
        image = "docker.io/library/postgres:17.12@sha256:1b1eb5b6a5814539681da4115da7c68dba070af277f94e0a771b05d3b2ff4b3a";
        networks = [ "typetype" ];
        environment = {
          POSTGRES_DB = "typetype";
          POSTGRES_USER = "typetype";
        };
        environmentFiles = [ typetypeSecrets ];
        volumes = [ "/data/typetype/postgres:/var/lib/postgresql/data" ];
      };

      typetype-dragonfly = {
        image = "docker.dragonflydb.io/dragonflydb/dragonfly:v2.2.1@sha256:5fb33b152ccf54d304e1914cb6b94e0a18f06a70140762f50ed51a63de49c858";
        networks = [ "typetype" ];
        podman.sdnotify = "healthy";
        # This cache and queue are intentionally ephemeral across container replacement.
        cmd = [ "--dbfilename=" ];
        extraOptions = [
          "--ulimit=memlock=-1"
          "--image-volume=ignore"
          "--health-cmd=redis-cli ping | grep -qx PONG"
          "--health-interval=5s"
          "--health-timeout=3s"
        ];
      };

      typetype-garage = {
        image = "docker.io/dxflrs/garage:v2.6.0@sha256:4b5a318fc9fe2fbec5d3af590eeafe05d83492e6411266fa0b9e215c20264013";
        networks = [ "typetype" ];
        environmentFiles = [ typetypeSecrets ];
        volumes = [
          "${garageConfig}:/etc/garage.toml:ro"
          "/data/typetype/garage-meta:/var/lib/garage/meta"
          "/data/typetype/garage-data:/var/lib/garage/data"
        ];
      };
    };
  };

  systemd.services.podman-typetype = {
    requires = [ "typetype-network.service" ];
    after = [ "typetype-network.service" ];
  };

  systemd.services.podman-typetype-server = {
    serviceConfig.TimeoutStartSec = lib.mkForce "5min";
    requires = [
      "typetype-network.service"
      "typetype-postgres-init.service"
    ];
    after = [
      "typetype-network.service"
      "typetype-postgres-init.service"
    ];
  };

  systemd.services.podman-typetype-token = {
    requires = [ "typetype-network.service" ];
    after = [ "typetype-network.service" ];
  };

  systemd.services.podman-typetype-downloader = {
    path = [
      pkgs.gnugrep
      pkgs.gnused
    ];
    serviceConfig = {
      RuntimeDirectory = "typetype-downloader";
      RuntimeDirectoryMode = "0700";
    };
    preStart = "${typetypeDownloaderEnvScript} ${typetypeSecrets} ${typetypeDownloaderEnv}";
    requires = [
      "typetype-network.service"
      "typetype-garage-init.service"
      "typetype-postgres-init.service"
    ];
    after = [
      "typetype-network.service"
      "typetype-garage-init.service"
      "typetype-postgres-init.service"
    ];
  };

  systemd.services.podman-typetype-postgres = {
    path = [ pkgs.util-linux ];
    requires = [
      "typetype-network.service"
      "typetype-storage.service"
    ];
    after = [
      "typetype-network.service"
      "typetype-storage.service"
    ];
    bindsTo = [ "data-typetype.mount" ];
    unitConfig.RequiresMountsFor = [ "/data/typetype" ];
    preStart = "${typetypeStorageGuard} postgres";
  };

  systemd.services.podman-typetype-dragonfly = {
    serviceConfig.TimeoutStartSec = lib.mkForce "2min";
    requires = [ "typetype-network.service" ];
    after = [ "typetype-network.service" ];
  };

  systemd.services.podman-typetype-garage = {
    path = [ pkgs.util-linux ];
    requires = [
      "typetype-network.service"
      "typetype-storage.service"
    ];
    after = [
      "typetype-network.service"
      "typetype-storage.service"
    ];
    bindsTo = [ "data-typetype.mount" ];
    unitConfig.RequiresMountsFor = [ "/data/typetype" ];
    preStart = "${typetypeStorageGuard} garage";
  };
}
