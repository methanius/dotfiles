# Home-Manager host: hdave.
#
# Per-host bits for the hdave workstation. Mirrors host-wsl.nix (generic
# Linux target, same nvim runtime packages) with hdave's identity and
# repo path.
#
# Pairs with modules/flake/hosts/hdave.nix which builds the actual
# homeConfiguration entry from base + workstation-user + this host module.
{
  flake.modules.homeManager.host-hdave =
    { pkgs, ... }:
    {
      home = {
        username = "cln";
        homeDirectory = "/home/cln";
      };

      my.repoPath = "/home/cln/dotfiles";

      # Same as WSL: prebuilt plugin binaries can link against system glibc
      # on a generic Linux host, unlike NixOS where the
      # wrapped nvim's PATH must carry gcc/cargo/etc. for plugin builds.
      my.editor.neovim.extraRuntimePackages = with pkgs; [
        nodejs
        bash-language-server
        clang-tools
        lua-language-server
      ];

      targets.genericLinux.enable = true;
    };
}
