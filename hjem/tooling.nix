{ lib, pkgs, ... }:
{
  hjem.users.basn.files = {
    ".config/fish/conf.d/codex-nix.fish".source = pkgs.writeText "codex-nix.fish" ''
      # Run Codex with the runtime tools required by its sandbox and MCP servers.
      function codex-nix --description 'Run Codex with Nix-provided Bubblewrap, Node.js, Python, and uv'
          nix shell --inputs-from /home/basn/nixos nixpkgs#bubblewrap nixpkgs#nodejs nixpkgs#python3 nixpkgs#uv -c bash -c 'export UV_PYTHON="$(command -v python3)"; exec npx -y @openai/codex -c "mcp_servers.nixos.command=\"nix\"" -c "mcp_servers.nixos.args=[\"run\", \"github:utensils/mcp-nixos\", \"--\"]" "$@"' codex-nix $argv
      end
    '';
    ".config/fish/functions/nix-flake-update.fish".source = pkgs.writeText "nix-flake-update.fish" ''
      function nix-flake-update --description 'Update a flake using your GitHub CLI login'
          command ${pkgs.bash}/bin/bash -p ${./scripts/nix-flake-update.sh} $argv
      end
    '';
    ".config/opencode/opencode.json".source = lib.mkDefault ./configs/opencode.json;
    ".config/opencode/cli.json".source = ./configs/opencode-cli.json;
    ".config/opencode/themes/onedark-dark.json".source = ./configs/opencode-onedark-dark.json;
    ".config/opencode/unifi-controller.pem".source = ./certs/unifi-controller.pem;
  };
}
