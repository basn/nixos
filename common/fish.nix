{ pkgs, ... }:
let
  migrate = pkgs.writeShellScriptBin "migrate" ''
    set -eu

    if [ "$#" -ne 3 ]; then
      echo "usage: migrate <from> <to> <vm>" >&2
      echo "known hosts: skullcanyon, lenovo" >&2
      exit 1
    fi

    from="$1"
    to="$2"
    vm="$3"

    case "$from" in
      skullcanyon) source_uri="qemu+ssh://basn@skullcanyon/system" ;;
      lenovo) source_uri="qemu+ssh://basn@lenovo/system" ;;
      *)
        echo "unknown source host: $from" >&2
        exit 1
        ;;
    esac

    case "$to" in
      skullcanyon) dest_uri="qemu+ssh://basn@skullcanyon/system" ;;
      lenovo) dest_uri="qemu+ssh://basn@lenovo/system" ;;
      *)
        echo "unknown destination host: $to" >&2
        exit 1
        ;;
    esac

    if [ "$source_uri" = "$dest_uri" ]; then
      echo "source and destination must be different" >&2
      exit 1
    fi

    exec ${pkgs.libvirt}/bin/virsh -c "$source_uri" migrate \
      --live \
      --persistent \
      --undefinesource \
      --copy-storage-all \
      --verbose \
      --desturi "$dest_uri" \
      "$vm"
  '';
in
{
  environment.systemPackages = [
    pkgs.starship
    migrate
  ];
  programs = {
    fish = {
      enable = true;
      shellInit = "set -U fish_greeting";
      interactiveShellInit = ''
        if functions -q enable_transience
          function starship_transient_prompt_func
            starship module character
          end
          enable_transience
        end
      '';
    };
    fzf = {
      keybindings = true;
      fuzzyCompletion = true;
    };
    starship = {
      enable = true;
      package = pkgs.starship;

      settings = {
        "$schema" = "https://starship.rs/config-schema.json";
        command_timeout = 1500;

        format = builtins.concatStringsSep "" [
          "[](fg:color_os)$os$username$hostname"
          "[ ](fg:color_os bg:color_dir)$directory"
          "[ ](fg:color_dir bg:color_git)$git_branch$git_status"
          "[ ](fg:color_git bg:color_lang)$c$dotnet$java$kotlin$rust$nodejs$deno$python"
          "[ ](fg:color_lang bg:color_time)$cmd_duration$time[](fg:color_time)"
          "\n$character"
        ];

        palette = "ccswe_dark";

        palettes.ccswe_dark = {
          color_os = "#3b47d6";
          color_dir = "#318bf7";
          color_git = "#2fc6c8";
          color_lang = "#bada4c";
          color_time = "#ffcf03";

          color_ink = "#1d2230";
          color_git_status = "#741e25";
          color_red = "#eb4d28";
          color_white = "#f2f2f2";
        };

        character = {
          error_symbol = "[❯](bold color_red)";
          success_symbol = "[❯](bold green)";
        };

        cmd_duration = {
          format = "[$duration ](bg:color_time fg:color_ink)";
          min_time = 500;
        };

        directory = {
          style = "bg:color_dir fg:color_ink";
          format = "[$path]($style)";
          truncation_length = 3;
          truncation_symbol = "…/";
          substitutions = {
            Documents = "󰈙 ";
            Downloads = " ";
            Music = " ";
            Pictures = " ";
          };
        };

        git_branch = {
          symbol = "";
          style = "bg:color_git fg:color_ink";
          format = "[$symbol $branch]($style)";
        };

        git_status = {
          ahead = "⇡\${count}";
          behind = "⇣\${count}";
          deleted = "";
          diverged = "⇕⇡\${ahead_count}⇣\${behind_count}";
          format = "[( $all_status$ahead_behind)]($style)";
          style = "bold bg:color_git fg:color_git_status";
        };

        hostname = {
          format = "[@$hostname]($style)";
          ssh_only = false;
          ssh_symbol = " ";
          style = "bg:color_os fg:color_white";
        };

        os = {
          format = "[$symbol]($style)";
          style = "bg:color_os fg:color_white";
          disabled = false;
          symbols = {
            Alpaquita = " ";
            Alpine = " ";
            AlmaLinux = " ";
            Amazon = " ";
            Android = " ";
            Arch = " ";
            Artix = " ";
            CentOS = " ";
            Debian = " ";
            DragonFly = " ";
            Emscripten = " ";
            EndeavourOS = " ";
            Fedora = " ";
            FreeBSD = " ";
            Garuda = "󰛓 ";
            Gentoo = " ";
            HardenedBSD = "󰞌 ";
            Illumos = "󰈸 ";
            Kali = " ";
            Linux = " ";
            Mabox = " ";
            Macos = " ";
            Manjaro = " ";
            Mariner = " ";
            MidnightBSD = " ";
            Mint = " ";
            NetBSD = " ";
            NixOS = " ";
            OpenBSD = "󰈺 ";
            openSUSE = " ";
            OracleLinux = "󰌷 ";
            Pop = " ";
            Raspbian = " ";
            Redhat = " ";
            RedHatEnterprise = " ";
            RockyLinux = " ";
            Redox = "󰀘 ";
            Solus = "󰠳 ";
            SUSE = " ";
            Ubuntu = " ";
            Unknown = " ";
            Void = " ";
            Windows = "󰍲 ";
          };
        };

        username = {
          disabled = false;
          format = "[$user]($style)";
          show_always = true;
          style_root = "bg:color_os fg:color_red";
          style_user = "bg:color_os fg:color_white";
        };

        c = {
          format = "[$symbol]($style)";
          style = "bg:color_lang fg:color_ink";
          symbol = " ";
        };

        dotnet = {
          format = "[$symbol]($style)";
          style = "bg:color_lang fg:color_ink";
          symbol = " ";
        };

        java = {
          format = "[$symbol]($style)";
          style = "bg:color_lang fg:color_ink";
          symbol = " ";
        };

        kotlin = {
          format = "[$symbol]($style)";
          style = "bg:color_lang fg:color_ink";
          symbol = " ";
        };

        rust = {
          format = "[$symbol($version )]($style)";
          style = "bg:color_lang fg:color_ink";
          symbol = " ";
        };

        nodejs = {
          format = "[$symbol($version )]($style)";
          style = "bg:color_lang fg:color_ink";
          symbol = " ";
        };

        deno = {
          format = "[$symbol($version )]($style)";
          style = "bg:color_lang fg:color_ink";
          symbol = " ";
        };

        python = {
          format = "[$symbol($version )(\\($virtualenv\\) )]($style)";
          style = "bg:color_lang fg:color_ink";
          symbol = " ";
        };

        time = {
          disabled = false;
          format = "[$time]($style)";
          style = "bg:color_time fg:color_ink";
          time_format = "%R";
        };
      };
    };
  };
}
