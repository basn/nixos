{ lib, pkgs, ... }:

{
  fileSystems."/var/lib/dayzweb" = {
    device = "tank/dayzweb";
    fsType = "zfs";
  };
  fileSystems."/boot".options = [ "umask=0077" ];

  swapDevices = [
    {
      device = "/dev/disk/by-id/scsi-0QEMU_QEMU_HARDDISK_services-swap";
      priority = 10;
    }
  ];

  imports = [
    ../../modules/hermes-audit.nix
    ./hardware-configuration.nix
    ./sops.nix
    ./services/podman.nix
    ./services/blocky.nix
    ./services/nginx.nix
    ./services/kuma.nix
    ./services/vaultwarden.nix
    ./services/ac.nix
    ./services/monitoring.nix
    ./services/authentik.nix
    ./services/vikunja.nix
    ./services/miniflux.nix
    ./services/searx.nix
    ./services/dayzweb.nix
    ./services/network-optimizer.nix
    ./services/znapzend.nix
  ];
  # Deploy this stage only after verifying the Authentik owner binding and policy.
  basn.miniflux.openIngress = true;

  basn.hermesAudit = {
    enable = true;
    units = [ "nginx.service" ];
  };
  boot = {
    zfs = {
      extraPools = [ "tank" ];
      devNodes = "/dev/disk/by-path";
      forceImportRoot = false;
    };
    loader = {
      # Keep the VM's existing UEFI disk boot order and use the removable path.
      efi.canTouchEfiVariables = false;
      systemd-boot = {
        enable = true;
        configurationLimit = 5;
      };
    };
  };
  networking = {
    interfaces = {
      eth0.ipv4.addresses = [
        {
          address = "10.1.1.8";
          prefixLength = 24;
        }
      ];
    };
    defaultGateway = "10.1.1.1";
    nameservers = [
      "1.1.1.1"
      "8.8.8.8"
    ];
    hostId = "629e8a9b";
    enableIPv6 = false;
    hostName = "services";
    timeServers = [ "ntp1.sp.se" ];
  };
  services = {
    zfs = {
      trim = {
        enable = true;
        interval = "weekly";
      };
    };
    qemuGuest = {
      enable = true;
    };
  };
  networking = {
    firewall = {
      allowedTCPPorts = [
        22
        80
        443
        18111
      ];
      allowedUDPPorts = [ 53 ];
    };
  };
  system.stateVersion = "23.11";
  environment = {
    systemPackages = with pkgs; [ cachix ];
  };
  nix = {
    settings = {
      substituters = lib.mkAfter [ "https://nix-community.cachix.org" ];
      trusted-public-keys = lib.mkAfter [
        "nix-community.cachix.org-1:mB9FSh9qf2dCimDSUo8Zy7bkq5CX+/rkCWyvRCYg3Fs="
      ];
    };
  };
}
