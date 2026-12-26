{
  pkgs,
  config,
  lib,
  ...
}:
{
  programs = {
    neovim = {
      defaultEditor = true;
      enable = true;
      viAlias = true;
      vimAlias = true;
    };
    nvf = {
      enable = true;
      settings = {
        vim = {
          extraPlugins = {
            "onedarkpro.nvim" = {
              package = pkgs.vimPlugins.onedarkpro-nvim;
              setup = ''
                vim.cmd("colorscheme onedark_dark")
              '';
            };
          };
          lsp = {
            enable = true;
          };
          languages = {
            enableFormat = true;
            enableTreesitter = true;
            nix = {
              enable = true;
              treesitter = {
                enable = config.programs.nvf.settings.vim.languages.enableTreesitter;
              };
              extraDiagnostics.enable = true;
              format = {
                enable = true;
                type = [ "nixfmt" ];
              };
              lsp = {
                enable = true;
              };
            };
            yaml = {
              enable = true;
              lsp.enable = true;
              treesitter.enable = config.programs.nvf.settings.vim.languages.enableTreesitter;
            };
            json = {
              enable = true;
              lsp.enable = true;
              treesitter.enable = config.programs.nvf.settings.vim.languages.enableTreesitter;
            };
            markdown = {
              enable = true;
              format.type = [ "rumdl" ];
              lsp.enable = true;
              lsp.servers = [ "markdown-oxide" ];
              treesitter.enable = config.programs.nvf.settings.vim.languages.enableTreesitter;
            };
            python = {
              enable = true;
              lsp.enable = true;
              treesitter.enable = config.programs.nvf.settings.vim.languages.enableTreesitter;
            };
            bash = {
              enable = true;
              lsp.enable = true;
              treesitter.enable = config.programs.nvf.settings.vim.languages.enableTreesitter;
            };
            terraform = {
              enable = true;
              lsp.enable = true;
              treesitter.enable = config.programs.nvf.settings.vim.languages.enableTreesitter;
            };
          };
          statusline = {
            lualine = {
              enable = true;
            };
          };
          ui = {
            colorizer.enable = true;
            noice.enable = true;
          };
          options = {
            smartindent = true;
            shiftwidth = 2;
            tabstop = 2;
          };
          git = {
            enable = true;
          };
          searchCase = "smart";
          autocomplete.nvim-cmp = {
            enable = true;
            # NVF's LSP and snippet sources replace the default source set.
            sources = {
              buffer = "[Buffer]";
              path = "[Path]";
            };
            setupOpts.snippet.expand = lib.generators.mkLuaInline ''
              function(args) luasnip.lsp_expand(args.body) end
            '';
          };
          snippets.luasnip.enable = true;
          fzf-lua = {
            enable = true;
            profile = "fzf-native";
          };
          utility = {
            nvim-biscuits = {
              enable = true;
            };
          };
          visuals = {
            nvim-scrollbar = {
              enable = true;
            };
            rainbow-delimiters = {
              enable = true;
            };
            tiny-devicons-auto-colors = {
              enable = true;
            };
          };
        };
      };
    };
  };
}
