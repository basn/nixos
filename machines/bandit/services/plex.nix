{ pkgs, ... }:

{
  services.plex =
    let
      plexPass = pkgs.plex.override {
        # Remove this override once nixpkgs provides Plex 1.43.6.11212 or newer.
        plexRaw = pkgs.plexRaw.overrideAttrs (old: rec {
          version = "1.43.6.11212-fa660d0cd";
          src = pkgs.fetchurl {
            url = "https://downloads.plex.tv/plex-media-server-new/${version}/debian/plexmediaserver_${version}_amd64.deb";
            sha256 = "0rfvw4gk6k78s5q6l0r8vyyd2mhccwk0y4a6gfml3lzrsdjwdz5z";
          };
        });
      };
    in
    {
      enable = true;
      openFirewall = true;
      user = "plex"; # optional, your setup
      group = "plex"; # optional
      package = plexPass;
    };
  users.users.plex.extraGroups = [ "video" ];
}
