{
  config,
  lib,
  pkgs,
  ...
}:
{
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
      "cygate2.basn.se" = {
        enableACME = true;
        forceSSL = true;
        locations."/" = {
          proxyPass = "http://127.0.0.1:9090";
        };
      };
      "fluxer.basn.se" = lib.mkIf config.services.cygate2Fluxer.enable {
        enableACME = true;
        forceSSL = true;
        locations."/" = {
          proxyPass = "http://127.0.0.1:18080";
          proxyWebsockets = true;
          recommendedProxySettings = false;
          extraConfig = ''
            client_max_body_size 512m;
            proxy_set_header Host $host;
            proxy_set_header X-Real-IP $remote_addr;
            proxy_set_header X-Forwarded-For $remote_addr;
            proxy_set_header X-Forwarded-Host $host;
            proxy_set_header X-Forwarded-Proto $scheme;
            proxy_set_header X-Forwarded-Port $server_port;
            proxy_read_timeout 3600s;
            proxy_send_timeout 3600s;
            proxy_request_buffering off;
            proxy_buffering off;
          '';
        };
      };
    };
  };
}
