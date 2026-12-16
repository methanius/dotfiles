# Rex (superlogical.com) — terminal multiplexer, on every NixOS host.
#
# Packaged from Superlogical's .deb as `pkgs.rex-terminal` (nixpkgs' `rex` is
# an unrelated Perl tool). Mirrors what `rex server install` does on Debian:
# the user socket is on for every account, and the main user lingers so the
# server and its sessions outlive logouts and are reachable over SSH from
# other machines (`rex -S <host>`).
#
# The WSL/hdave HM hosts keep the apt install from pkgs.superlogical.com:
# replacing it under a running server would end every session there.
#
# Bump: update version + hash from
# https://pkgs.superlogical.com/rex/apt/dists/stable/main/binary-{amd64,arm64}/Packages
{
  flake.dendritic.overlays = [
    (final: _prev: {
      rex-terminal = final.stdenv.mkDerivation rec {
        pname = "rex-terminal";
        version = "1.0.1";
        src =
          let
            debs = {
              x86_64-linux = {
                arch = "amd64";
                sha256 = "184bdd3c16baac8f9aa5b9624b129962ad3e9e6b717b13a6388be1ee07a13810";
              };
              aarch64-linux = {
                arch = "arm64";
                sha256 = "17e27134ab9568cac696ab0661597b4d7789d606fb035dc684b6e2d9e86f280a";
              };
            };
            deb = debs.${final.stdenv.hostPlatform.system};
          in
          final.fetchurl {
            url = "https://pkgs.superlogical.com/rex/apt/pool/main/r/rex/rex_${version}_${deb.arch}.deb";
            inherit (deb) sha256;
          };
        nativeBuildInputs = [
          final.dpkg
          final.autoPatchelfHook
        ];
        unpackCmd = "dpkg-deb -x $curSrc src";
        sourceRoot = "src";
        dontBuild = true;
        installPhase = ''
          runHook preInstall
          install -Dm755 usr/bin/rex $out/bin/rex
          ln -s rex $out/bin/rex-open
          mkdir -p $out/share $out/lib/systemd
          cp -r usr/share/terminfo $out/share/
          cp -r usr/lib/systemd/user $out/lib/systemd/
          substituteInPlace $out/lib/systemd/user/rex.service \
            --replace-fail /usr/bin/rex $out/bin/rex
          runHook postInstall
        '';
        meta = {
          description = "Rex, the multiplexer for all work";
          homepage = "https://superlogical.com";
          license = final.lib.licenses.unfree;
          mainProgram = "rex";
          platforms = [
            "x86_64-linux"
            "aarch64-linux"
          ];
        };
      };
    })
  ];

  flake.modules.nixos.base =
    { config, pkgs, ... }:
    {
      environment.systemPackages = [ pkgs.rex-terminal ];

      # Ship rex.socket/rex.service as user units, socket on for everyone.
      systemd.packages = [ pkgs.rex-terminal ];
      systemd.user.sockets.rex.wantedBy = [ "sockets.target" ];

      users.users.${config.my.user.name}.linger = true;
    };
}
