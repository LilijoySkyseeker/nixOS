# Real agent sandbox, ZFS, zrepl and two paired services on an isolated VLAN.
# Only Tailscale's view of the other peer is supplied by the test.
{
  pkgs,
  modules,
  vars,
  prepare,
}:
let
  archiveIP = "100.64.1.1";
  pcIP = vars.tailnetIPv4.thinkpad;
  fixture =
    server:
    let
      localIP = if server then archiveIP else pcIP;
      peerIP = if server then pcIP else archiveIP;
      peer = if server then "thinkpad" else "homelab";
      reply = pkgs.writeShellScript "peer-map" ''
        read -r request
        [[ $request == "GET /localapi/v0/status "* ]] || exit 1
        while read -r line && [[ $line != $'\r' ]]; do :; done
        tag=tag:${peer}
        if [[ -e /run/wrong-tag ]]; then tag=tag:other; fi
        printf 'HTTP/1.0 200 OK\r\nContent-Type: application/json\r\n\r\n'
        printf '{"BackendState":"Running","Self":{"TailscaleIPs":["${localIP}"]},"Peer":{"nodekey:%064d":{"DNSName":"${peer}.taila4ae6c.ts.net.","TailscaleIPs":["${peerIP}"],"Tags":["%s"]}}}' 1 "$tag"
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
            zpool create -O sync=disabled -m none zdata /dev/vdc
            zpool create -m none zbackup /dev/vdd
            zfs create -p zbackup/backup/homelab
          ''}
        '';
      };
    };
in
pkgs.testers.runNixOSTest {
  name = "tower-project";
  defaults = {
    imports = [ modules.agent-node ];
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
    imports = [ (fixture true) ];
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
      (fixture false)
      modules.tower-thinkpad
    ];
    networking.hostId = "abcd1235";
    virtualisation.emptyDiskImages = [ 3072 ];
    users.users.${vars.username}.isNormalUser = true;
  };
  testScript = ''
    owner = "${vars.username}"
    archive_ip = "${archiveIP}"
    pc_ip = "${pcIP}"
  ''
  + builtins.readFile ./tower-project.py;
}
