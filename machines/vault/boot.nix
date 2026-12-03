{ lib, pkgs, ... }:
let
  esps = [
    {
      path = "/boot1";
      partuuid = "06889684-521e-4083-bb14-8c7805527411";
      fat = "862A-7D0A";
    }
    {
      path = "/boot2";
      partuuid = "c4157bd6-6715-468a-8f4c-7534963aebcf";
      fat = "862A-E003";
    }
    {
      path = "/boot3";
      partuuid = "0e0d3c69-0cd7-431e-8856-ceb97d88379d";
      fat = "862C-1B04";
    }
  ];
  primary = (lib.head esps).path;
in
{
  config = {
    boot.loader = {
      efi = {
        efiSysMountPoint = primary;
        canTouchEfiVariables = false;
      };
      systemd-boot = {
        enable = true;
        configurationLimit = 3;
        editor = false;
        bootCounting.enable = false;
      };
    };

    fileSystems = lib.listToAttrs (
      map (
        esp:
        lib.nameValuePair esp.path {
          device = "/dev/disk/by-partuuid/${esp.partuuid}";
          fsType = "vfat";
          options = [
            "fmask=0077"
            "dmask=0077"
          ];
        }
      ) esps
    );
  };

  # extraInstallCommands runs too late to protect the primary. Wrap the upstream
  # install/update entry point; retain its ordinary generation/bootctl logic.
  options.system.build.installBootLoader = lib.mkOption {
    apply =
      upstream:
      let
        guarded = pkgs.writeShellScript "vault-boot-guarded" ''
          set -euo pipefail
          export PATH=${
            lib.makeBinPath [
              pkgs.coreutils
              pkgs.util-linux
              pkgs.rsync
            ]
          }
          ${builtins.readFile ./boot-install.sh}
          vault_install ${upstream} ${
            lib.escapeShellArgs (
              lib.concatMap (esp: [
                esp.path
                esp.partuuid
                esp.fat
              ]) esps
            )
          } -- "$@"
        '';
      in
      pkgs.writeShellScript "vault-install-bootloader" ''
        # Serialize concurrent invocations, and pin the mounts as checked for the
        # duration of each installation (do not propagate mounts in either direction).
        exec ${pkgs.util-linux}/bin/flock /run/vault-boot-install.lock \
          ${pkgs.util-linux}/bin/unshare --mount --propagation private -- ${guarded} "$@"
      '';
  };
}
