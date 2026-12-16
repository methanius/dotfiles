# Cross-shell utilities (fzf/atuin/eza/yazi/zoxide/btop/etc.) — base role.
{
  flake.modules.homeManager.base =
    {
      lib,
      pkgs,
      config,
      ...
    }:
    {
      home.packages = [
        pkgs.btop
        pkgs.htop
        pkgs.tealdeer
        pkgs.tree
        pkgs.bluetui
        pkgs.gnuplot
      ];

      # atuin 18.26+ looks in ~/.atuin first and writes a stock config.toml
      # there on first run, which then shadows the one below (no sync_address,
      # so it syncs to Atuin's own server). Pin it to the config written here.
      home.sessionVariables.ATUIN_CONFIG_DIR = "${config.xdg.configHome}/atuin";

      programs = {
        fzf = {
          enable = true;
          enableZshIntegration = true;
          enableFishIntegration = true;
          defaultCommand = "fd --type f";
          fileWidget.command = "fd --type f";
          fileWidget.options = [ "--preview 'bat --color=always {}'" ];
          historyWidget.command = "";
          changeDirWidget.command = "fd --type d";
          changeDirWidget.options = [ "--preview 'tree -C {} | head -200'" ];
        };
        atuin = {
          enable = true;
          enableZshIntegration = true;
          enableFishIntegration = true;
          settings = {
            auto_sync = true;
            enter_accept = true;
            sync.records = true;
            ai.enabled = false;
          }
          // lib.optionalAttrs (config.my.atuin.syncServer != null) {
            sync_address = config.my.atuin.syncServer;
          };
        };
        eza = {
          enable = true;
          enableBashIntegration = true;
          enableZshIntegration = true;
          enableFishIntegration = true;
          git = true;
          icons = "auto";
        };
        yazi = {
          enable = true;
          enableBashIntegration = true;
          enableZshIntegration = true;
          enableFishIntegration = true;
        };
        zoxide = {
          enable = true;
          enableBashIntegration = true;
          enableZshIntegration = true;
          enableFishIntegration = true;
        };
        fastfetch.enable = true;
      };

      xdg.configFile."zsh/completions/nix.zsh".source =
        "${pkgs.nix}/share/zsh/vendor_completions.d/nix.zsh";
    };
}
