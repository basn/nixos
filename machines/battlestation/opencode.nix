{
  config,
  inputs,
  lib,
  pkgs,
  ...
}:
let
  # Match Hermes's upstream pin until nixpkgs has a compatible FastMCP/MCP stack.
  # https://github.com/NixOS/nixpkgs/pull/563493
  mcpNixos = inputs.mcp-nixos.packages.${pkgs.stdenv.hostPlatform.system}.default;

  pytest = pkgs.python3Packages.pytest;
  pytest911 = inputs.nixpkgs.legacyPackages.${pkgs.stdenv.hostPlatform.system}.python3Packages.pytest;

  # pytest 9.2.0 restores instance attributes from __dict__, breaking teardown
  # for the proxies and MagicMocks in ha-mcp's tests. Use the locked 9.1.1
  # monkeypatch module only during this package's checks. Remove once ha-mcp
  # passes its suite with the pinned pytest unmodified.
  haMcp = pkgs.ha-mcp.overrideAttrs (old: {
    preCheck =
      (old.preCheck or "")
      + lib.optionalString (pytest.version == "9.2.0") ''
        pytestCompatDir=$(mktemp -d)
        cp -R ${pytest}/${pkgs.python3.sitePackages}/_pytest "$pytestCompatDir/"
        chmod u+w "$pytestCompatDir/_pytest/monkeypatch.py"
        tar -xOf ${pytest911.src} pytest-9.1.1/src/_pytest/monkeypatch.py \
          > "$pytestCompatDir/_pytest/monkeypatch.py"
        originalPythonPath="''${PYTHONPATH-}"
        export PYTHONPATH="$pytestCompatDir''${PYTHONPATH:+:$PYTHONPATH}"
      '';
    postCheck =
      lib.optionalString (pytest.version == "9.2.0") ''
        export PYTHONPATH="$originalPythonPath"
      ''
      + (old.postCheck or "");
  });

  opencodeConfig =
    lib.recursiveUpdate (builtins.fromJSON (builtins.readFile ../../hjem/configs/opencode.json))
      {
        mcp = {
          homeassistant.command = [ "${haMcp}/bin/ha-mcp" ];
          nixos.command = [ "${mcpNixos}/bin/mcp-nixos" ];
        };
      };

  opencodeSkillNew = pkgs.writeShellScriptBin "opencode-skill-new" ''
        set -eu
        if [ "$#" -ne 1 ]; then
          echo "Usage: opencode-skill-new <skill-name>" >&2
          exit 1
        fi
        name="$1"
        if ! printf '%s' "$name" | ${pkgs.gnugrep}/bin/grep -Eq '^[a-z0-9]+(-[a-z0-9]+)*$' || [ "''${#name}" -gt 64 ]; then
          echo "Skill name must be lowercase hyphen-separated and at most 64 characters" >&2
          exit 1
        fi
        base="$HOME/.config/opencode/skills/$name"
        mkdir -p "$base"
        file="$base/SKILL.md"
        if [ ! -f "$file" ]; then
          cat >"$file" <<EOF
    ---
    name: $name
    description: Describe what this skill does and when to use it.
    ---

    # $name

    ## Purpose
    Describe what this skill is for.

    ## Usage
    Document how to trigger and use it.
    EOF
        fi
        echo "$file"
  '';

  opencodeWithMcpEnv = pkgs.writeShellScriptBin "oc" ''
    set +x
    set -a
    . ${config.sops.secrets.opencode-mcp-env.path}
    set +a
    if skynet_api_key="$(${pkgs.coreutils}/bin/cat -- "${config.sops.secrets.opencode-skynet-api-key.path}" 2>/dev/null)" &&
      [ -n "$skynet_api_key" ]; then
      export SKYNET_API_KEY="$skynet_api_key"
    fi
    unset skynet_api_key
    exec ${pkgs.opencode}/bin/opencode "$@"
  '';
in
{
  sops = {
    defaultSopsFile = ./secrets/opencode-mcp.env;
    secrets.opencode-mcp-env = {
      format = "dotenv";
      owner = "basn";
      group = "users";
      mode = "0400";
    };
    secrets.opencode-skynet-api-key = {
      sopsFile = ../skynet/secrets/inference.yaml;
      format = "yaml";
      key = "VLLM_API_KEY";
      owner = "basn";
      group = "users";
      mode = "0400";
    };
  };

  systemd.tmpfiles.rules = [
    "d /home/basn/.config/opencode 0755 basn users - -"
    "d /home/basn/.config/opencode/skills 0755 basn users - -"
  ];

  hjem.users.basn.files.".config/opencode/opencode.json".source =
    (pkgs.formats.json { }).generate "battlestation-opencode.json"
      opencodeConfig;

  environment.systemPackages = with pkgs; [
    pkgs.opencode
    nixd
    opencodeSkillNew
    opencodeWithMcpEnv
    haMcp
    mcpNixos
  ];

  environment.shellAliases = {
    ocfg = "nvim /home/basn/nixos/hjem/configs/opencode.json";
    oskills = "ls ~/.config/opencode/skills";
  };
}
