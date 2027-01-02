{ config, pkgs, ... }:
{
  environment.systemPackages = [
    (pkgs.writeShellScriptBin "gamma-boost" ''
      exec ${pkgs.python3}/bin/python3 ${./gamma-boost.py} "$@"
    '')
    (pkgs.writeShellScriptBin "vibrance-boost" ''
      export PATH="${config.programs.umbriel.package}/bin:$PATH"
      exec ${pkgs.python3}/bin/python3 ${./vibrance-boost.py} "$@"
    '')
  ];
}
