{
  description = "Basn flake for machines.";
  inputs = {
    nixpkgs = {
      url = "https://channels.nixos.org/nixos-26.11-small/nixexprs.tar.zst";
    };
    nixpkgs-unstable = {
      url = "https://channels.nixos.org/nixos-unstable/nixexprs.tar.zst";
    };
    nixpkgs-unstable-small = {
      url = "https://channels.nixos.org/nixos-unstable-small/nixexprs.tar.zst";
    };
    sops_nix = {
      url = "github:Mic92/sops-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    vpn-confinement = {
      url = "github:Maroka-chan/VPN-Confinement";
    };
    hjem = {
      url = "github:feel-co/hjem";
      inputs.nixpkgs.follows = "nixpkgs-unstable";
    };
    luciole = {
      url = "github:noctalia-dev/luciole";
      inputs.nixpkgs.follows = "nixpkgs-unstable";
    };
    helium = {
      url = "github:amaanq/helium-flake";
      inputs.nixpkgs.follows = "nixpkgs-unstable";
    };
    dzgui = {
      url = "github:jiriks74/dzgui.flake";
      # Retain upstream's pin until its bundled a2s helper supports Python 3.14.
    };
    nvf = {
      url = "github:notashelf/nvf";
      inputs.nixpkgs.follows = "nixpkgs-unstable";
    };
    nix-cachyos-kernel = {
      url = "github:xddxdd/nix-cachyos-kernel";
      inputs.nixpkgs.follows = "nixpkgs-unstable-small";
    };
    hermes-agent = {
      url = "github:NousResearch/hermes-agent";
      inputs.nixpkgs.follows = "nixpkgs-unstable";
    };
    mcp-nixos = {
      url = "github:utensils/mcp-nixos/v3.2.2";
      inputs.nixpkgs.follows = "nixpkgs-unstable";
    };
  };
  outputs =
    inputs@{ self, ... }:
    let
      system = "x86_64-linux";
      lib = inputs.nixpkgs.lib;
      mkPkgs =
        nixpkgsInput:
        import nixpkgsInput {
          inherit system;
          config = {
            allowUnfree = true;
          };
        };
      unstablePkgs = mkPkgs inputs.nixpkgs-unstable;
      unstableSmall = mkPkgs inputs.nixpkgs-unstable-small;
      mkHost =
        {
          nixpkgsLib ? lib,
          modules,
          includeCommon ? true,
          includeNetbird ? true,
          includeMonitoring ? true,
          includeZfsRole ? false,
          includeAutoUpgradeRole ? false,
          includeSmartdRole ? false,
          extraSpecialArgs ? { },
        }:
        nixpkgsLib.nixosSystem {
          inherit system;
          modules = [
            { boot.zfs.forceImportRoot = false; }
            ./common/openssh.nix
            ./modules/zfs-compatible-kernel.nix
          ]
          ++ lib.optionals includeCommon [ ./common/common.nix ]
          ++ lib.optionals (includeCommon && includeNetbird) [ ./common/netbird.nix ]
          ++ lib.optionals (includeCommon && includeMonitoring) [ ./common/monitoring-exporters.nix ]
          ++ lib.optionals includeZfsRole [ ./common/zfs.nix ]
          ++ lib.optionals includeAutoUpgradeRole [ ./common/auto-upgrade.nix ]
          ++ lib.optionals includeSmartdRole [ ./common/smartd.nix ]
          ++ modules;
          specialArgs = {
            inherit
              inputs
              self
              system
              ;
          }
          // extraSpecialArgs;
        };
      baseModules = [
        inputs.sops_nix.nixosModules.sops
        inputs.nvf.nixosModules.default
      ];
      machineNames = builtins.filter (name: !(lib.hasSuffix "Iso" name)) (
        builtins.attrNames self.nixosConfigurations
      );
      machineBuildMatrix = builtins.toJSON {
        include = map (host: { inherit host; }) machineNames;
      };
    in
    {
      nixosConfigurations = {
        bandit = mkHost {
          includeZfsRole = true;
          includeAutoUpgradeRole = true;
          includeSmartdRole = true;
          extraSpecialArgs = { inherit unstablePkgs; };
          modules = baseModules ++ [
            inputs.vpn-confinement.nixosModules.default
            ./machines/bandit/configuration.nix
          ];
        };
        vault = mkHost {
          includeZfsRole = true;
          includeAutoUpgradeRole = true;
          includeSmartdRole = true;
          extraSpecialArgs = { inherit unstablePkgs; };
          modules = baseModules ++ [ ./machines/vault/configuration.nix ];
        };
        laptop = mkHost {
          nixpkgsLib = inputs.nixpkgs-unstable-small.lib;
          includeAutoUpgradeRole = true;
          extraSpecialArgs = { inherit unstablePkgs unstableSmall; };
          modules = baseModules ++ [
            ./machines/laptop/configuration.nix
            inputs.hjem.nixosModules.default
            ./hjem/default.nix
          ];
        };
        battlestation = mkHost {
          nixpkgsLib = inputs.nixpkgs-unstable-small.lib;
          includeZfsRole = true;
          includeAutoUpgradeRole = true;
          includeSmartdRole = true;
          extraSpecialArgs = { inherit unstablePkgs unstableSmall; };
          modules = baseModules ++ [
            ./machines/battlestation/default.nix
            inputs.hjem.nixosModules.default
            ({ ... }: { nixpkgs.overlays = [ inputs.nix-cachyos-kernel.overlays.pinned ]; })
            ./hjem/default.nix
          ];
        };
        services = mkHost {
          includeZfsRole = true;
          includeAutoUpgradeRole = true;
          extraSpecialArgs = { inherit unstablePkgs unstableSmall; };
          modules = [
            inputs.sops_nix.nixosModules.sops
            ./machines/services/configuration.nix
            inputs.nvf.nixosModules.default
          ];
        };
        nixos-sov = mkHost {
          includeZfsRole = true;
          includeAutoUpgradeRole = true;
          extraSpecialArgs = { inherit unstablePkgs unstableSmall; };
          modules = baseModules ++ [ ./machines/cygate/configuration.nix ];
        };
        nixos-sov2 = mkHost {
          includeZfsRole = true;
          includeAutoUpgradeRole = true;
          extraSpecialArgs = { inherit unstablePkgs unstableSmall; };
          modules = baseModules ++ [ ./machines/cygate2/configuration.nix ];
        };
        skynet = mkHost {
          nixpkgsLib = inputs.nixpkgs-unstable-small.lib;
          includeZfsRole = true;
          includeAutoUpgradeRole = true;
          modules = baseModules ++ [ ./machines/skynet/configuration.nix ];
        };
        hermes = mkHost {
          nixpkgsLib = inputs.nixpkgs-unstable-small.lib;
          includeAutoUpgradeRole = true;
          modules = [
            inputs.hermes-agent.nixosModules.default
            inputs.nvf.nixosModules.default
            inputs.sops_nix.nixosModules.sops
            ./machines/hermes/configuration.nix
          ];
        };
        netbird = mkHost {
          includeZfsRole = true;
          includeAutoUpgradeRole = true;
          extraSpecialArgs = { inherit unstablePkgs; };
          modules = [
            ./machines/netbird/default.nix
            inputs.nvf.nixosModules.default
            inputs.sops_nix.nixosModules.default
          ];
        };
        skullcanyon = mkHost {
          includeZfsRole = true;
          includeAutoUpgradeRole = true;
          extraSpecialArgs = { inherit unstablePkgs; };
          modules = [
            ./modules/vlan-bridges.nix
            ./modules/libvirt.nix
            ./machines/skullcanyon/default.nix
            inputs.nvf.nixosModules.default
            inputs.sops_nix.nixosModules.default
          ];
        };
        lenovo = mkHost {
          includeZfsRole = true;
          includeAutoUpgradeRole = true;
          extraSpecialArgs = { inherit unstablePkgs; };
          modules = [
            ./modules/vlan-bridges.nix
            ./modules/libvirt.nix
            ./machines/lenovo/default.nix
            inputs.nvf.nixosModules.default
            inputs.sops_nix.nixosModules.default
          ];
        };
        # nix build .#nixosConfigurations.minimalIso.config.system.build.isoImage
        minimalIso = mkHost {
          includeCommon = false;
          modules = [
            (
              { pkgs, modulesPath, ... }:
              {
                imports = [ (modulesPath + "/installer/cd-dvd/installation-cd-minimal.nix") ];
                environment.systemPackages = [ pkgs.neovim ];
                programs.fish.enable = true;
              }
            )
            ./common/users.nix
          ];
        };
        graphicalIso = mkHost {
          includeCommon = false;
          modules = [
            inputs.nvf.nixosModules.default
            (
              { pkgs, modulesPath, ... }:
              {
                imports = [ (modulesPath + "/installer/cd-dvd/installation-cd-graphical-calamares-plasma6.nix") ];
                environment.systemPackages = [ pkgs.neovim ];
              }
            )
          ];
        };
      };
      packages.${system}.machine-build-matrix =
        unstablePkgs.writeText "machine-build-matrix.json" machineBuildMatrix;
    };
}
