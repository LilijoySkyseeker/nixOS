# One transfer namespace. Both controllers enter through filesystem sockets,
# never through a port on the host or a route out of the namespace.
_:
let
  uid = 1923;
in
{
  # Keep the UID reserved and the partials private even if the owner
  # removes the SOPS file to disable transfers.
  flake.modules.nixos.downloads-storage = { lib, ... }: {
    users.groups.downloads = { };
    users.users.downloads = {
      isSystemUser = true;
      inherit uid;
      group = "downloads";
    };

    # Keep URLs and tracker metadata outside both the replicated bulk
    # share and its quota, even while Homelab reapplies its recursive ACL.
    # Only unfinished bytes need to live next to the final destination.
    systemd.tmpfiles.rules = lib.mkAfter [
      "d /nix/var/downloads 0700 downloads downloads -"
      "a /storage-bulk/Downloads/.homelab-parts - - - - user::rwx,group::---,other::---"
    ];
  };

  flake.modules.nixos.downloads =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      sopsFile = ../../secrets/homelab-downloads.yaml;
      profile = config.sops.secrets.homelab_downloads_wireguard.path;
      password = config.sops.secrets.homelab_downloads_password_sha256.path;
      enabled = [
        profile
        password
      ];
      python = pkgs.python3.withPackages (p: [
        p.aiohttp
        p.libtorrent-rasterbar
      ]);
      network = ./downloads/network.py;
      socket = role: group: {
        unitConfig.ConditionPathExists = enabled;
        socketConfig = {
          ListenStream = "/run/downloads-${role}.sock";
          SocketMode = if group == "root" then "0600" else "0660";
          SocketGroup = group;
          Service = "downloads.service";
          FileDescriptorName = role;
          RemoveOnStop = true;
        };
      };
      listeners = [
        "downloads-web.socket"
        "downloads-agent.socket"
      ];
    in
    {
      sops.secrets.homelab_downloads_wireguard = {
        inherit sopsFile;
        restartUnits = [
          "downloads-net.service"
          "downloads.service"
        ];
      };
      sops.secrets.homelab_downloads_password_sha256 = {
        inherit sopsFile;
        restartUnits = [ "downloads.service" ];
      };
      environment.systemPackages = [
        (pkgs.writeShellScriptBin "downloads" ''
          exec ${pkgs.python3}/bin/python3 -I ${./downloads/client.py} "$@"
        '')
      ];

      systemd.sockets.downloads-web = socket "web" "root";
      systemd.sockets.downloads-agent = socket "agent" "agent";
      systemd.services.downloads-net = {
        description = "Isolated Mullvad WireGuard interface for downloads";
        unitConfig = {
          ConditionPathExists = enabled;
          RequiresMountsFor = [ "/storage-bulk" ];
          AssertPathIsMountPoint = "/storage-bulk";
        };
        path = [
          pkgs.iproute2
          pkgs.nftables
          pkgs.wireguard-tools
        ];
        after = [ "network.target" ];
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          LimitCORE = 0;
          UMask = "0077";
          ExecStopPost = "-${pkgs.iproute2}/bin/ip netns delete downloads";
        };
        # Limit live data even if a worker ignores the free-space check.
        # Scope this to the existing share and only the downloader's UID.
        preStart = "${config.boot.zfs.package}/bin/zfs set userquota@${toString uid}=1T zdata/storage/storage-bulk";
        script = ''
          set -euo pipefail
          ${pkgs.python3}/bin/python3 -I ${network} < ${profile}
        '';
      };

      systemd.services.downloads = {
        description = "Homelab download queue";
        environment.SSL_CERT_FILE = "/etc/ssl/certs/ca-bundle.crt";
        wantedBy = [ "multi-user.target" ];
        requires = [ "downloads-net.service" ] ++ listeners;
        after = [ "downloads-net.service" ] ++ listeners;
        partOf = [ "downloads-net.service" ];
        unitConfig = {
          ConditionPathExists = enabled;
          RequiresMountsFor = [ "/storage-bulk" ];
        };
        serviceConfig = {
          User = "downloads";
          Group = "multimedia";
          Sockets = listeners;
          NetworkNamespacePath = "/run/netns/downloads";
          ExecStart = "${python}/bin/python3 -I ${./downloads}/server.py";
          Restart = "on-failure";
          RestartSec = 5;
          UMask = "0077";
          LimitCORE = 0;
          NoNewPrivileges = true;
          CapabilityBoundingSet = "";
          ProtectSystem = "strict";
          ProtectHome = true;
          PrivateTmp = true;
          PrivateDevices = true;
          ProtectProc = "invisible";
          ProtectKernelModules = true;
          ProtectKernelLogs = true;
          ProtectControlGroups = true;
          ProtectKernelTunables = true;
          ProtectClock = true;
          RestrictRealtime = true;
          RestrictSUIDSGID = true;
          RestrictNamespaces = true;
          SystemCallArchitectures = "native";
          RestrictAddressFamilies = [
            "AF_INET"
            "AF_NETLINK"
          ];
          LockPersonality = true;
          MemoryDenyWriteExecute = true;
          TasksMax = 96;
          MemoryMax = "1G";
          # No host resolver or control sockets. Listen on inherited fds only.
          TemporaryFileSystem = [
            "/etc:ro"
            "/run:ro"
            "/var:ro"
            "/storage-bulk:ro"
          ];
          InaccessiblePaths = [
            "-/storage"
            "-/nix/state"
            "-/srv"
            "-/tower"
          ];
          BindPaths = [
            "/storage-bulk/Downloads:/var/downloads"
            "/nix/var/downloads:/var/queue"
          ];
          BindReadOnlyPaths = [
            "${pkgs.writeText "downloads-resolv" "nameserver 10.64.0.1\n"}:/etc/resolv.conf"
            "${pkgs.writeText "downloads-nss" "hosts: files dns\n"}:/etc/nsswitch.conf"
            "${pkgs.cacert}/etc/ssl/certs/ca-bundle.crt:/etc/ssl/certs/ca-bundle.crt"
          ];
          LoadCredential = "password:${password}";
        };
      };
      systemd.services.downloads-serve = {
        description = "Tailnet-only Homelab downloads";
        wantedBy = [ "downloads.service" ];
        after = [
          "downloads.service"
          "tailscaled-autoconnect.service"
          "paseo-tailscale-serve.service"
        ];
        unitConfig.ConditionPathExists = enabled;
        serviceConfig = {
          ExecStart = "${lib.getExe' config.services.tailscale.package "tailscale"} serve --https=8443 unix:/run/downloads-web.sock";
          Restart = "always";
          RestartSec = 10;
        };
      };
    };
}
