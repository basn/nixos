{
  config,
  lib,
  pkgs,
  ...
}:
let
  siloRelay = {
    proxyPass = "http://127.0.0.1:8185";
    proxyWebsockets = true;
    recommendedProxySettings = false;
    extraConfig = ''
      allow 10.1.1.8/32;
      deny all;
      proxy_set_header Host silo.basn.se;
      proxy_set_header X-Forwarded-Host silo.basn.se;
      proxy_set_header X-Forwarded-Proto https;
      proxy_set_header X-Real-IP $http_x_real_ip;
      proxy_set_header X-Forwarded-For $http_x_forwarded_for;
      proxy_set_header Forwarded "";
      proxy_set_header Authorization $http_authorization;
      proxy_set_header Range $http_range;
      proxy_set_header If-Range $http_if_range;
      proxy_buffering off;
      proxy_read_timeout 3600s;
      proxy_send_timeout 3600s;
    '';
  };
in
{
  services.nginx = {
    enable = true;
    recommendedOptimisation = true;
    recommendedGzipSettings = true;
    recommendedProxySettings = true;
    virtualHosts = {
      "tube.basn.se" = {
        locations."/" = {
          proxyPass = "http://127.0.0.1:18082";
          proxyWebsockets = true;
          recommendedProxySettings = false;
          extraConfig = ''
            allow 10.1.1.8/32;
            deny all;
            client_max_body_size 2g;
            proxy_set_header Host $host;
            proxy_set_header X-Real-IP $http_x_real_ip;
            proxy_set_header X-Forwarded-For $http_x_forwarded_for;
            proxy_set_header X-Forwarded-Proto $http_x_forwarded_proto;
            proxy_set_header X-Forwarded-Host $http_x_forwarded_host;
            proxy_set_header Authorization $http_authorization;
            proxy_read_timeout 300;
            proxy_send_timeout 300;
            proxy_buffering off;
          '';
        };
      };
      "rt.basn.se" = {
        locations."/" = {
          proxyPass = "http://192.168.15.1:8080";
          extraConfig = "allow 192.168.0.0/16;" + "allow 10.1.1.8/32;" + "allow 127.0.0.1/32;" + "deny all;";
        };
      };
      "pods.basn.se" = {
        locations."/" = {
          proxyPass = "http://127.0.0.1:8040";
          proxyWebsockets = true;
          recommendedProxySettings = false;
          extraConfig = ''
            allow 10.1.1.8/32;
            deny all;
            proxy_set_header Host $host;
            proxy_set_header X-Real-IP $http_x_real_ip;
            proxy_set_header X-Forwarded-For $http_x_forwarded_for;
            proxy_set_header X-Forwarded-Proto $http_x_forwarded_proto;
            proxy_set_header X-Forwarded-Host $http_x_forwarded_host;
          '';
        };
      };
      "silo.basn.se" = {
        extraConfig = ''
          # Access logs must not record OAuth codes or signed media URLs.
          access_log off;
          # Enforce the durable operator decision independently of the probe.
          open_file_cache off;
          if (!-f /run/silo/public-ready) { return 503; }
          if (!-f /var/lib/silo-ingress/released) { return 503; }
        '';
        locations."/" = siloRelay;
        # The pinned native API uses a separate read-only /system/setup status
        # route. The first-admin route is never reachable through the relay.
        locations."~ ^/api/v2/auth/setup/?$".return = "404";
      };
      "muxarr.basn.se" = {
        locations."/" = {
          proxyPass = "http://127.0.0.1:8183";
          proxyWebsockets = true;
          extraConfig = ''
            allow 10.1.1.8/32;
            deny all;
          '';
        };
      };
    };
  };
}
