# Keyring — keyring role contribution.
#
# Secret Service for the standalone HM hosts (WSL, hdave): gnome-keyring
# (secrets component only) + libsecret, and GCX_KEYCHAIN=off so gcx
# doesn't try to use the OS keychain. Imported by hosts/{hdave,wsl}.nix.
{
  flake.modules.homeManager.keyring =
    { pkgs, ... }:
    {
      home.sessionVariables = {
        GCX_KEYCHAIN = "off";
      };

      services.gnome-keyring = {
        enable = true;
        components = [ "secrets" ];
      };

      home.packages = with pkgs; [
        gnome-keyring
        libsecret
      ];
    };
}
