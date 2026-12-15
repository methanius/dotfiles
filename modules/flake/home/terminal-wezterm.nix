# Wezterm terminal — host-wsl contribution (clausormann@wsl only).
#
# Installs wezterm, live-symlinks config/wezterm, and wires the zsh preexec
# hook that publishes the running program as the WEZTERM_PROG user var
# (consumed by wezterm.lua for tab titles/icons).
{
  flake.modules.homeManager.host-wsl =
    {
      pkgs,
      config,
      ...
    }:
    {
      home.packages = [ pkgs.wezterm ];
      xdg.configFile."wezterm".source =
        config.lib.file.mkOutOfStoreSymlink "${config.my.repoPath}/config/wezterm";

      programs.zsh.initContent = ''
        source "''${XDG_CONFIG_HOME:-$HOME/.config}/wezterm/wezterm.sh"
        autoload -Uz add-zsh-hook

        # Resolve an entered command to its first external/alias target (best-effort)
        _wezterm_resolve_cmd() {
          emulate -L zsh
          setopt extendedglob

          local cmd="$1"
          local exp
          local -a w
          local i=0

          # Resolve alias chains up to a small limit to avoid loops
          while (( i < 10 )); do
            (( i++ ))

            # If it's an alias, expand to the alias value and take its first word
            if [[ -n "''${aliases[$cmd]-}" ]]; then
              exp="''${aliases[$cmd]}"
              w=(''${(z)exp})
              cmd="''${w[1]}"
              continue
            fi

            break
          done

          print -r -- "$cmd"
        }

        _wezterm_prog_preexec() {
          emulate -L zsh
          local cmdline="$1"
          local -a words
          words=(''${(z)cmdline})
          local cmd="''${words[1]}"

          # Resolve aliases like vi/vim -> nvim
          cmd="$(_wezterm_resolve_cmd "$cmd")"

          __wezterm_set_user_var "WEZTERM_PROG" "$cmd"
        }

        add-zsh-hook preexec _wezterm_prog_preexec
      '';
    };
}
