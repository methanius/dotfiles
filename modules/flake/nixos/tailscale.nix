# Tailscale — contributes to the server (optiplex, rpi) and workstation
# (laptop) roles.
#
# Joining the tailnet is a one-time manual step after the first switch:
#   sudo tailscale up
# then disable key expiry for the machine in the Tailscale admin console.
# (An auth key from sops could automate this later via
# services.tailscale.authKeyFile.)
let
  tailscale =
    { config, ... }:
    {
      services.tailscale = {
        enable = true;
        openFirewall = true; # UDP port for direct (non-relayed) connections
      };

      # Trust traffic arriving over the tailnet (SSH etc. from your devices).
      networking.firewall.trustedInterfaces = [ config.services.tailscale.interfaceName ];
    };
in
{
  flake.modules.nixos.server = tailscale;
  flake.modules.nixos.workstation = tailscale;
}
