{ config, ... }:

{
  services.unpackerr = {
    enable = true;

    user = "plex";
    group = "plex";

    # Look up default unpackerr config, its in toml format
    settings = {
      sonarr = [
        {
          url = "http://localhost:8989";
          protocols = "torrent";
          timeout = "100s";
        }
      ];

      radarr = [
        {
          url = "http://localhost:7878";
          protocols = "torrent";
          timeout = "100s";
        }
      ];
    };
  };

  systemd.services.unpackerr.serviceConfig = {
    EnvironmentFile = config.sops.secrets.unpackerr-env.path;

    # Keep the sandbox from the former local module.
    ProtectHome = "yes";
    DeviceAllow = [ "" ];
    LockPersonality = true;
    MemoryDenyWriteExecute = true;
    PrivateDevices = true;
    ProtectClock = true;
    ProtectControlGroups = true;
    ProtectHostname = true;
    ProtectKernelLogs = true;
    ProtectKernelModules = true;
    ProtectKernelTunables = true;
    ProtectProc = "invisible";
    RestrictNamespaces = true;
    RestrictRealtime = true;
    RestrictSUIDSGID = true;
    SystemCallArchitectures = "native";
    PrivateUsers = true;
  };
}
