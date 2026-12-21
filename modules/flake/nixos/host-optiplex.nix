# NixOS host: optiplex (Dell Optiplex, headless home-lab compute node).
#
# Hardware specifics live in
# modules/nixos/_hardware-configurations/optiplex.nix, copied from the
# machine's /etc/nixos/hardware-configuration.nix after the first install.
# Until that file exists, hosts/optiplex.nix doesn't define the host at all,
# so `nix flake check` stays green.
{
  flake.modules.nixos.host-optiplex =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    {
      imports = [ ../../nixos/_hardware-configurations/optiplex.nix ];

      networking.hostName = "optiplex";

      boot.loader.systemd-boot.enable = true;
      boot.loader.efi.canTouchEfiVariables = true;

      networking.networkmanager.enable = true;

      time.timeZone = "Europe/Copenhagen";
      i18n.defaultLocale = "en_GB.UTF-8";
      i18n.extraLocaleSettings = {
        LC_ADDRESS = "da_DK.UTF-8";
        LC_IDENTIFICATION = "da_DK.UTF-8";
        LC_MEASUREMENT = "da_DK.UTF-8";
        LC_MONETARY = "da_DK.UTF-8";
        LC_NAME = "da_DK.UTF-8";
        LC_NUMERIC = "da_DK.UTF-8";
        LC_PAPER = "da_DK.UTF-8";
        LC_TELEPHONE = "da_DK.UTF-8";
        LC_TIME = "da_DK.UTF-8";
      };
      console.keyMap = "us";

      # Swap: compressed RAM first (zram gets higher priority by default), and a
      # disk swapfile as a last resort for cold pages. Size in MiB; NixOS
      # creates the file. No swap partition, so both can change on rebuild.
      zramSwap.enable = true;
      swapDevices = [
        {
          device = "/var/lib/swapfile";
          size = 8192;
        }
      ];

      # Seagate Backup+ Hub 6 TB on USB: single-disk ZFS pool "tank" (photos,
      # immich later). Not in fileSystems, so boot doesn't wait or fail when
      # the drive is unplugged; zfs-import-tank imports it and zfs-mount
      # mounts its datasets at their mountpoint properties (/tank/...).
      # hostId is recorded in the pool on creation: never change it.
      boot.supportedFilesystems = [ "zfs" ];
      boot.zfs.extraPools = [ "tank" ];
      networking.hostId = "604d5900";
      # One disk can't self-heal, but a scrub finds rotten blocks so the file
      # can be restored from backup.
      services.zfs.autoScrub = {
        enable = true;
        interval = "monthly";
      };
      # Snapshots of the datasets whose com.sun:auto-snapshot is true: set on
      # tank below, so every dataset inherits it (opt one out with
      # com.sun:auto-snapshot=false). Without the property, the timers run but
      # snapshot nothing (as until 2026-12-21).
      services.zfs.autoSnapshot = {
        enable = true;
        frequent = 0;
        hourly = 24;
        daily = 14;
        weekly = 8;
        monthly = 12;
      };

      systemd.services.zfs-auto-snapshot-property = {
        description = "Opt pool tank into zfs-auto-snapshot";
        wantedBy = [ "zfs-mount.service" ];
        after = [ "zfs-import-tank.service" ];
        requires = [ "zfs-import-tank.service" ];
        serviceConfig = {
          Type = "oneshot";
          ExecStart = "${config.boot.zfs.package}/bin/zfs set com.sun:auto-snapshot=true tank";
        };
      };

      # ZED (ZFS event daemon) pushes pool errors, faults and scrub results to
      # ntfy topic optiplex_zfs as the write-only user zfs-writer (token in
      # secrets/home-lab.yaml, also given to ntfy by nixos/home-lab.nix).
      # zed.rc is sourced by every zedlet as root, so the token is read from
      # the sops file at send time instead of landing in the Nix store.
      services.zfs.zed.settings = {
        # ntfy runs on this host (placement in nixos/home-lab.nix), published
        # on the cable address: no dependency on the tunnel or internet.
        ZED_NTFY_URL = "http://10.42.0.1:8082";
        ZED_NTFY_TOPIC = "optiplex_zfs";
        ZED_NTFY_ACCESS_TOKEN = "$(cat ${config.sops.secrets.ntfy_zed_token.path})";
        # Also notify after healthy scrubs: a monthly sign that alerts work.
        ZED_NOTIFY_VERBOSE = true;
      };

      # Headless: manage over SSH with keys only.
      services.openssh = {
        enable = true;
        settings = {
          PasswordAuthentication = false;
          KbdInteractiveAuthentication = false;
          PermitRootLogin = "no";
        };
      };
      users.users.${config.my.user.name}.openssh.authorizedKeys.keys = [
        "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIH0fU7E/ZwcPfTm5uER8W3rR0HzPXSoDQOW17E+v+Tpf clausormann@wsl"
        "ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAABgQDCGwLaXZvF5v1kicqYbgblXhp5fqowe1B8BY/DWHnPCotrEtLqOf8Auw7aRZdD9Ds0sYDoc7s5rNorOX9qwnb1Nuw2/3g94pMTTwiA/W5RkbPK2aetXOu0YKWGoCp3PIaoVsq2l07GqkQOBaLPvswPWIljewwGoOqVKg1EhqDpy/OHgn0JHhI/jJe4DOlJ2J/79SBixEKFIUE38XVBhSM2Rm8nxPbHwks3uzP79eO40J9vNWzks7zXgHqAW21fYcEyrRNkSG2NfP2OtIZsj/uZBVTWRY4vH+ZwXqg3D3msJTNKBIa05wgFvIRynNWClgVgXX9oBE7HWedLRA54uSiQw0G4DFME8mTJ+Xqghmq2GKqrt/H5do2Lv+uqzpJPrweetst4N96+bpXZcxIIm4aKEnpnaqy2NDb0Ee+uno9Cn+gbNT9Iqce2ZSK82R8RsMRyFDyVOA/DulUEr8vgEEtbRnGdNaG4QD9GSKWxM6YBAmXmeWYOZXZ0GbCizCBO1lc= normann@normann-laptop"
      ];

      environment.systemPackages = with pkgs; [
        git
        jujutsu
        gnumake
      ];

      my.homeLab = {
        node = "optiplex";
        link.interface = "eno2"; # direct cable to the rpi
      };

      my.user.name = "normann";
      my.repoPath = "/home/normann/dotfiles";
      my.atuin.syncServer = "http://atuin.wibrand.dev";

      # Toolchains for nvim plugin builds (treesitter via gcc, blink.cmp via
      # cargo), forwarded into HM scope by modules/flake/hosts/optiplex.nix.
      my.editor.neovim.extraRuntimePackages = with pkgs; [
        gcc
        cargo
        rustc
        nodejs
        gnumake
        shellcheck
        clang-tools
        lua-language-server
        bash-language-server
      ];

      # Build aarch64 (the rpi's system and SD image) under qemu emulation.
      boot.binfmt.emulatedSystems = [ "aarch64-linux" ];

      # Installed from the NixOS 26.11 ISO.
      system.stateVersion = "26.11";
    };
}
