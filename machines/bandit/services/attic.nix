{
  config,
  lib,
  pkgs,
  ...
}:

let
  dbPath = "/var/lib/atticd/server.db";
  cfg = config.services.atticd;
  migrationConfig = (pkgs.formats.toml { }).generate "attic-migration.toml" cfg.settings;
in
{
  users = {
    users.atticd = {
      isSystemUser = true;
      group = "atticd";
    };
    groups.atticd = { };
  };

  systemd.tmpfiles.rules = [
    "d /data/attic 0750 atticd atticd - -"
    "d /data/attic/storage 0750 atticd atticd - -"
  ];

  systemd.services.atticd = {
    after = [
      "data-attic.mount"
      "systemd-tmpfiles-setup.service"
      "systemd-tmpfiles-resetup.service"
    ];
    requires = [ "data-attic.mount" ];
    wants = [
      "systemd-tmpfiles-setup.service"
      "systemd-tmpfiles-resetup.service"
    ];
    # Migrate before indexing: Attic's SQLite migrations rebuild the NAR table.
    # Upstream PR #385 only restores the NAR hash index. Remove this workaround
    # once upstream covers both upload lookups on fresh and upgraded SQLite databases.
    preStart = ''
      ${lib.getExe cfg.package} -f ${migrationConfig} --mode db-migrations
      ${lib.getExe pkgs.sqlite} -batch -bail -init /dev/null -cmd '.timeout 5000' \
        'file:${dbPath}?mode=rw' <<'SQL'
      BEGIN IMMEDIATE;
      CREATE INDEX IF NOT EXISTS bandit_attic_nar_dedup ON nar (nar_hash, state);
      CREATE INDEX IF NOT EXISTS bandit_attic_chunk_dedup ON chunk (chunk_hash, state, compression);
      COMMIT;
      SQL
    '';
    serviceConfig = {
      DynamicUser = lib.mkForce false;
      TimeoutStartSec = "5min";
    };
    # Bound automatic retries if the database cannot be prepared in time.
    startLimitIntervalSec = 1800;
    startLimitBurst = 2;
  };

  services.atticd = {
    enable = true;
    environmentFile = config.sops.secrets.atticd-env.path;
    settings = {
      listen = "0.0.0.0:8081";
      api-endpoint = "https://attic.basn.se/";
      database.url = "sqlite://${dbPath}?mode=rwc";
      storage = {
        type = "local";
        path = "/data/attic/storage";
      };
    };
  };

  networking.firewall.allowedTCPPorts = [ 8081 ];

  environment.systemPackages = with pkgs; [
    attic-client
    attic-server
  ];
}
