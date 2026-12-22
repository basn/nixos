{ hermesUid, terminalImage }:
{
  config,
  lib,
  pkgs,
  ...
}:
let
  userManager = "user@${toString hermesUid}.service";
  runtimeDir = "/run/user/${toString hermesUid}";
  cfg = config.services.hermes-agent;
  podman = lib.getExe config.virtualisation.podman.package;
  podmanRemote = pkgs.writeShellScriptBin "hermes-podman" ''
    exec ${podman} --remote --url unix://${runtimeDir}/hermes-podman.sock "$@"
  '';
  cpu = 2;
  memory = 6144;
  image = "${terminalImage.imageName}:${terminalImage.imageTag}";
  pruneArgs = "image prune --force --filter=until=336h --filter=label!=org.basn.podman.keep";
  pruneTimer = {
    Persistent = true;
    RandomizedDelaySec = "30min";
  };
  prerequisites = [
    userManager
    "nftables.service"
    "systemd-tmpfiles-setup.service"
  ]
  ++ lib.optional config.sops.useSystemdActivation "sops-install-secrets.service";
in
{
  # Keep the service user's existing on-disk ID. The rootless user namespace
  # maps container root to Hermes, and all other IDs into this dedicated range.
  users.users.hermes = {
    subUidRanges = [
      {
        startUid = 2000000;
        count = 65536;
      }
    ];
    subGidRanges = [
      {
        startGid = 2000000;
        count = 65536;
      }
    ];
  };

  virtualisation = {
    podman.dns.openFirewall = false;
    # Both graph roots are on ZFS (the rootful one under /var and the rootless
    # one in the service user's home). Avoid native overlayfs on these datasets.
    containers.storage.settings.storage.options.overlay.mount_program = lib.getExe pkgs.fuse-overlayfs;
  };

  services.hermes-agent = {
    environment.HERMES_DOCKER_BINARY = lib.getExe podmanRemote;
    settings.terminal = {
      container_cpu = cpu;
      container_memory = memory;
      docker_run_as_host_user = false;
      docker_extra_args = [
        # "host" here is the calling Podman instance's user namespace:
        # in rootless mode its UID 0 is Hermes on the host.
        "--userns=host"
        # A distinct guest address keeps 10.1.1.10 reachable for audit SSH
        # without mapping the gateway, guest address or host loopback.
        "--network=pasta:-4,-a,10.0.2.100,-n,24,-g,10.0.2.2,--map-host-loopback,none,--map-guest-addr,none,--dns-host,10.1.1.8"
        "--dns=10.1.1.8"
        "--dns-search=."
        # Hermes treats an inconclusive cgroup probe as best effort. Keep
        # these limits mandatory even when its probe does not succeed.
        "--cpus=${toString cpu}"
        "--memory=${toString memory}m"
        "--pids-limit=2048"
      ];
    };
  };
  # Also available for CLI diagnostics and explicit use outside the gateway.
  environment.systemPackages = [ podmanRemote ];

  systemd = {
    # Firecrawl invokes Podman directly as root. No default API sockets.
    sockets.podman.enable = false;
    services.podman.enable = false;
    services.hermes-agent.environment.HERMES_DOCKER_BINARY = lib.getExe podmanRemote;
    services.hermes-firecrawl-image-prune = {
      description = "Prune old dangling images from the rootful Firecrawl Podman store";
      startAt = "weekly";
      unitConfig.RequiresMountsFor = "/var/lib/containers/storage";
      serviceConfig = {
        Type = "oneshot";
        ExecStart = "${podman} ${pruneArgs}";
      };
    };
    services.hermes-terminal-image-prune = {
      description = "Prune old dangling images from the rootless Hermes Podman store";
      startAt = "weekly";
      requires = [ "hermes-terminal-image.service" ];
      after = [ "hermes-terminal-image.service" ];
      serviceConfig = {
        User = "hermes";
        Group = "hermes";
        Type = "oneshot";
        ExecStart = "${lib.getExe podmanRemote} ${pruneArgs}";
      };
    };
    timers.hermes-firecrawl-image-prune.timerConfig = pruneTimer;
    timers.hermes-terminal-image-prune.timerConfig = pruneTimer;
    user.sockets = {
      podman.enable = false;
      hermes-podman = {
        description = "Hermes rootless Podman socket";
        unitConfig.ConditionUser = "hermes";
        socketConfig = {
          ListenStream = "%t/hermes-podman.sock";
          SocketMode = "0600";
          RemoveOnStop = true;
        };
      };
    };
    user.services.hermes-podman = {
      description = "Hermes rootless Podman API";
      unitConfig.ConditionUser = "hermes";
      requires = [ "hermes-podman.socket" ];
      after = [ "hermes-podman.socket" ];
      environment.HOME = cfg.stateDir;
      serviceConfig = {
        Type = "exec";
        ExecStart = "${podman} system service --time=0";
        KillMode = "process";
        Delegate = true;
      };
    };
    services.hermes-terminal-image = {
      description = "Start the Hermes Podman socket and load the audit terminal image";
      requires = prerequisites;
      after = prerequisites;
      before = [ "hermes-agent.service" ];
      requiredBy = [ "hermes-agent.service" ];
      unitConfig.RequiresMountsFor = cfg.stateDir;
      environment = {
        HOME = cfg.stateDir;
        XDG_RUNTIME_DIR = runtimeDir;
        DBUS_SESSION_BUS_ADDRESS = "unix:path=${runtimeDir}/bus";
      };
      serviceConfig = {
        User = "hermes";
        Group = "hermes";
        Type = "oneshot";
        RemainAfterExit = true;
        TimeoutStartSec = "5min";
      };
      restartTriggers = [ terminalImage ];
      path = [ podmanRemote ];
      script = ''
        for secret in ${
          lib.escapeShellArgs [
            config.sops.secrets.hermes-audit-ssh.path
            config.sops.secrets.hockey-players.path
          ]
        }; do
          test -f "$secret"
          test -r "$secret"
        done
        systemctl --user start hermes-podman.socket
        test "$(hermes-podman info --format '{{.Host.Security.Rootless}}')" = true
        if ! hermes-podman image exists ${lib.escapeShellArg image}; then
          hermes-podman load --input ${terminalImage}
        fi
        hermes-podman image exists ${lib.escapeShellArg image}
      '';
    };
  };
}
