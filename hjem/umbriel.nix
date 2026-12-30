{
  config,
  lib,
  pkgs,
  ...
}:
{
  services.gnome.gnome-keyring.enable = lib.mkIf config.programs.umbriel.enable true;

  hjem.users.basn = lib.mkIf config.programs.umbriel.enable {
    files = {
      ".config/umbriel/config.toml".source = ./configs/umbriel/config.toml;
      ".config/umbriel/general.toml".source = ./configs/umbriel/general.toml;
      ".config/umbriel/outputs.toml".source = ./configs/umbriel/outputs.toml;
      ".config/umbriel/input.toml".source = ./configs/umbriel/input.toml;
      ".config/umbriel/keybinds.toml".source =
        if config.networking.hostName == "battlestation" then
          pkgs.writeText "keybinds.toml" ''
            ${builtins.readFile ./configs/umbriel/keybinds.toml}
            "Super+F9" = { action = "spawn gamma-boost normal", repeat = false }
            "Super+F10" = { action = "spawn gamma-boost dusk", repeat = false }
            "Super+F11" = { action = "spawn gamma-boost night", repeat = false }
            "Super+F12" = { action = "spawn gamma-boost extreme", repeat = false }
            "Super+G" = { action = "spawn gamma-boost toggle", repeat = false }
          ''
        else
          ./configs/umbriel/keybinds.toml;
      ".config/umbriel/layout.toml".source = ./configs/umbriel/layout.toml;
      ".config/umbriel/appearance.toml".source = ./configs/umbriel/appearance.toml;
    };
  };
}
