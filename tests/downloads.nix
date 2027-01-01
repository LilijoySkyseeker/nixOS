{
  pkgs,
  downloadsModule,
  sopsModule,
  smbShare,
}:
let
  peerPython = pkgs.python3.withPackages (p: [ p.libtorrent-rasterbar ]);
in
pkgs.testers.runNixOSTest {
  name = "downloads";
  defaults = {
    documentation.enable = false;
    virtualisation.memorySize = 1536;
    virtualisation.cores = 2;
    environment.systemPackages = [
      pkgs.wireguard-tools
      pkgs.jq
      pkgs.curl
      pkgs.nftables
    ];
  };
  nodes.home = { lib, ... }: {
    imports = [
      downloadsModule
      sopsModule
    ];
    # Only this VM creates its encrypted fixture at runtime. Exercise
    # real sops-nix installation, reinstallation on boot and rotation.
    sops = {
      age.sshKeyPaths = [ "/etc/ssh/ssh_host_ed25519_key" ];
      gnupg.sshKeyPaths = [ ];
      useSystemdActivation = true;
      validateSopsFiles = false;
      secrets.homelab_downloads_wireguard.sopsFile = lib.mkForce "/root/downloads.yaml";
      secrets.homelab_downloads_password_sha256.sopsFile = lib.mkForce "/root/downloads.yaml";
    };
    systemd.services.sops-install-secrets.unitConfig.ConditionPathExists = "/root/downloads.yaml";
    users.groups.multimedia.gid = 999;
    users.groups.agent = { };
    users.users.agent = {
      isSystemUser = true;
      group = "agent";
    };
    users.users.reader = {
      isSystemUser = true;
      group = "multimedia";
    };
    users.users.android-smb = {
      isSystemUser = true;
      group = "multimedia";
    };
    services.samba = {
      enable = true;
      nmbd.enable = false;
      settings."storage-bulk" = smbShare;
    };
    services.nfs.server = {
      enable = true;
      exports = "/storage-bulk 192.168.1.2(rw,sync,no_subtree_check,root_squash)";
    };
    networking.firewall.interfaces.eth1.allowedTCPPorts = [
      2049
      445
    ];
    # On first boot the fixture does not exist yet. Production omits
    # the entire service until its encrypted file is tracked.
    systemd.services.downloads = {
      unitConfig.ConditionPathExists = "/root/downloads.yaml";
      environment.SPACE_RESERVE = "1048576";
      environment.SSL_CERT_FILE = lib.mkForce "/etc/test-ca.crt";
      serviceConfig.BindReadOnlyPaths = [ "/root/test-ca.crt:/etc/test-ca.crt" ];
    };
    services.openssh.enable = true;
    systemd.tmpfiles.rules = [
      "A /storage-bulk - - - - group:multimedia:rwx"
    ];
    boot.supportedFilesystems = [ "zfs" ];
    boot.zfs.forceImportRoot = false;
    networking.hostId = "deadc0de";
    virtualisation.emptyDiskImages = [ 3072 ];
    systemd.services.test-pool = {
      wantedBy = [ "multi-user.target" ];
      before = [
        "downloads-net.service"
        "nfs-server.service"
      ];
      after = [ "zfs-mount.service" ];
      path = [
        pkgs.nftables
        pkgs.zfs
        pkgs.util-linux
        pkgs.systemd
      ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
      };
      script = ''
        if ! zpool list zdata >/dev/null 2>&1; then
          if test -f /root/pool-created; then
            zpool import -d /dev -f zdata
          else
            zpool create -m none zdata /dev/vdb
            zfs create -p -o acltype=posixacl -o mountpoint=/storage-bulk zdata/storage/storage-bulk
            touch /root/pool-created
          fi
        fi
        mountpoint /storage-bulk
        systemd-tmpfiles --create --prefix=/storage-bulk
        # Observe the host during boot, normal traffic, tunnel loss and restart.
        nft add table inet probe
        nft 'add chain inet probe output { type filter hook output priority -10; }'
        nft add rule inet probe output meta skuid 1923 counter
      '';
    };
    systemd.services.downloads-serve.serviceConfig.ExecStart =
      lib.mkForce "${pkgs.coreutils}/bin/sleep infinity";
    environment.systemPackages = [
      pkgs.iproute2
      pkgs.sops
      pkgs.ssh-to-age
    ];
  };
  nodes.peer = {
    networking.dhcpcd.denyInterfaces = [ "relay" ];
    networking.firewall.enable = false;
    services.dnsmasq = {
      enable = true;
      resolveLocalQueries = false;
      settings = {
        address = "/files.test/198.51.100.1";
        local = "/test/";
        no-resolv = true;
      };
    };
    users.groups.multimedia.gid = 999;
    users.users.reader = {
      isSystemUser = true;
      group = "multimedia";
    };
    boot.supportedFilesystems = [ "nfs" ];
    environment.systemPackages = [
      pkgs.openssl
      pkgs.samba
      pkgs.nfs-utils
    ];
    systemd.services.origin.serviceConfig.ExecStart =
      "${peerPython}/bin/python3 -I ${./downloads-peer.py}";
  };
  testScript = builtins.readFile ./downloads.py;
}
