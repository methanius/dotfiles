# Home-lab stack, spread over the home-lab hosts (optiplex, rpi), as
# declarative Docker containers (virtualisation.oci-containers).
#
#   Cloudflare tunnel ──▶ traefik ──▶ landing-page (wibrand.dev)
#                                 ├──▶ ntfy        (ntfy.wibrand.dev)
#                                 ├──▶ atuin ──▶ db (atuin.wibrand.dev)
#                                 └──▶ immich      (immich.wibrand.dev; native
#                                                   service, nixos/immich.nix)
#
# Every home-lab host imports this module and sets `my.homeLab.node`; the
# `placement` table below decides which host runs which part. The hosts are
# joined by a direct ethernet cable (`links` below): each web service is
# published on its host's cable address only, where traefik reaches it from
# the other host (on its own host, traefik uses the docker network). So
# traffic between the parts never crosses the LAN or the internet, and
# nothing but traefik is exposed.
#
# The tunnel's ingress rules live in the Cloudflare dashboard and point at
# http://traefik, so traefik keeps that name on its host's docker network.
# Secrets come from secrets/home-lab.yaml, encrypted to every home-lab host.
#
# Moving a part to the other host (downtime is roughly the length of step 3):
#   1. Change its host in `placement`, and deploy the receiving host.
#      Moving the ingress: deploy it with `my.homeLab.tunnel.enable = false`
#      first, so it takes no Cloudflare traffic before it is ready.
#   2. Stop the part on the old host (`systemctl stop docker-home-lab-<name>`).
#   3. Copy its state: `pg_dumpall` from the old db into the new one for
#      atuin; ntfy's *.db files into <dataDir>/ntfy (ntfy stopped) for ntfy.
#   4. Deploy the old host (it drops the part); for the ingress, enable the
#      tunnel on the new host first.
let
  # Which host runs which part of the stack.
  placement = {
    ingress = "rpi"; # cloudflared tunnel + traefik
    atuin = "rpi"; # atuin sync server + its postgres
    ntfy = "optiplex";
    landing-page = "optiplex";
    # Not a container: nixos/immich.nix, imported by the optiplex only (its
    # media are on the optiplex's ZFS pool). Here just for traefik's route.
    immich = "optiplex";
  };

  # The direct cable between the hosts: each host's address on it.
  links = {
    optiplex = "10.42.0.1";
    rpi = "10.42.0.2";
  };

  # Web services traefik routes to: public name, and the port each is
  # published on, on its host's cable address.
  web = {
    landing-page = {
      domain = "wibrand.dev";
      port = 8081;
      containerPort = 80;
    };
    ntfy = {
      domain = "ntfy.wibrand.dev";
      port = 8082;
      containerPort = 80;
    };
    atuin = {
      domain = "atuin.wibrand.dev";
      port = 8888;
      containerPort = 8888;
    };
    # A native service: listens on the host itself, so traefik always goes
    # through the cable address (if traefik ever shares its host, also allow
    # the docker bridge in that host's firewall).
    immich = {
      domain = "immich.wibrand.dev";
      port = 2283;
      native = true;
    };
  };
in
{
  flake.modules.nixos.home-lab =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      cfg = config.my.homeLab;
      s = config.sops.placeholder;
      tpl = config.sops.templates;
      network = "home-lab";
      here = part: placement.${part} == cfg.node;
      address = links.${cfg.node};

      # Every container joins the host's shared network under a stable alias.
      onNetwork = alias: [
        "--network=${network}"
        "--network-alias=${alias}"
      ];

      # Publish a web service on this host's cable address only.
      publish = name: [ "${address}:${toString web.${name}.port}:${toString web.${name}.containerPort}" ];

      # Where traefik finds a web service: on its own host by network alias
      # (a container can't reach its host's published ports through the host
      # firewall), on the other host at that host's cable address.
      upstream =
        name: w:
        if here name && !(w.native or false) then
          "http://${name}:${toString w.containerPort}"
        else
          "http://${links.${placement.${name}}}:${toString w.port}";

      # traefik's routes: every web service.
      traefikRoutes = pkgs.writeText "traefik-home-lab.yml" (
        builtins.toJSON {
          http = {
            routers = lib.mapAttrs (name: w: {
              rule = "Host(`${w.domain}`)";
              entryPoints = [ "web" ];
              service = name;
            }) web;
            services = lib.mapAttrs (name: w: {
              loadBalancer.servers = [ { url = upstream name w; } ];
            }) web;
          };
        }
      );

      # Containers by the part of the stack they belong to.
      parts = {
        ingress = {
          home-lab-traefik = {
            image = "traefik:v3.6.1";
            cmd = [
              "--log.level=DEBUG"
              "--log.format=json"
              "--providers.file.filename=/etc/traefik/home-lab.yml"
              "--entryPoints.web.address=:80"
              # Default 60 s cuts off slow uploads (immich over mobile data).
              "--entryPoints.web.transport.respondingTimeouts.readTimeout=10m"
            ];
            volumes = [ "${traefikRoutes}:/etc/traefik/home-lab.yml:ro" ];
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
            dependsOn = [ "home-lab-traefik" ];
            extraOptions = onNetwork "tunnel";
          };
        };

        landing-page.home-lab-landing-page = {
          image = "ghcr.io/methanius/landing-page/landing-page:latest";
          login = {
            registry = "ghcr.io";
            username = "methanius";
            passwordFile = config.sops.secrets.ghcr_token.path;
          };
          ports = publish "landing-page";
          extraOptions = onNetwork "landing-page";
        };

        ntfy.home-lab-ntfy = {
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
          ports = publish "ntfy";
          extraOptions = onNetwork "ntfy" ++ [
            ''--health-cmd=wget -q --tries=1 http://127.0.0.1:80/v1/health -O - | grep -Eo '"healthy"\s*:\s*true' || exit 1''
            "--health-interval=60s"
            "--health-timeout=10s"
            "--health-retries=3"
            "--health-start-period=40s"
          ];
        };

        atuin = {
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
            ports = publish "atuin";
            extraOptions = onNetwork "atuin";
          };
        };
      };

      containers = lib.mergeAttrsList (lib.attrValues (lib.filterAttrs (part: _: here part) parts));

      # State directories, by part.
      dirs = {
        ntfy = [ "d ${cfg.dataDir}/ntfy 0750 root root -" ];
        # The images drop root: postgres runs as 999, atuin as 1000.
        atuin = [
          "d ${cfg.dataDir}/postgres 0700 999 999 -"
          "d ${cfg.dataDir}/atuin-config 0755 1000 1000 -"
        ];
      };
    in
    {
      options.my.homeLab = {
        node = lib.mkOption {
          type = lib.types.enum (lib.attrNames links);
          description = "Which home-lab host this is: picks its parts from the placement table.";
        };

        link.interface = lib.mkOption {
          type = lib.types.str;
          description = "Network interface of the direct cable to the other home-lab host.";
        };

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
            Run the Cloudflare tunnel connector on the ingress host, i.e. take
            the public traffic. Two connectors at once share the traffic between
            them, so keep it off on an ingress host that is being brought up
            next to the live one.
          '';
        };
      };

      config = {
        # The cable: a fixed address, set at boot whether or not the cable is
        # plugged in, so containers can always publish on it. NetworkManager
        # keeps its hands off.
        networking.networkmanager.unmanaged = [ cfg.link.interface ];
        networking.interfaces.${cfg.link.interface}.ipv4.addresses = [
          {
            inherit address;
            prefixLength = 24;
          }
        ];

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
              "ntfy_zed_token"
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
          "home-lab/ntfy.env" = {
            content = ''
              NTFY_AUTH_USERS=${s.ntfy_auth_users}
              NTFY_AUTH_ACCESS=${s.ntfy_auth_access}
              NTFY_AUTH_TOKENS=zfs-writer:${s.ntfy_zed_token}:zed
            '';
            # docker reads --env-file only at start: pick up changed users,
            # ACLs and tokens on switch.
            restartUnits = lib.optional (here "ntfy") "docker-home-lab-ntfy.service";
          };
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
        ]
        ++ lib.concatLists (lib.attrValues (lib.filterAttrs (part: _: here part) dirs));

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
        # Every container needs the network, and the cable address it
        # publishes on, before `docker run`.
        // lib.mapAttrs' (
          name: _:
          lib.nameValuePair "docker-${name}" {
            after = [
              "docker-network-home-lab.service"
              "network-addresses-${cfg.link.interface}.service"
            ];
            requires = [ "docker-network-home-lab.service" ];
            wants = [ "network-addresses-${cfg.link.interface}.service" ];
          }
        ) containers;
      };
    };
}
