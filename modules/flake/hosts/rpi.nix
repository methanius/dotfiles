# NixOS configuration for the Raspberry Pi 4 ("rpi", hostname raspberrypi):
# headless home-lab node booting from a USB SSD.
#
# Built on the optiplex (aarch64 via binfmt emulation). First install is the
# SD image of this same configuration written to the SSD:
#   nix build .#nixosConfigurations.rpi.config.system.build.sdImage
# Afterwards: nixos-rebuild switch --flake .#rpi --target-host claus@raspberrypi --sudo
{
  config,
  inputs,
  lib,
  withSystem,
  ...
}:
let
  hmBase = config.flake.modules.homeManager.base;
in
{
  flake.nixosConfigurations.rpi = withSystem "aarch64-linux" (
    { pkgs, ... }:
    inputs.nixpkgs.lib.nixosSystem {
      system = "aarch64-linux";
      modules = [
        { nixpkgs.pkgs = pkgs; }

        config.flake.modules.nixos.base
        config.flake.modules.nixos.server
        config.flake.modules.nixos.host-rpi
        # Its share of the home-lab (see placement in nixos/home-lab.nix);
        # the scrapers move between hosts with this line.
        config.flake.modules.nixos.home-lab
        config.flake.modules.nixos.manga-scrapers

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
                {
                  # Headless: no font config (it would pull an uncached build).
                  fonts.fontconfig.enable = lib.mkForce false;
                  my.repoPath = config.my.repoPath;
                  my.atuin.syncServer = config.my.atuin.syncServer;
                }
              ];
            };
          }
        )
      ];
    }
  );
}
