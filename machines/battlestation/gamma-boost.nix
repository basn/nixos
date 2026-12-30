{ pkgs, ... }:
{
  environment.systemPackages = [
    (pkgs.writeShellScriptBin "gamma-boost" ''
      exec ${pkgs.python3}/bin/python3 ${./gamma-boost.py} "$@"
    '')
  ];
}
