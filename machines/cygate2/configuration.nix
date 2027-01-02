{
  config,
  lib,
  ...
}:

{
  imports = [
    ../../modules/dayzweb-split.nix
    ./hardware-configuration.nix
    ./services/fluxer.nix
    ./services/kuma.nix
    ./services/nginx.nix
    ./services/syncoid.nix
  ];

  services.cygate2Fluxer = {
    enable = false;
    media.enable = false;
    oidc.enable = false;
  };

  users.users.dayzweb = {
    isSystemUser = true;
    group = "dayzweb";
  };
  users.groups.dayzweb = { };

  systemd.tmpfiles.rules = [
    "d /srv/dayzweb 0755 root root -"
    "d /srv/dayzweb/releases 0755 root root -"
  ];

  services.dayzwebSplit = {
    sourcePath = "/srv/dayzweb/current";
    user = "dayzweb";
    netbirdUnits = [ "netbird.service" ];
    worker = {
      enable = true;
      onCalendar = "*-*-* *:05:00";
      ingestUrl = "http://services.netbird.basn.se:18111";
      serverId = "1ee48bfd-b81f-6f78-b586-ea5e938a80e2";
      detailConcurrency = 8;
    };
    population = {
      enable = true;
      timerEnable = true;
      ingestUrl = "http://services.netbird.basn.se:18111";
      serverId = "am-cherno2";
      address = "91.134.31.222:27016";
      intervalSeconds = 120;
    };
    steam = {
      enable = true;
      timerEnable = true;
      ingestUrl = "http://services.netbird.basn.se:18111";
      apiKeyCredentialPath = "/var/lib/dayzweb-secrets/steam-api-key";
      intervalSeconds = 120;
    };
  };

  systemd.timers.dayzweb-collector.timerConfig = {
    RandomizedDelaySec = "10min";
    FixedRandomDelay = false;
    AccuracySec = "1s";
  };

  boot = {
    zfs = {
      extraPools = [
        "osdisk"
        "backup"
      ];
      devNodes = "/dev/disk/by-path";
      forceImportRoot = false;
    };
    loader = {
      grub.enable = false;
      efi = {
        canTouchEfiVariables = false;
        efiSysMountPoint = "/boot";
      };
      systemd-boot = {
        enable = true;
        configurationLimit = 3;
      };
    };
  };
  networking = {
    interfaces = {
      eth0.ipv4.addresses = [
        {
          address = "10.136.37.5";
          prefixLength = 24;
        }
      ];
    };
    defaultGateway = "10.136.37.1";
    nameservers = [
      "1.1.1.1"
      "8.8.8.8"
    ];
    hostId = "e5dafd0c";
    enableIPv6 = false;
    hostName = "nixos-sov2";
    timeServers = [ "ntp1.sp.se" ];
    firewall = {
      enable = true;
      allowedTCPPorts = [
        22
        80
        443
      ];
    };
  };
  virtualisation.vmware.guest.enable = true;
  system.stateVersion = "25.05";
}
