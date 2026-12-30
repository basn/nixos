{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.services.strata;
  stateDir = "/var/lib/strata";
  cacheDir = "/var/cache/strata";
  launcherConfig = pkgs.writeText "strata-config.json" (
    builtins.toJSON {
      inherit (cfg)
        model
        context
        parallel
        draft
        host
        port
        ;
      inherit stateDir cacheDir;
      engine = "${cfg.package}/bin/strata";
    }
  );
  launch = "${cfg.package}/bin/strata-python ${../pkgs/strata}/launch.py ${launcherConfig}";
  environment = cfg.inferenceEnvironment // {
    HOME = stateDir;
    XDG_CACHE_HOME = cacheDir;
    CUDA_CACHE_PATH = "${cacheDir}/cuda";
    PYTHONNOUSERSITE = "1";
  };
  sandbox = {
    User = "strata";
    Group = "strata";
    StateDirectory = "strata";
    StateDirectoryMode = "0700";
    CacheDirectory = "strata";
    CacheDirectoryMode = "0700";
    WorkingDirectory = stateDir;
    UMask = "0077";
    NoNewPrivileges = true;
    CapabilityBoundingSet = "";
    PrivateTmp = true;
    ProtectSystem = "strict";
    ProtectHome = true;
    ProtectProc = "invisible";
    ProtectKernelTunables = true;
    ProtectKernelModules = true;
    ProtectKernelLogs = true;
    ProtectControlGroups = true;
    RestrictNamespaces = true;
    RestrictSUIDSGID = true;
    LockPersonality = true;
    RestrictAddressFamilies = [
      "AF_UNIX"
      "AF_INET"
      "AF_INET6"
      "AF_NETLINK"
    ];
    DevicePolicy = "closed";
    DeviceAllow = cfg.deviceAllow;
    MemoryHigh = cfg.memoryHigh;
    MemoryMax = cfg.memoryMax;
    MemorySwapMax = cfg.memorySwapMax;
    OOMPolicy = "kill";
    LimitCORE = 0;
  };
in
{
  options.services.strata = {
    enable = lib.mkEnableOption "the Strata CUDA inference server";

    startAtBoot = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Start the inference server at boot. Model preparation always requires a manual start.";
    };

    package = lib.mkOption {
      type = lib.types.package;
      default = pkgs.callPackage ../pkgs/strata { };
      description = "Package providing bin/strata and bin/strata-python with the Strata Terminal modules.";
    };

    model = lib.mkOption {
      type = lib.types.enum [ "compact" ];
      default = "compact";
      description = "Model preset supported by the declarative launcher.";
    };

    context = lib.mkOption {
      type = lib.types.ints.between 16 131072;
      default = 32768;
      description = "Maximum context length in tokens.";
    };

    parallel = lib.mkOption {
      type = lib.types.enum [ 1 ];
      default = 1;
      description = "Number of inference slots. The Compact launcher supports one slot.";
    };

    draft = lib.mkOption {
      type = lib.types.enum [
        "mtp"
        "dflash2"
      ];
      default = "mtp";
      description = "Drafting mode. DFlash2 requires a compatible NVIDIA GPU (compute capability 7.5 or later).";
    };

    host = lib.mkOption {
      type = lib.types.str;
      default = "127.0.0.1";
      description = "Listen address for the inference API.";
    };

    port = lib.mkOption {
      type = lib.types.ints.between 1 65535;
      default = 8080;
      description = "TCP listener port for the inference API.";
    };

    allowedAddresses = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ "localhost" ];
      example = [ "100.64.0.0/10" ];
      description = "Systemd IPAddressAllow entries for inference ingress and egress.";
    };

    inferenceEnvironment = lib.mkOption {
      type = lib.types.attrsOf lib.types.str;
      default = { };
      example = {
        CUDA_VISIBLE_DEVICES = "0";
      };
      description = "Additional engine environment variables, also available to manual preparation.";
    };

    deviceAllow = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [
        "/dev/nvidia0 rw"
        "/dev/nvidiactl rw"
        "char-nvidia-uvm rw"
        # NVML reads this capability node during the launcher's nvidia-smi query.
        "/dev/nvidia-caps/nvidia-cap2 r"
      ];
      description = "Systemd DeviceAllow entries for NVIDIA compute devices.";
    };

    memoryHigh = lib.mkOption {
      type = lib.types.str;
      default = "infinity";
      description = "Systemd MemoryHigh threshold for host RAM reclaim and throttling.";
    };

    memoryMax = lib.mkOption {
      type = lib.types.strMatching "(infinity|[1-9][0-9]*[KMGTPE]?)";
      default = "infinity";
      description = "Systemd MemoryMax hard limit for host RAM, as an absolute size (e.g. 14G) or infinity.";
    };

    memorySwapMax = lib.mkOption {
      type = lib.types.str;
      default = "0";
      description = "Systemd MemorySwapMax cap on swap usage by Strata.";
    };
  };

  config = lib.mkIf cfg.enable {
    users.groups.strata = { };
    users.users.strata = {
      isSystemUser = true;
      group = "strata";
      home = stateDir;
    };

    systemd.services.strata = {
      description = "Strata inference server";
      wantedBy = lib.optionals cfg.startAtBoot [ "multi-user.target" ];
      wants = [ "network-online.target" ];
      after = [
        "network-online.target"
        "nvidia-persistenced.service"
        "strata-prepare.service"
      ];
      conflicts = [ "strata-prepare.service" ];
      unitConfig = {
        StartLimitIntervalSec = "10min";
        StartLimitBurst = 3;
      };
      environment = environment // {
        HF_HUB_OFFLINE = "1";
      };
      serviceConfig = sandbox // {
        Type = "exec";
        # The launcher can find NixOS's nvidia-smi via /run/current-system/sw/bin.
        ExecStart = launch;
        # CUDA host registration needs pinned RAM; give it no more than the unit's RAM budget.
        LimitMEMLOCK = if cfg.memoryMax == "infinity" then "8G" else cfg.memoryMax;
        IPAddressDeny = "any";
        IPAddressAllow = cfg.allowedAddresses;
        Restart = "on-failure";
        RestartSec = "30s";
      };
    };

    systemd.services.strata-prepare = {
      description = "Prepare the configured Strata model (manual)";
      wants = [ "network-online.target" ];
      after = [
        "network-online.target"
        "nvidia-persistenced.service"
      ];
      restartIfChanged = false;
      environment = environment // {
        SSL_CERT_FILE = "/etc/ssl/certs/ca-certificates.crt";
      };
      serviceConfig = sandbox // {
        Type = "oneshot";
        ExecStart = "${launch} --prepare";
        TimeoutStartSec = "2h";
      };
    };
  };
}
