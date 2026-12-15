# Home-lab stack: the services that ran from ~/home-lab/compose.yaml on the
# rpi, as declarative Docker containers (virtualisation.oci-containers).
#
#   Cloudflare tunnel ──▶ traefik ──▶ landing-page (wibrand.dev)
#                                 ├──▶ ntfy        (ntfy.wibrand.dev)
#                                 └──▶ atuin ──▶ db (atuin.wibrand.dev)
#
# The tunnel's ingress rules live in the Cloudflare dashboard and point at
# http://traefik, so traefik keeps that name on the home-lab network.
#
# Host-agnostic on purpose: a host opts in by importing
# `config.flake.modules.nixos.home-lab`, and moving the stack is moving that
# import (plus the data under my.homeLab.dataDir, see "Moving hosts" below).
# Secrets come from secrets/home-lab.yaml, encrypted to every candidate host.
#
# Moving hosts (old → new), downtime is roughly the length of step 3:
#   1. Deploy the new host with `my.homeLab.tunnel.enable = false`: the stack
#      starts without taking any Cloudflare traffic.
#   2. Stop the old stack (on NixOS: drop the import, or set autoStart off).
#   3. Copy the state: `pg_dumpall` from the old db into the new one, and
#      ntfy's *.db files into <dataDir>/ntfy (with ntfy stopped).
#   4. Enable the tunnel on the new host and switch.
{
  flake.modules.nixos.home-lab =
    {
      config,
      lib,
      ...
    }:
    let
      cfg = config.my.homeLab;
      s = config.sops.placeholder;
      tpl = config.sops.templates;
      network = "home-lab";

      # Every container joins the shared network under a stable DNS alias.
      onNetwork = alias: [
        "--network=${network}"
        "--network-alias=${alias}"
      ];

      containers = {
        home-lab-traefik = {
          image = "traefik:v3.6.1";
          cmd = [
            "--log.level=DEBUG"
            "--log.format=json"
            "--providers.docker=true"
            "--providers.docker.exposedbydefault=false"
            "--providers.docker.network=${network}"
            "--entryPoints.web.address=:80"
          ];
          volumes = [ "/var/run/docker.sock:/var/run/docker.sock:ro" ];
          ports = [ "80:80" ];
          extraOptions = onNetwork "traefik";
        };

        home-lab-tunnel = {
          image = "cloudflare/cloudflared:latest";
          autoStart = cfg.tunnel.enable;
          # Token comes from TUNNEL_TOKEN, so it never shows in `ps` or the unit.
          cmd = [
            "tunnel"
            "--no-autoupdate"
            "run"
          ];
          environmentFiles = [ tpl."home-lab/tunnel.env".path ];
          labels."traefik.enable" = "false";
          dependsOn = [ "home-lab-traefik" ];
          extraOptions = onNetwork "tunnel";
        };

        home-lab-landing-page = {
          image = "ghcr.io/methanius/landing-page/landing-page:latest";
          login = {
            registry = "ghcr.io";
            username = "methanius";
            passwordFile = config.sops.secrets.ghcr_token.path;
          };
          labels = {
            "traefik.enable" = "true";
            "traefik.http.routers.landing-page.rule" = "Host(`wibrand.dev`)";
            "traefik.http.routers.landing-page.entrypoints" = "web";
            "traefik.http.services.landing-page.loadbalancer.server.port" = "80";
          };
          extraOptions = onNetwork "landing-page";
        };

        home-lab-ntfy = {
          image = "binwiederhier/ntfy";
          cmd = [ "serve" ];
          volumes = [ "${cfg.dataDir}/ntfy:/var/lib/ntfy" ];
          environment = {
            TZ = "Europe/Copenhagen";
            NTFY_CACHE_FILE = "/var/lib/ntfy/cache.db";
            NTFY_AUTH_FILE = "/var/lib/ntfy/auth.db";
            NTFY_AUTH_DEFAULT_ACCESS = "deny-all";
            NTFY_BEHIND_PROXY = "true";
            ALLOW_PUBLISH_IPS = "127.0.0.1,192.168.0.0/16,10.0.0.0/8,172.16.0.0/12,100.64.0.0/10";
            NTFY_BASE_URL = "https://ntfy.wibrand.dev";
          };
          environmentFiles = [ tpl."home-lab/ntfy.env".path ];
          labels = {
            "traefik.enable" = "true";
            "traefik.http.routers.ntfy.rule" = "Host(`ntfy.wibrand.dev`)";
            "traefik.http.routers.ntfy.entrypoints" = "web";
            "traefik.http.services.ntfy.loadbalancer.server.port" = "80";
          };
          extraOptions = onNetwork "ntfy" ++ [
            ''--health-cmd=wget -q --tries=1 http://127.0.0.1:80/v1/health -O - | grep -Eo '"healthy"\s*:\s*true' || exit 1''
            "--health-interval=60s"
            "--health-timeout=10s"
            "--health-retries=3"
            "--health-start-period=40s"
          ];
        };

        home-lab-db = {
          image = "postgres:18";
          # Don't remove: atuin's history lives here.
          volumes = [ "${cfg.dataDir}/postgres:/var/lib/postgresql" ];
          environmentFiles = [ tpl."home-lab/db.env".path ];
          extraOptions = onNetwork "db";
        };

        home-lab-atuin = {
          image = "ghcr.io/atuinsh/atuin:18.24.2-1";
          cmd = [ "start" ];
          volumes = [ "${cfg.dataDir}/atuin-config:/config" ];
          environment = {
            ATUIN_HOST = "0.0.0.0";
            ATUIN_OPEN_REGISTRATION = "true";
            RUST_LOG = "info,atuin_server=debug";
          };
          environmentFiles = [ tpl."home-lab/atuin.env".path ];
          dependsOn = [ "home-lab-db" ];
          labels = {
            "traefik.enable" = "true";
            "traefik.http.routers.atuin.rule" = "Host(`atuin.wibrand.dev`)";
            "traefik.http.routers.atuin.entrypoints" = "web";
            "traefik.http.services.atuin.loadbalancer.server.port" = "8888";
          };
          extraOptions = onNetwork "atuin";
        };
      };
    in
    {
      options.my.homeLab = {
        dataDir = lib.mkOption {
          type = lib.types.str;
          default = "/var/lib/home-lab";
          description = "Persistent state of the stack (postgres, ntfy, atuin config).";
        };

        secretsFile = lib.mkOption {
          type = lib.types.path;
          default = ../../../secrets/home-lab.yaml;
          description = "sops file with the stack's secrets.";
        };

        tunnel.enable = lib.mkOption {
          type = lib.types.bool;
          default = true;
          description = ''
            Run the Cloudflare tunnel connector, i.e. take the public traffic.
            Two hosts running it at once share the traffic between them, so keep
            it off on a host that is being brought up next to the live one.
          '';
        };
      };

      config = {
        virtualisation.docker = {
          enable = true;
          autoPrune.enable = true;
        };
        virtualisation.oci-containers.backend = "docker";

        sops.secrets =
          lib.genAttrs
            [
              "cloudflared_tunnel_token"
              "ntfy_auth_users"
              "ntfy_auth_access"
              "atuin_db_name"
              "atuin_db_username"
              "atuin_db_password"
              "ghcr_token"
            ]
            (_: {
              sopsFile = cfg.secretsFile;
            });

        # docker --env-file takes values literally (no quoting, no $ expansion),
        # so bcrypt hashes in NTFY_AUTH_USERS go in as-is.
        sops.templates = {
          "home-lab/tunnel.env".content = ''
            TUNNEL_TOKEN=${s.cloudflared_tunnel_token}
          '';
          "home-lab/ntfy.env".content = ''
            NTFY_AUTH_USERS=${s.ntfy_auth_users}
            NTFY_AUTH_ACCESS=${s.ntfy_auth_access}
          '';
          "home-lab/db.env".content = ''
            POSTGRES_USER=${s.atuin_db_username}
            POSTGRES_PASSWORD=${s.atuin_db_password}
            POSTGRES_DB=${s.atuin_db_name}
          '';
          "home-lab/atuin.env".content = ''
            ATUIN_DB_URI=postgres://${s.atuin_db_username}:${s.atuin_db_password}@db/${s.atuin_db_name}
          '';
        };

        systemd.tmpfiles.rules = [
          "d ${cfg.dataDir} 0750 root root -"
          # The images drop root: postgres runs as 999, atuin as 1000.
          "d ${cfg.dataDir}/postgres 0700 999 999 -"
          "d ${cfg.dataDir}/ntfy 0750 root root -"
          "d ${cfg.dataDir}/atuin-config 0755 1000 1000 -"
        ];

        virtualisation.oci-containers.containers = containers;

        systemd.services = {
          docker-network-home-lab = {
            description = "Docker network for the home-lab stack";
            after = [ "docker.service" ];
            requires = [ "docker.service" ];
            serviceConfig = {
              Type = "oneshot";
              RemainAfterExit = true;
            };
            path = [ config.virtualisation.docker.package ];
            script = ''
              docker network inspect ${network} >/dev/null 2>&1 \
                || docker network create --driver bridge --attachable ${network}
            '';
          };
        }
        # Every container needs the network to exist before `docker run`.
        // lib.mapAttrs' (
          name: _:
          lib.nameValuePair "docker-${name}" {
            after = [ "docker-network-home-lab.service" ];
            requires = [ "docker-network-home-lab.service" ];
          }
        ) containers;
      };
    };
}
