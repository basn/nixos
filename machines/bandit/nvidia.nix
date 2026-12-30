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
in
{
  imports = [ ../../modules/strata.nix ];

  options.services.banditInference.backend = lib.mkOption {
    type = lib.types.enum [
      "llama-cpp"
      "strata"
    ];
    default = "llama-cpp";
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
      # Bandit's verified wt0 address. An address change requires updating this bind.
      host = "100.86.31.113";
      port = 8080;
      allowedAddresses = [ "100.64.0.0/10" ];
      model = "compact";
      context = 32768;
      parallel = 1;
      draft = lib.mkDefault "mtp";
      inferenceEnvironment.CUDA_VISIBLE_DEVICES = "0";
      # Keep host RAM available for ZFS and the media stack, without swapping inference.
      memoryHigh = "10G";
      memoryMax = "14G";
    };
    systemd.services.strata = lib.mkIf useStrata {
      environment.STRATA_ALLOWED_HOSTS = "bandit.netbird.basn.se";
      wants = [ "netbird.service" ];
      after = [
        "netbird.service"
        "llama-server.service"
      ];
      conflicts = [ "llama-server.service" ];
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
