{
  config,
  lib,
  pkgs,
  unstablePkgs,
  ...
}:
{
  services = {
    radarr = {
      enable = true;
      openFirewall = true;
      package = unstablePkgs.radarr;
      user = "plex";
      group = "plex";
      dataDir = "/data2/files/radarr/";
      settings.auth = {
        method = "External";
        # A legacy AuthenticationEnabled=true in config.xml otherwise forces Forms.
        enabled = false;
      };
    };
  };
}
