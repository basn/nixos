{
  pkgs,
  unstablePkgs,
  ...
}:
{
  imports = [
    ./browsers.nix
    ./ghostty.nix
    ./fastfetch.nix
    ./mangohud.nix
    ./umbriel.nix
    ./noctalia.nix
    ./git.nix
    ./tooling.nix
  ];
  hjem = {
    users = {
      basn = {
        enable = true;
        directory = "/home/basn";
        packages = with pkgs; [
          spotify
          discord
          unstablePkgs.equibop
          unstablePkgs.signal-desktop
          orca-slicer
          virt-manager
          libvirt
        ];
        clobberFiles = true;
      };
    };
  };
}
