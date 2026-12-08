{ inputs, pkgs, ... }:
{
  hjem = {
    users = {
      basn = {
        packages = with pkgs; [
          noctalia
          satty
          inputs.luciole.packages.${pkgs.stdenv.hostPlatform.system}.default
        ];
      };
    };
  };
}
