# Secrets via sops-nix: one file, contributing to both base roles.
#
# - Encrypted files live in ./secrets/, recipients are set in ./.sops.yaml.
# - NixOS hosts decrypt with their SSH host key (/etc/ssh/ssh_host_ed25519_key,
#   sops-nix's default when services.openssh is on) into /run/secrets.
# - HM users decrypt with their personal age key at
#   ~/.config/sops/age/keys.txt.
#
# A tool that needs a secret declares it next to itself, e.g. in its own
# module: `sops.secrets.tailscale_authkey.sopsFile = ../../secrets/optiplex.yaml;`
# and passes `config.sops.secrets.tailscale_authkey.path` to the service.
# Never builtins.readFile a secret path: that copies plaintext into the store.
{ inputs, ... }:
{
  flake.modules.nixos.base =
    { pkgs, ... }:
    {
      imports = [ inputs.sops-nix.nixosModules.sops ];

      environment.systemPackages = [
        pkgs.sops
        pkgs.ssh-to-age
      ];
    };

  flake.modules.homeManager.base =
    { config, pkgs, ... }:
    {
      imports = [ inputs.sops-nix.homeManagerModules.sops ];

      sops.age.keyFile = "${config.xdg.configHome}/sops/age/keys.txt";

      home.packages = [
        pkgs.sops
        pkgs.age
        pkgs.ssh-to-age
      ];
    };
}
