{ pkgs, ... }:
let
  authentikConfig = {
    extraConfig = ''
      proxy_buffers 8 16k;
      proxy_buffer_size 32k;
      location /outpost.goauthentik.io {
        proxy_pass              http://localhost:9000/outpost.goauthentik.io;
        proxy_intercept_errors  on;
        proxy_set_header        Host $host;
        proxy_set_header        X-Original-URL $scheme://$http_host$request_uri;
        proxy_set_header        X-Forwarded-Host $http_host;
        proxy_set_header        X-Forwarded-Uri $request_uri;
        proxy_set_header        X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header        X-Forwarded-Proto $scheme;
        add_header              Set-Cookie $auth_cookie always;
        auth_request_set        $auth_cookie $upstream_http_set_cookie;
        proxy_pass_request_body off;
        proxy_set_header        Content-Length "";
        error_page              400 = @goauthentik_proxy_restart;
      }
      location @goauthentik_proxy_signin {
        internal;
        add_header Set-Cookie $auth_cookie always;
        return 302 /outpost.goauthentik.io/start?rd=$scheme://$http_host$request_uri;
      }
      location @goauthentik_proxy_restart {
        internal;
        add_header Set-Cookie $auth_cookie always;
        return 302 /outpost.goauthentik.io/start?rd=$scheme://$http_host/;
      }
    '';
  };
  authentikAuth = {
    extraConfig = ''
      satisfy any;
      allow 10.0.0.0/8;
      allow 172.16.0.0/12;
      allow 192.168.0.0/16;
      allow 127.0.0.1/32;
      deny all;
      auth_request /outpost.goauthentik.io/auth/nginx;
      error_page 401 = @goauthentik_proxy_signin;
      auth_request_set $auth_cookie $upstream_http_set_cookie;
      add_header Set-Cookie $auth_cookie always;
      auth_request_set $authentik_username $upstream_http_x_authentik_username;
      auth_request_set $authentik_groups $upstream_http_x_authentik_groups;
      auth_request_set $authentik_entitlements $upstream_http_x_authentik_entitlements;
      auth_request_set $authentik_email $upstream_http_x_authentik_email;
      auth_request_set $authentik_name $upstream_http_x_authentik_name;
      auth_request_set $authentik_uid $upstream_http_x_authentik_uid;
      proxy_set_header X-authentik-username $authentik_username;
      proxy_set_header X-authentik-groups $authentik_groups;
      proxy_set_header X-authentik-entitlements $authentik_entitlements;
      proxy_set_header X-authentik-email $authentik_email;
      proxy_set_header X-authentik-name $authentik_name;
      proxy_set_header X-authentik-uid $authentik_uid;
      proxy_set_header X-Forwarded-Proto https;
      auth_request_set $authentik_auth $upstream_http_authorization;
      proxy_set_header Authorization $authentik_auth;
    '';
  };
  authentikAuthStrict = {
    extraConfig = ''
      auth_request /outpost.goauthentik.io/auth/nginx;
      error_page 401 = @goauthentik_proxy_signin;
      auth_request_set $auth_cookie $upstream_http_set_cookie;
      add_header Set-Cookie $auth_cookie always;
      auth_request_set $authentik_username $upstream_http_x_authentik_username;
      auth_request_set $authentik_groups $upstream_http_x_authentik_groups;
      auth_request_set $authentik_entitlements $upstream_http_x_authentik_entitlements;
      auth_request_set $authentik_email $upstream_http_x_authentik_email;
      auth_request_set $authentik_name $upstream_http_x_authentik_name;
      auth_request_set $authentik_uid $upstream_http_x_authentik_uid;
      proxy_set_header X-authentik-username $authentik_username;
      proxy_set_header X-authentik-groups $authentik_groups;
      proxy_set_header X-authentik-entitlements $authentik_entitlements;
      proxy_set_header X-authentik-email $authentik_email;
      proxy_set_header X-authentik-name $authentik_name;
      proxy_set_header X-authentik-uid $authentik_uid;
      proxy_set_header X-Forwarded-Proto https;
      auth_request_set $authentik_auth $upstream_http_authorization;
      proxy_set_header Authorization $authentik_auth;
    '';
  };
  authentikAuthStrictPreserveAuthorization = {
    extraConfig = ''
      auth_request /outpost.goauthentik.io/auth/nginx;
      error_page 401 = @goauthentik_proxy_signin;
      auth_request_set $auth_cookie $upstream_http_set_cookie;
      add_header Set-Cookie $auth_cookie always;
      auth_request_set $authentik_username $upstream_http_x_authentik_username;
      auth_request_set $authentik_groups $upstream_http_x_authentik_groups;
      auth_request_set $authentik_entitlements $upstream_http_x_authentik_entitlements;
      auth_request_set $authentik_email $upstream_http_x_authentik_email;
      auth_request_set $authentik_name $upstream_http_x_authentik_name;
      auth_request_set $authentik_uid $upstream_http_x_authentik_uid;
      proxy_set_header X-authentik-username $authentik_username;
      proxy_set_header X-authentik-groups $authentik_groups;
      proxy_set_header X-authentik-entitlements $authentik_entitlements;
      proxy_set_header X-authentik-email $authentik_email;
      proxy_set_header X-authentik-name $authentik_name;
      proxy_set_header X-authentik-uid $authentik_uid;
      proxy_set_header X-Forwarded-Proto https;
      proxy_set_header Authorization $http_authorization;
    '';
  };
in
{
  environment.systemPackages = with pkgs; [ nginx ];
  security.acme = {
    acceptTerms = true;
    defaults = {
      email = "basn@lan2k.org";
    };
  };
  services.nginx = {
    enable = true;
    recommendedOptimisation = true;
    recommendedGzipSettings = true;
    recommendedProxySettings = true;
    clientMaxBodySize = "5G";
    appendHttpConfig = ''
      # Add HSTS header with preloading to HTTPS requests.
      # Adding this header to HTTP requests is discouraged
      #map $scheme $hsts_header {
      #   https   "max-age=31536000; includeSubdomains; preload";
      #}  
      #add_header Strict-Transport-Security $hsts_header;

      # Enable CSP for your services.
      #add_header Content-Security-Policy "script-src 'self'; object-src 'none'; base-uri 'none';" always;

      # Minimize information leaked to other domains
      #add_header 'Referrer-Policy' 'origin-when-cross-origin';

      # Disable embedding as a frame
      #add_header X-Frame-Options DENY;

      # Prevent injection of code in other mime types (XSS Attacks)
      #add_header X-Content-Type-Options nosniff;

      # This might create errors
      #proxy_cookie_path / "/; secure; HttpOnly; SameSite=strict";
      client_body_timeout 120s;
      client_header_timeout 120s;
      send_timeout 120s;
    '';

    virtualHosts = {
      "auth.basn.se" = {
        enableACME = true;
        forceSSL = true;
        locations."/" = {
          proxyPass = "https://localhost:9443";
          proxyWebsockets = true;
        };
        # Authentik sets CORS headers; a second origin header breaks browser OIDC login.
        extraConfig = ''
          proxy_buffer_size 16k;
          proxy_buffers 4 32k;
          proxy_busy_buffers_size 64k;
          fastcgi_buffers 16 16k;
          fastcgi_buffer_size 32k;
        '';
      };
      "rt.basn.se" = authentikConfig // {
        enableACME = true;
        forceSSL = true;
        locations."/" = authentikAuth // {
          proxyPass = "http://192.168.180.10:80";
          proxyWebsockets = true;
        };
      };
      "ac.basn.se" = {
        enableACME = true;
        forceSSL = true;
        locations."/" = {
          proxyPass = "http://10.1.1.8:8772";
          recommendedProxySettings = false;
          extraConfig =
            "proxy_http_version 1.1;"
            + "proxy_set_header Upgrade $http_upgrade;"
            + "proxy_set_header Connection $connection_upgrade;"
            + "proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;"
            + "proxy_set_header Host $host;";
        };
      };
      "bitwarden.basn.se" = {
        enableACME = true;
        forceSSL = true;
        locations."/".proxyPass = "http://10.1.1.8:8222";
      };
      "vaultwarden.basn.se" = {
        enableACME = true;
        forceSSL = true;
        locations."/".proxyPass = "http://10.1.1.8:8222";
      };
      "vikunja.basn.se" = {
        enableACME = true;
        forceSSL = true;
        extraConfig = ''
          client_max_body_size 32m;
        '';
        locations."/" = {
          proxyPass = "http://127.0.0.1:3456";
          recommendedProxySettings = true;
          proxyWebsockets = true;
        };
      };
      "hass.basn.se" = {
        enableACME = true;
        forceSSL = true;
        locations."/" = {
          proxyPass = "http://192.168.195.35:8123";
          recommendedProxySettings = false;
          extraConfig =
            "proxy_set_header Host $host;"
            +
              #"proxy_redirect http:// https://;"+
              "proxy_http_version 1.1;"
            + "proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;"
            + "proxy_set_header Upgrade $http_upgrade;"
            + "proxy_set_header Connection $connection_upgrade;";
        };
      };
      "api.hermes.basn.se" = {
        enableACME = true;
        forceSSL = true;
        locations."= /v1/models" = {
          proxyPass = "http://10.1.1.10:8642";
          extraConfig = ''
            proxy_set_header Authorization $http_authorization;
          '';
        };
        locations."= /v1/chat/completions" = {
          proxyPass = "http://10.1.1.10:8642";
          extraConfig = ''
            proxy_set_header Authorization $http_authorization;
            proxy_buffering off;
            proxy_read_timeout 3600s;
            proxy_send_timeout 3600s;
          '';
        };
        locations."/".return = "404";
      };
      "hermes.basn.se" = {
        enableACME = true;
        forceSSL = true;
        # Preserve the old dashboard's browser shell boundary. Chat uses /api/ws.
        locations."= /api/host-terminal".return = "404";
        locations."~ ^/api/relay/[^/]+/api/host-terminal/?$".return = "404";
        locations."/" = {
          proxyPass = "http://10.1.1.10:9119";
          proxyWebsockets = true;
          recommendedProxySettings = false;
          extraConfig = ''
            proxy_set_header Host $host;
            proxy_set_header X-Forwarded-Host $host;
            proxy_set_header X-Forwarded-Proto $scheme;
            proxy_set_header X-Forwarded-For $remote_addr;
            proxy_set_header X-Forwarded-Prefix "";
            proxy_buffering off;
            proxy_read_timeout 3600s;
            proxy_send_timeout 3600s;
          '';
        };
      };
      "prowlarr.basn.se" = authentikConfig // {
        enableACME = true;
        forceSSL = true;
        locations."/" = authentikAuth // {
          proxyPass = "http://192.168.180.10:9696";
        };
      };
      "sonarr.basn.se" = authentikConfig // {
        enableACME = true;
        forceSSL = true;
        locations."/" = authentikAuthStrictPreserveAuthorization // {
          proxyPass = "http://192.168.180.10:8989";
          proxyWebsockets = true;
        };
      };
      "muxarr.basn.se" = authentikConfig // {
        enableACME = true;
        forceSSL = true;
        locations."/" = authentikAuthStrict // {
          proxyPass = "http://192.168.180.10:80";
          proxyWebsockets = true;
        };
      };
      "radarr.basn.se" = authentikConfig // {
        enableACME = true;
        forceSSL = true;
        locations."/" = authentikAuthStrictPreserveAuthorization // {
          proxyPass = "http://192.168.180.10:7878";
          proxyWebsockets = true;
        };
      };
      "valetudo.basn.se" = authentikConfig // {
        enableACME = true;
        forceSSL = true;
        locations."/" = authentikAuth // {
          proxyPass = "http://10.0.1.11";
        };
      };
      "grafana.basn.se" = authentikConfig // {
        enableACME = true;
        forceSSL = true;
        locations."/" = authentikAuthStrict // {
          proxyPass = "http://127.0.0.1:3000";
          recommendedProxySettings = false;
          proxyWebsockets = true;
        };
      };
      # Retired hostname: reject HTTPS and return Gone on HTTP without falling
      # through to another virtual host while DNS still points here.
      "freshrss.basn.se" = {
        rejectSSL = true;
        locations."/".return = 410;
      };
      "search.basn.se" = authentikConfig // {
        enableACME = true;
        forceSSL = true;
        locations."/" = authentikAuth;
      };
      "tube.basn.se" = authentikConfig // {
        enableACME = true;
        forceSSL = true;
        locations."/" = authentikAuthStrictPreserveAuthorization // {
          proxyPass = "http://192.168.180.10:80";
          proxyWebsockets = true;
        };
      };
      "dayz.basn.se" = authentikConfig // {
        enableACME = true;
        forceSSL = true;
        locations."/" = authentikAuthStrict // {
          proxyPass = "http://127.0.0.1:18110";
        };
      };
      "uptime.basn.se" = {
        enableACME = true;
        forceSSL = true;
        locations."/" = {
          proxyPass = "http://127.0.0.1:9090";
          recommendedProxySettings = true;
          proxyWebsockets = true;
        };
      };
      "attic.basn.se" = {
        enableACME = true;
        forceSSL = true;
        locations."/" = {
          proxyPass = "http://192.168.180.10:8081";
          recommendedProxySettings = true;
          extraConfig = ''
            proxy_read_timeout 3600s;
            proxy_send_timeout 3600s;
            proxy_request_buffering off;
          '';
        };
      };
      "network.basn.se" = authentikConfig // {
        enableACME = true;
        forceSSL = true;
        locations."/" = authentikAuth // {
          proxyPass = "http://127.0.0.1:8042";
          recommendedProxySettings = true;
          proxyWebsockets = true;
        };
      };
      "jellyfin.basn.se" = {
        enableACME = true;
        forceSSL = true;
        locations."/" = {
          proxyPass = "http://192.168.180.10:8096";
          recommendedProxySettings = false;
          extraConfig =
            "proxy_set_header Host $host;"
            + "proxy_set_header X-Real-IP $remote_addr;"
            + "proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;"
            + "proxy_set_header X-Forwarded-Protocol $scheme;"
            + "proxy_set_header X-Forwarded-Host $http_host;"
            + "proxy_buffering off;";
        };
        locations."/socket" = {
          proxyPass = "http://192.168.180.10:8096";
          recommendedProxySettings = false;
          extraConfig =
            "proxy_http_version 1.1;"
            + "proxy_set_header Upgrade $http_upgrade;"
            + "proxy_set_header Connection 'upgrade';"
            + "proxy_set_header Host $host;"
            + "proxy_set_header X-Real-IP $remote_addr;"
            + "proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;"
            + "proxy_set_header X-Forwarded-Protocol $scheme;"
            + "proxy_set_header X-Forwarded-Host $http_host;";
        };
      };
      "silo.basn.se" = {
        enableACME = true;
        forceSSL = true;
        extraConfig = "access_log off;";
        locations."/" = {
          proxyPass = "http://192.168.180.10:80";
          proxyWebsockets = true;
          recommendedProxySettings = false;
          extraConfig = ''
            proxy_set_header Host silo.basn.se;
            proxy_set_header X-Forwarded-Host silo.basn.se;
            proxy_set_header X-Forwarded-Proto https;
            proxy_set_header X-Real-IP $remote_addr;
            proxy_set_header X-Forwarded-For $remote_addr;
            proxy_set_header Forwarded "";
            proxy_set_header Authorization $http_authorization;
            proxy_set_header Range $http_range;
            proxy_set_header If-Range $http_if_range;
            proxy_buffering off;
            proxy_read_timeout 3600s;
            proxy_send_timeout 3600s;
          '';
        };
      };
      "immich.basn.se" = {
        enableACME = true;
        forceSSL = true;
        locations."/" = {
          proxyPass = "http://192.168.180.10:2283";
          recommendedProxySettings = true;
          proxyWebsockets = true;
        };
      };
      "pods.basn.se" = {
        enableACME = true;
        forceSSL = true;
        locations."/" = {
          proxyPass = "http://192.168.180.10:80";
          proxyWebsockets = true;
          recommendedProxySettings = true;
        };
      };
    };
  };
}
