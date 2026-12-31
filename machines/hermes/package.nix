{ inputs, system }:
let
  upstream = inputs.hermes-agent;
  pkgs = upstream.inputs.nixpkgs.legacyPackages.${system};
  inherit (pkgs) lib;

  # Hermes PR #152542 restricts the backport to 0.19.0–0.19.2. Until that
  # guard lands, suppress only the override in Hermes's runtime tool builder.
  needsBackport =
    lib.versionAtLeast pkgs.patchelf.version "0.19" && lib.versionOlder pkgs.patchelf.version "0.19.3";
  pmPackages = lib.filterAttrs (_: lib.isDerivation) (
    pkgs.callPackage "${upstream}/nix/pm-packages.nix" {
      patchelf =
        pkgs.patchelf
        // lib.optionalAttrs (!needsBackport) {
          overrideAttrs = _: pkgs.patchelf;
        };
    }
  );
  base = upstream.packages.${system}.default;
  inherit (base) python;

  patchedHermesSource = pkgs.applyPatches {
    name = "hermes-agent-source-local-fixes";
    src = upstream;
    patches = [
      ./homeassistant-plugin-presence.patch
      ./final-output-drain.patch
    ];
  };
  # Install only the patched modules into the sealed uv2nix environment as
  # an extra package. The upstream launchers replace any external PYTHONPATH.
  localFixes =
    pkgs.runCommand "hermes-agent-local-fixes"
      {
        pname = "hermes-agent-local-fixes";
        version = "1";
        passthru.pythonModule = python;
      }
      ''
        site="$out/${python.sitePackages}"
        mkdir -p "$site/hermes_local_fixes"
        cp ${./local-fixes.py} "$site/hermes_local_fixes/__init__.py"
        printf 'import hermes_local_fixes\n' > "$site/hermes_local_fixes.pth"
        cp ${patchedHermesSource}/hermes_cli/left_core_migration/homes.py "$site/hermes_local_fixes/left_core_homes.py"
        cp ${patchedHermesSource}/terminal_backends/process_registry{,_env_log}.py "$site/hermes_local_fixes/"
      '';
in
base.override {
  inherit pmPackages;
  extraDependencyGroups = [ "firecrawl" ];
  extraPythonPackages = [ localFixes ];
  # Upstream defaults to 0.0.0. Stamp the stable release and commit count
  # from v1.1.2 to the locked Hermes revision; recheck on input updates.
  version = "1.1.2";
  distance = 4665;
}
