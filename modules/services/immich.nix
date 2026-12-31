{ config, ... }:
let
  vars = config.flake.vars;
in
{
  flake.modules.nixos.immich =
    {
      config,
      lib,
      ...
    }:
    {

      # Immich's data is migrated to 3.x: a 2.x server against it would corrupt
      # the library, so a revert or an old generation fails to build instead
      assertions = [
        {
          assertion = lib.versionAtLeast config.services.immich.package.version "3.4";
          message = "homelab's Immich database is migrated to 3.x; never build Immich 2.x against it";
        }
      ];

      services.immich = {
        enable = true;
        # bind broad, restrict at the firewall below; openFirewall would also
        # open homelab's public IPv6 LAN address
        host = "0.0.0.0";
        # on jellyfin's zdata/storage/storage dataset (zrepl + restic backed)
        mediaLocation = "/storage/immich";
      };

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
