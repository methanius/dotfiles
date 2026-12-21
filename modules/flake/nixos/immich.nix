# Immich (photo and video library) on the optiplex, natively (NixOS module,
# not a container): server, machine learning, postgres + vectorchord, redis.
#
# Media (originals, thumbnails, transcodes, immich's daily DB dumps) live on
# the ZFS dataset tank/photos (USB HDD, see nixos/host-optiplex.nix), which is
# snapshotted; postgres itself stays on the NVMe.
#
# Reached two ways:
#   - https://immich.wibrand.dev: Cloudflare tunnel → traefik on the ingress
#     host → this host's cable address (route in nixos/home-lab.nix). Cloudflare
#     refuses request bodies over 100 MB, so big videos can't be uploaded here.
#   - http://192.168.1.10:2283 on the home Wi-Fi, and http://optiplex:2283
#     over Tailscale: no upload limit. The phone app switches to the LAN
#     address on the home network.
{
  flake.modules.nixos.immich =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      media = "/tank/photos";
      port = 2283;
    in
    {
      services.immich = {
        enable = true;
        host = "0.0.0.0"; # firewall below limits it to the cable and the tailnet
        inherit port;
        mediaLocation = media;
        # Quick Sync (UHD 630) for transcoding; turn it on in the admin UI under
        # Video Transcoding → Hardware Acceleration (QSV or VAAPI).
        accelerationDevices = [ "/dev/dri/renderD128" ];
        environment = {
          # traefik on the rpi, so client IPs in logs are the real ones.
          IMMICH_TRUSTED_PROXIES = "10.42.0.2";
          LIBVA_DRIVER_NAME = "iHD";
        };
        # settings stay null: everything is configured in the web UI.
      };

      hardware.graphics = {
        enable = true;
        extraPackages = [ pkgs.intel-media-driver ];
      };

      # traefik (on the rpi) reaches immich over the cable.
      networking.firewall.interfaces.${config.my.homeLab.link.interface}.allowedTCPPorts = [ port ];
      # Home Wi-Fi: phones upload directly at home (no Cloudflare 100 MB cap).
      # Fixed address 192.168.1.10 (below the ISP-locked Beacon's DHCP pool
      # .64-.253), added next to the DHCP one in the Wi-Fi's NetworkManager
      # profile by hand (not managed by Nix):
      #   nmcli connection modify <wifi> +ipv4.addresses 192.168.1.10/24
      networking.firewall.interfaces.wlo1.allowedTCPPorts = [ port ];

      # Never start on an unmounted /tank/photos (USB drive missing, pool not
      # imported): immich would fill the root fs's empty directory instead.
      systemd.services.immich-server = {
        requires = [ "zfs-mount.service" ];
        after = [ "zfs-mount.service" ];
        unitConfig.AssertPathIsMountPoint = media;
      };
    };
}
