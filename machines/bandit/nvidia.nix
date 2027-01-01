{
  config,
  lib,
  pkgs,
  ...
}:
let
  useStrata = config.services.banditInference.backend == "strata";
  llamaCppCuda = pkgs.llama-cpp.override {
    cudaSupport = true;
  };
  strataIO = {
    IOWeight = 10;
    IOSchedulingClass = "idle";
  };
in
{
  imports = [ ../../modules/strata.nix ];

  options.services.banditInference.backend = lib.mkOption {
    type = lib.types.enum [
      "llama-cpp"
      "strata"
    ];
    default = "strata";
    description = "Inference backend serving port 8080 on Bandit.";
  };

  config = {
    services.xserver.videoDrivers = [ "nvidia" ];
    hardware.nvidia = {
      open = true;
      modesetting.enable = true;
      powerManagement.enable = false;
      nvidiaSettings = false;
      package = config.boot.kernelPackages.nvidiaPackages.stable;
    };
    users.groups.llama-cpp = { };
    users.users.llama-cpp = {
      isSystemUser = true;
      group = "llama-cpp";
      home = "/var/lib/llama-cpp";
      createHome = true;
    };
    environment.systemPackages = [
      llamaCppCuda
      pkgs.pciutils
    ];
    services.strata = {
      enable = useStrata;
      # Bandit's LAN address and Battlestation's source address are DHCP-assigned.
      host = "192.168.180.10";
      port = 8080;
      allowedAddresses = [
        "192.168.180.10/32"
        "192.168.195.20/32"
        "10.93.0.9/32"
      ];
      model = "compact";
      context = 32768;
      parallel = 1;
      draft = lib.mkDefault "mtp";
      inferenceEnvironment = {
        CUDA_VISIBLE_DEVICES = "0";
        STRATA_HC_WIDE = "0";
      };
      # Avoid reclaim throttling during model load; bound RAM and prevent swap.
      memoryHigh = "infinity";
      memoryMax = "14G";
      memorySwapMax = "0";
    };
    systemd.services.strata = lib.mkIf useStrata {
      after = [ "llama-server.service" ];
      conflicts = [ "llama-server.service" ];
      # The DHCP address can arrive after network-online.target.
      preStart = ''
        until ${pkgs.iproute2}/bin/ip -4 -o addr show to "${config.services.strata.host}/32" |
          ${pkgs.gawk}/bin/awk '$2 !~ /^wt0(@|$)/ { found = 1 } END { exit !found }'; do
          ${pkgs.coreutils}/bin/sleep 2
        done
      '';
      serviceConfig = strataIO // {
        TimeoutStartSec = "3min";
      };
    };
    systemd.services.strata-prepare = lib.mkIf useStrata {
      serviceConfig = strataIO;
    };
    systemd.services.llama-server = {
      enable = !useStrata;
      description = "CUDA llama.cpp server for Hermes";
      wantedBy = [ "multi-user.target" ];
      wants = [ "network-online.target" ];
      after = [
        "network-online.target"
        "nvidia-persistenced.service"
      ];
      environment = {
        HOME = "/var/lib/llama-cpp";
        CUDA_VISIBLE_DEVICES = "0";
      };
      serviceConfig = {
        User = "llama-cpp";
        Group = "llama-cpp";
        StateDirectory = "llama-cpp";
        CacheDirectory = "llama-cpp";
        ExecStart = "${llamaCppCuda}/bin/llama-server --hf-repo unsloth/gemma-4-12b-it-GGUF:Q8_0 --no-mmproj --alias gemma-4-12b-local --host 0.0.0.0 --port 8080 --ctx-size 131072 --parallel 2 --cache-type-k q8_0 --cache-type-v q8_0 --flash-attn auto --gpu-layers all --fit off --jinja --metrics";
        Restart = "on-failure";
        RestartSec = 5;
        TimeoutStartSec = "30min";
      };
    };
  };
}
