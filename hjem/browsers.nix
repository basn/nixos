{ pkgs, inputs, ... }:
{
  hjem = {
    users = {
      basn = {
        packages = [
          pkgs.vivaldi
          pkgs.vivaldi-ffmpeg-codecs
          inputs.helium.packages.${pkgs.stdenv.hostPlatform.system}.default
        ];
      };
    };
  };
}
