# Standalone Home-Manager configuration for the hdave host.
#
# Single source of truth for "who runs HM on hdave". The actual content lives
# in role/host modules under flake.modules.homeManager.{base,
# workstation-user, keyring, host-hdave} and is composed here.
{
  config,
  inputs,
  withSystem,
  ...
}:
{
  flake.homeConfigurations."cln@hdave" = withSystem "x86_64-linux" (
    { pkgs, ... }:
    inputs.home-manager.lib.homeManagerConfiguration {
      inherit pkgs;
      modules = [
        config.flake.modules.homeManager.base
        config.flake.modules.homeManager.workstation-user
        config.flake.modules.homeManager.keyring
        config.flake.modules.homeManager.host-hdave
      ];
    }
  );
}
