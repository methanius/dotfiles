# perSystem.devShells.default — entered via direnv (`use flake` in .envrc).
# Provides the nix tooling the neovim config expects when editing this repo:
# nixd as LSP (configured in config/nvim/lua/lsp/servers.lua) and nixfmt,
# which nixd shells out to for formatting. nixfmt-tree is the same tool
# `nix fmt` runs, for formatting the whole tree from the shell.
{
  perSystem =
    { pkgs, ... }:
    {
      devShells.default = pkgs.mkShellNoCC {
        packages = with pkgs; [
          nixd
          nixfmt
          nixfmt-tree
        ];
      };
    };
}
