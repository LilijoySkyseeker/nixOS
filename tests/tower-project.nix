# Real agent sandbox, ZFS, zrepl and three paired services on an isolated VLAN.
# Only Tailscale's view of the peers is supplied by the test.
{
  pkgs,
  desktopPkgs,
  modules,
  vars,
  prepare,
}:
let
  archiveIP = "100.64.1.1";
  pcIP = vars.tailnetIPv4.thinkpad;
  torrentIP = vars.tailnetIPv4.torrent;
  fixture =
    localIP:
    let
      server = localIP == archiveIP;
      peer = name: ip: {
        DNSName = "${name}.taila4ae6c.ts.net.";
        TailscaleIPs = [ ip ];
        Tags = [ "tag:${name}" ];
      };
      view = builtins.toJSON {
        BackendState = "Running";
        Self.TailscaleIPs = [ localIP ];
        Peer =
          if server then
            {
              "nodekey:${pkgs.lib.fixedWidthString 64 "0" "1"}" = peer "thinkpad" pcIP;
              "nodekey:${pkgs.lib.fixedWidthString 64 "0" "2"}" = peer "torrent" torrentIP;
            }
          else
            {
              "nodekey:${pkgs.lib.fixedWidthString 64 "0" "3"}" = peer "homelab" archiveIP;
            };
      };
      reply = pkgs.writeShellScript "peer-map" ''
        read -r request
        [[ $request == "GET /localapi/v0/status "* ]] || exit 1
        while read -r line && [[ $line != $'\r' ]]; do :; done
        view='${view}'
        if [[ -e /run/wrong-tag ]]; then view="''${view//tag:/other:}"; fi
        if [[ -e /run/wrong-pin ]]; then view="''${view//${torrentIP}/100.64.1.22}"; fi
        printf 'HTTP/1.0 200 OK\r\nContent-Type: application/json\r\n\r\n%s' "$view"
      '';
    in
    {
      systemd.sockets.peer-map = {
        wantedBy = [ "sockets.target" ];
        socketConfig = {
          Accept = true;
          ListenStream = "/run/tailscale/tailscaled.sock";
        };
      };
      systemd.services."peer-map@".serviceConfig = {
        StandardInput = "socket";
        StandardOutput = "socket";
        ExecStart = reply;
      };
      systemd.services.pools = {
        wantedBy = [ "multi-user.target" ];
        before = [ "tower-storage.service" ];
        after = [ "systemd-tmpfiles-setup.service" ];
        path = [
          pkgs.zfs
          pkgs.iproute2
          pkgs.systemd
        ];
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
        };
        script = ''
          set -eu
          ip link set eth1 up
          ip link add link eth1 name tailscale0 type vlan id 78
          ip addr add ${localIP}/10 dev tailscale0
          ip link set tailscale0 up
          if ! zpool list zroot >/dev/null 2>&1 && ! zpool import -d /dev zroot; then
            zpool create -O sync=disabled -O acltype=posixacl -m none zroot /dev/vdb
            zfs create -p -o mountpoint=/nix/var/tower zroot/local/nix
          fi
          systemd-tmpfiles --create --prefix=/nix/var/tower
          ${pkgs.lib.optionalString server ''
            if ! zpool list -H zdata >/dev/null 2>&1 && ! zpool import -d /dev zdata; then
              zpool create -O sync=disabled -m none zdata /dev/vdc
            fi
            if ! zpool list -H zbackup >/dev/null 2>&1 && ! zpool import -d /dev zbackup; then
              zpool create -m none zbackup /dev/vdd
              zfs create -p zbackup/backup/homelab
            fi
          ''}
        '';
      };
    };
in
pkgs.testers.runNixOSTest {
  name = "tower-project";
  node.pkgsReadOnly = false;
  defaults = {
    nixpkgs.config.allowUnfree = true;
    networking.nftables.enable = false;
    virtualisation.writableStore = true;
    virtualisation.memorySize = 2560;
    boot.supportedFilesystems = [ "zfs" ];
    boot.zfs.forceImportRoot = false;
    boot.kernelModules = [ "8021q" ];
    environment.systemPackages = [
      pkgs.acl
      pkgs.iproute2
      pkgs.jq
      pkgs.netcat
      pkgs.python3
      pkgs.restic
    ];
  };
  nodes.archive = {
    imports = [
      (fixture archiveIP)
      modules.agent-node
    ];
    networking.hostId = "abcd1234";
    virtualisation.emptyDiskImages = [
      3072
      3072
      3072
    ];
    environment.etc."prepare-test".text = prepare;
    environment.etc."restore-drill".source = ../scripts/restore-drill;
    specialisation.activate.configuration = {
      imports = [
        modules.tower-homelab
        modules.zrepl
        modules.backup-restore-test
        modules.health-alerts
      ];
      myZrepl = {
        enable = true;
        snapshot.interval = "10s";
        local = {
          enable = true;
          rootFs = "zbackup/backup";
          clientIdentity = "homelab";
        };
      };
      myBackupRestoreTest.zbackup.enable = true;
      myBackupRestoreTest.restic = {
        enable = true;
        wrapperCommand = "${pkgs.restic}/bin/restic";
        triggerUnit = "fixture-backup";
        mountPrefix = "/tmp/weekly";
      };
      systemd.services.fixture-backup.serviceConfig = {
        Type = "oneshot";
        ExecStart = "${pkgs.coreutils}/bin/true";
      };
      systemd.services.backup-restore-test-restic.environment = {
        RESTIC_REPOSITORY = "/var/lib/backup-restore-test/fixture-repo";
        RESTIC_PASSWORD = "fixture";
        RESTIC_CACHE_DIR = "/var/lib/backup-restore-test/cache";
      };
    };
  };
  nodes.pc = {
    imports = [
      (fixture pcIP)
      modules.agent-node
      modules.tower-thinkpad
    ];
    networking.hostId = "abcd1235";
    virtualisation.emptyDiskImages = [ 3072 ];
    users.users.${vars.username}.isNormalUser = true;
  };
  # Use Torrent's real service sandbox and task broker. Substitute a
  # permission probe for the interactive daemon and model server.
  nodes.torrent = { agentUnit, ... }: {
    imports = [
      (fixture torrentIP)
      modules.agent-user
      modules.tower-torrent
    ];
    # The desktop-only web-fetch patch targets the PC pin's build system.
    nixpkgs.overlays = [ (_: _: { inherit (desktopPkgs) curl-impersonate; }) ];
    networking.hostId = "abcd1236";
    virtualisation.emptyDiskImages = [ 3072 ];
    users.users.${vars.username} = {
      isNormalUser = true;
      homeMode = "700";
    };
    systemd.services.paseo = agentUnit // {
      serviceConfig = agentUnit.serviceConfig // {
        ExecStart = pkgs.writeShellScript "paseo-probe" ''
          set -eu
          test -w /tower/Projects/fleet-status
          test ! -w /tower/Projects
          test ! -r /nix/var/tower/sync/key.pem
          touch /home/agent/work/probe-ok
          exec sleep infinity
        '';
      };
    };
  };
  testScript = ''
    owner = "${vars.username}"
    archive_ip = "${archiveIP}"
    pc_ip = "${pcIP}"
  ''
  + builtins.readFile ./tower-project.py;
}
