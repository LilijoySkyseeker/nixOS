{ config, ... }:
let
  vars = config.flake.vars;
in
{
  flake.modules.nixos.immich =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    {

      # version-exact so a bump re-breaks the build instead of silently
      # inheriting the exemption
      nixpkgs.config.permittedInsecurePackages = [ "immich-2.7.5" ];

      services.immich = {
        enable = true;
        # bind broad, restrict at the firewall below; openFirewall would also
        # open homelab's public IPv6 LAN address
        host = "0.0.0.0";
        # on jellyfin's zdata/storage/storage dataset (zrepl + restic backed)
        mediaLocation = "/storage/immich";
      };

      # exiftool 13.20 to 13.67 evals Perl from a crafted image's metadata when
      # read with the Struct option, which exiftool-vendored passes by default
      # (CVE-2026-151084), so any image Immich read could run code as immich.
      # nixpkgs removes the hoisted exiftool-vendored.pl link before the build only, so
      # exiftool-vendored still finds its own bundled 13.53 through its private
      # link; removing that makes it fall back to the wrapper's PATH, which then
      # carries 13.68.
      # TODO: drop when nixos-26.05's Immich runs exiftool 13.68 or later (https://seclists.org/oss-sec/2026/q4/1136)
      services.immich.package =
        let
          exiftool = pkgs.exiftool.overrideAttrs (old: rec {
            version = "13.68";
            name = lib.replaceStrings [ old.version ] [ version ] old.name;
            src = pkgs.fetchFromGitHub {
              owner = "exiftool";
              repo = "exiftool";
              tag = version;
              hash = "sha256-7p0L8QJQs2TiZOGU/F0nHqs+ATuyAiUug9Y7l8D3Whg=";
            };
          });
        in
        (pkgs.immich.override { inherit exiftool; }).overrideAttrs (old: {
          postInstall = (old.postInstall or "") + ''
            pnpmStore="$out/lib/node_modules/immich/node_modules/.pnpm"
            rm "$pnpmStore"/exiftool-vendored@*/node_modules/exiftool-vendored.pl
            rm -r "$pnpmStore"/exiftool-vendored.pl@* "$pnpmStore"/node_modules/exiftool-vendored.pl
          '';
        });

      systemd = {
        # upstream's `e` rule never creates a non-default mediaLocation
        tmpfiles.settings.immich.${config.services.immich.mediaLocation}.d = {
          user = config.services.immich.user;
          group = config.services.immich.group;
          mode = "0700";
        };

        # /storage is drwxrws--- root:multimedia: let immich traverse to its own
        # subpath only. must come after the host's recursive `A /storage` rule
        # (mkAfter) or the next boot's replace-pass wipes it
        #
        # SECURITY-LOAD-BEARING: the recursive multimedia grant on /storage
        # re-applies every boot and would leak into the 0700 mediaLocation; the
        # `A` below re-locks it each time
        #
        # torrent/thinkpad (multimedia gid via NFS) get read-only library/:
        # immich tracks paths/checksums in its db, so external writes desync it
        tmpfiles.rules = lib.mkAfter [
          "a+ /storage - - - - user:immich:--x"
          # rwX: no execute bit on regular files (the library grant below is X-conditional)
          "A ${config.services.immich.mediaLocation} - - - - user:immich:rwX"
          # r-X: traverse and list into library/; sibling dirs stay unreadable
          "a+ ${config.services.immich.mediaLocation} - - - - group:multimedia:r-X"
          # second walk of library/ is deliberate: scoping the re-lock to the
          # other subdirs by name would miss any new one immich adds
          "A+ ${config.services.immich.mediaLocation}/library - - - - group:multimedia:r-X"
        ];
      };

      # tailnet only, never over wg0 from vps
      networking.firewall.interfaces.tailscale0.allowedTCPPorts = [
        config.services.immich.port
      ];

      # database/redis: local unix sockets, no secrets needed
      environment.persistence.${vars.persistRoot}.directories = [
        # photo/album/face metadata; on root, so wiped by the impermanence rollback without this
        {
          directory = "/var/lib/postgresql";
          user = "postgres";
          group = "postgres";
        }
      ];
    };
}
