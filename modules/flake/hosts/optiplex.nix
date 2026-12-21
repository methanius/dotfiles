# NixOS configuration for the Dell Optiplex ("optiplex"): headless home-lab
# compute node. Same shape as hosts/nixos.nix, but with the server role
# instead of workstation, and only the editor (not the desktop) on the HM side.
#
# Defined only once the machine's hardware config is committed at
# modules/nixos/_hardware-configurations/optiplex.nix (copy it from
# /etc/nixos/hardware-configuration.nix on the Optiplex).
{
  config,
  inputs,
  lib,
  withSystem,
  ...
}:
let
  hasHardware = builtins.pathExists ../../nixos/_hardware-configurations/optiplex.nix;
  hmBase = config.flake.modules.homeManager.base;
  hmDev = config.flake.modules.homeManager.dev;
  hmEditor = config.flake.modules.homeManager.editor;
in
{
  flake.nixosConfigurations = lib.optionalAttrs hasHardware {
    optiplex = withSystem "x86_64-linux" (
      { pkgs, ... }:
      inputs.nixpkgs.lib.nixosSystem {
        system = "x86_64-linux";
        modules = [
          { nixpkgs.pkgs = pkgs; }

          config.flake.modules.nixos.base
          config.flake.modules.nixos.server
          config.flake.modules.nixos.host-optiplex
          # Not movable: its media are on this host's ZFS pool.
          config.flake.modules.nixos.immich
          config.flake.modules.nixos.immich-backup
          # Its share of the home-lab (see placement in nixos/home-lab.nix).
          config.flake.modules.nixos.home-lab

          inputs.home-manager.nixosModules.home-manager
          (
            { config, ... }:
            {
              home-manager = {
                useGlobalPkgs = true;
                useUserPackages = true;
                backupFileExtension = "hm-backup";
                users.${config.my.user.name}.imports = [
                  hmBase
                  hmDev
                  hmEditor
                  {
                    my.repoPath = config.my.repoPath;
                    my.editor.neovim.extraRuntimePackages = config.my.editor.neovim.extraRuntimePackages;
                    my.atuin.syncServer = config.my.atuin.syncServer;
                  }
                ];
              };
            }
          )
        ];
      }
    );
  };
}
