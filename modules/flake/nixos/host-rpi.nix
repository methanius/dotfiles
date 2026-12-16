# NixOS host: rpi (Raspberry Pi 4 Model B, 4 GB), booting from a USB SSD.
#
# The SD-image module makes system.build.sdImage: FIRMWARE (Pi firmware +
# U-Boot) and NIXOS_SD (root, grown to the whole disk on first boot)
# partitions. Written to the SSD, the Pi EEPROM boots it with
# BOOT_ORDER=0xf14 (USB first, then SD).
#
# Kept from the Debian install so nothing downstream notices the reinstall:
# /etc/ssh/ssh_host_* (sops recipient, known_hosts) and /var/lib/tailscale
# (tailnet identity and IP). They are copied onto the image before first boot.
{ inputs, ... }:
{
  flake.modules.nixos.host-rpi =
    {
      config,
      lib,
      pkgs,
      modulesPath,
      ...
    }:
    {
      imports = [
        inputs.nixos-hardware.nixosModules.raspberry-pi-4
        "${modulesPath}/installer/sd-card/sd-image-aarch64.nix"
      ];

      networking.hostName = "raspberrypi";

      # nixos-hardware's firmware module fills the SD image's FIRMWARE
      # partition (replacing the stock aarch64 image's own setup); U-Boot must
      # be asked for explicitly, or config.txt has no kernel and the Pi stops
      # at the "kernel not found" LED code (7 blinks).
      hardware.raspberry-pi.firmware.uboot.enable = true;
      # Boot the mainline kernel with its own mainline device trees (FDTDIR in
      # extlinux.conf), like the stock aarch64 image. nixos-hardware's default
      # with U-Boot hands it the vendor DT, written for the downstream kernel;
      # config.txt dtoverlays don't apply then (none needed headless).
      boot.loader.generic-extlinux-compatible.useGenerationDeviceTree = true;

      # Mainline LTS kernel instead of nixos-hardware's downstream one: it is in
      # cache.nixos.org, the downstream kernel would compile under emulation.
      boot.kernelPackages = pkgs.linuxPackages;
      # Root is on USB: the VL805 controller (pcie-brcmstb, reset-raspberrypi
      # from nixos-hardware) plus USB storage, with or without UAS.
      boot.initrd.availableKernelModules = [
        "xhci_pci"
        "usb_storage"
        "uas"
      ];
      boot.kernelParams = [
        "cfg80211.ieee80211_regdom=DK"
        # The SSD's USB-SATA enclosure (A-DATA 125f:0583) drops writes under UAS
        # on the Pi 4 (device resets, corrupted blocks): use plain usb-storage.
        "usb-storage.quirks=125f:0583:u"
      ];
      # The installer profile behind the SD image wants ZFS; this kernel doesn't need it.
      boot.supportedFilesystems.zfs = lib.mkForce false;

      # WiFi only (no ethernet cable). Credentials from sops.
      networking.networkmanager = {
        enable = true;
        ensureProfiles = {
          environmentFiles = [ config.sops.templates."wifi.env".path ];
          profiles.home-wifi = {
            connection = {
              id = "home-wifi";
              type = "wifi";
              autoconnect = true;
            };
            wifi = {
              ssid = "$WIFI_SSID";
              mode = "infrastructure";
            };
            wifi-security = {
              key-mgmt = "wpa-psk";
              psk = "$WIFI_PSK";
            };
            ipv4.method = "auto";
            ipv6.method = "auto";
          };
        };
      };
      sops.secrets = lib.genAttrs [ "wifi_ssid" "wifi_psk" ] (_: {
        sopsFile = ../../../secrets/rpi.yaml;
      });
      sops.templates."wifi.env".content = ''
        WIFI_SSID=${config.sops.placeholder.wifi_ssid}
        WIFI_PSK=${config.sops.placeholder.wifi_psk}
      '';

      time.timeZone = "Europe/Copenhagen";
      i18n.defaultLocale = "en_GB.UTF-8";
      console.keyMap = "us";

      zramSwap.enable = true;

      services.openssh = {
        enable = true;
        settings = {
          PasswordAuthentication = false;
          KbdInteractiveAuthentication = false;
          PermitRootLogin = "no";
        };
      };
      # Same keys as the Debian install's ~/.ssh/authorized_keys.
      users.users.${config.my.user.name}.openssh.authorizedKeys.keys = [
        "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIKovghC4cCaebwkd4Z++n/XEBsPS6Ofe15vCokXL9M0c claus@ClausNM--laptop"
        "ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAABgQCgtSYff1TmB9HtxkoY5rXAfBo4DXuZ9I4vvzi7fnUB9cITnQB8KnWuahfdX13TY3Cn04Kke2AJXqx7mhZxcLGKXjGyB90GQ0sH3RqK89PG5wfBFlBvNt1eFa6AMP3zkbJpLQWp0NaKeeuccLoiEgiN+76kZZNabVjVEl+c9LbtTJzNgg3OiOnpoTKERwgkqjycWHchtKpNrGvI2RoJfnO4EpArGytu7a0iqw0eDTowX+Ni68Vray1BFyIzPftgCt4DTPIk2Qpeafg4ORvxrWilHogk69RGGC+z3o7TpF6vMypXLVhFhIMzfo733AaNVuS0mMiCZWrjZdTLyQY+Zpl/eMx0QRJMex023Dk9C8euTuFaVEPhwG5SvFzHvP1XJAgIp6TKJBDLPJ6cCQSzDwb4W8DRsT98gOi56kxu/52RQTV1SxSk2ywXFYiYKykJNC/yoC6jukYG+TzGfJ0b0xCyjADS0x7dHZz1bQD1vVLJsbloeR9bMSaRHCEpUSTuG58= claus@ClausNM--laptop"
        "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIKovghC4cCaebwkd4Z++n/XEBsPS6Ofe15vCokXL9M0c claus@ClausNM--laptop"
        "ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAABgQCgtSYff1TmB9HtxkoY5rXAfBo4DXuZ9I4vvzi7fnUB9cITnQB8KnWuahfdX13TY3Cn04Kke2AJXqx7mhZxcLGKXjGyB90GQ0sH3RqK89PG5wfBFlBvNt1eFa6AMP3zkbJpLQWp0NaKeeuccLoiEgiN+76kZZNabVjVEl+c9LbtTJzNgg3OiOnpoTKERwgkqjycWHchtKpNrGvI2RoJfnO4EpArGytu7a0iqw0eDTowX+Ni68Vray1BFyIzPftgCt4DTPIk2Qpeafg4ORvxrWilHogk69RGGC+z3o7TpF6vMypXLVhFhIMzfo733AaNVuS0mMiCZWrjZdTLyQY+Zpl/eMx0QRJMex023Dk9C8euTuFaVEPhwG5SvFzHvP1XJAgIp6TKJBDLPJ6cCQSzDwb4W8DRsT98gOi56kxu/52RQTV1SxSk2ywXFYiYKykJNC/yoC6jukYG+TzGfJ0b0xCyjADS0x7dHZz1bQD1vVLJsbloeR9bMSaRHCEpUSTuG58= claus@ClausNM--laptop"
        "ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAABgQCteNdt588yfw40EGdvcYhaiAjLopYRkvicfambpObY4CI7iA101FoB6Sg+swSxBHbgpfvDQpdIS3lkvJBvGnNqxlCtKSIEys5d9lTillTDA5bf9pSwYoTfftgU+iACNTbRm4f2vincc93fH73dSmFH80IV0ngu65ZWZKYoh41Ql5T57V+OJQngZeJ5+tZetx6Y/d0NO73MDEM257lXTqObAXuKNnoGp0pojC8qQ7jMkvdZkYSwclAtRZQ7T+n0vXMyEIybWGIHsu3LxOzAAIurK09Bme6w8N9k7Kwmx5VAEKYPE4Revau1GmE8NTTeq97H8zIkA6IOSpq55HQqba1J7DntfZ0/B1GhPESQub2fia7lpAUWqTAWEY1g4r9S+dF/hsFfgcSdI7vGv20YBLUfqYNMjrwL4CVcx6c08XLjJulJFobrYGnmA/zXQucwfJueZYWv2x7AjXd8O8ull++dV3jGhyejca3m14FFzlyyg8xv2cRio8MUfCu4BSmcs00= root@ClausNM--laptop"
        "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIH0fU7E/ZwcPfTm5uER8W3rR0HzPXSoDQOW17E+v+Tpf clausormann@MFT-GM0PXQBY"
        # The optiplex, for moving home-lab state between the hosts.
        "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAILw1JpnbAo5AfMJVMbvrpx61zVWyDkmgwz85T1fDQW9I normann@optiplex"
      ];
      # As on the Debian install: passwordless sudo, so remote
      # nixos-rebuild --target-host works without a password prompt.
      security.sudo.wheelNeedsPassword = false;

      environment.systemPackages = with pkgs; [
        git
        jujutsu
        raspberrypi-eeprom
      ];

      my.homeLab = {
        node = "rpi";
        link.interface = "end0"; # direct cable to the optiplex
        # Off until the cutover from the optiplex (started by hand then).
        tunnel.enable = false;
      };

      my.user.name = "claus";
      my.repoPath = "/home/claus/dotfiles";
      my.atuin.syncServer = "http://atuin.wibrand.dev";

      system.stateVersion = "26.11";
    };
}
