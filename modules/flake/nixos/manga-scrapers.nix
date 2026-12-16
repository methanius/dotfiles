# Manga scrapers: fanfox RSS feeds → ntfy push, on a timer (was the rpi's
# user crontab). One systemd timer + service per feed, so each feed's last
# run and errors show up on their own in `systemctl list-timers` / journalctl.
#
# Host-agnostic like the home-lab role: import
# `config.flake.modules.nixos.manga-scrapers` on the host that should run
# them. The "seen chapters" DB is /var/lib/manga-scrapers/manga_updates.db:
# copy it along when moving hosts, or the first run re-notifies every
# chapter still in the feeds.
#
# The package is built from the private methanius/manga-scrapers repo (the
# `manga-scrapers` flake input), so the machine that evaluates the flake
# needs SSH access to it on GitHub.
{ inputs, ... }:
{
  flake.dendritic.overlays = [
    (final: _prev: {
      fanfox-rss-scraper = final.rustPlatform.buildRustPackage {
        pname = "fanfox-rss-scraper";
        version = "0.1.0";
        src = inputs.manga-scrapers;
        cargoLock.lockFile = "${inputs.manga-scrapers}/Cargo.lock";
        # rusqlite links the system libsqlite3.
        nativeBuildInputs = [ final.pkg-config ];
        buildInputs = [ final.sqlite ];
        meta.mainProgram = "fanfox-rss-scraper";
      };
    })
  ];

  flake.modules.nixos.manga-scrapers =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      cfg = config.my.mangaScrapers;
      s = config.sops.placeholder;
    in
    {
      options.my.mangaScrapers = {
        feeds = lib.mkOption {
          type = lib.types.attrsOf lib.types.str;
          default = {
            one-piece = "https://fanfox.net/rss/one_piece_1.xml";
            onepunch-man = "https://fanfox.net/rss/onepunch_man_1.xml";
            d-gray-man = "https://fanfox.net/rss/d_gray_man_1.xml";
          };
          description = "Fanfox RSS feeds to watch, by unit name.";
        };

        onCalendar = lib.mkOption {
          type = lib.types.str;
          default = "*-*-* 06,12,16:00:00";
          description = "systemd OnCalendar for every feed (host time zone).";
        };

        secretsFile = lib.mkOption {
          type = lib.types.path;
          default = ../../../secrets/home-lab.yaml;
          description = "sops file with the fanfox_* secrets.";
        };
      };

      config = {
        users.users.manga-scrapers = {
          isSystemUser = true;
          group = "manga-scrapers";
        };
        users.groups.manga-scrapers = { };

        sops.secrets =
          lib.genAttrs
            [
              "fanfox_basic_auth_user"
              "fanfox_basic_auth_password"
              "fanfox_notifier_url"
            ]
            (_: {
              sopsFile = cfg.secretsFile;
            });

        sops.templates."manga-scrapers.env" = {
          owner = "manga-scrapers";
          content = ''
            FANFOX_BASIC_AUTH_USER=${s.fanfox_basic_auth_user}
            FANFOX_BASIC_AUTH_PASSWORD=${s.fanfox_basic_auth_password}
            FANFOX_SCRAPER_NOTIFIER_URL=${s.fanfox_notifier_url}
          '';
        };

        systemd.services = lib.mapAttrs' (
          name: url:
          lib.nameValuePair "manga-scraper-${name}" {
            description = "Fanfox RSS scraper: ${name}";
            wants = [ "network-online.target" ];
            after = [ "network-online.target" ];
            environment.FANFOX_SCRAPER_DB_DIR = "/var/lib/manga-scrapers";
            serviceConfig = {
              Type = "oneshot";
              User = "manga-scrapers";
              Group = "manga-scrapers";
              StateDirectory = "manga-scrapers";
              EnvironmentFile = config.sops.templates."manga-scrapers.env".path;
              # All feeds fire at once and share one sqlite DB: take turns.
              ExecStart = "${pkgs.util-linux}/bin/flock /var/lib/manga-scrapers/.lock ${lib.getExe pkgs.fanfox-rss-scraper} --rss-feed ${url}";
              ProtectSystem = "strict";
              ProtectHome = true;
              PrivateTmp = true;
              NoNewPrivileges = true;
            };
          }
        ) cfg.feeds;

        systemd.timers = lib.mapAttrs' (
          name: _:
          lib.nameValuePair "manga-scraper-${name}" {
            wantedBy = [ "timers.target" ];
            timerConfig = {
              OnCalendar = cfg.onCalendar;
              Persistent = true; # catch up on runs missed while down
            };
          }
        ) cfg.feeds;
      };
    };
}
