# A single ordinary folder outside both home directories. Each host can keep
# working with Syncthing stopped. Only the operator pairs peers.
{ config, ... }:
let
  inherit (config.flake) vars;
  # Homelab's release currently has 2.1.7. 2.2.0 fixed cross-folder reads.
  syncthing = config.flake.pkgsUnstable.syncthing;
  state = "/nix/var/tower";
  identity = "${state}/sync";
  # The traversal ACL and query socket stay on the parent filesystem.
  # An editor filling the project volume cannot prevent revocation.
  volume = "${state}/files";
  share = "/tower/Projects";
  folder = "${share}/fleet-status";
  port = 22000;
  archiveDataset = "zdata/tower-projects";
  canary = "backup-canary homelab ${archiveDataset} v1";
  common =
    host:
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      server = host == "homelab";
      pins = { inherit (vars.tailnetIPv4) thinkpad torrent; };
      dataset = if server then archiveDataset else "zroot/tower-projects";
      pool = if server then "zdata" else "zroot";
      program = lib.getExe syncthing;
      egress = "OUTPUT ! -o tailscale0 -m owner --uid-owner ${toString vars.towerSyncUid} -j REJECT";
      status = pkgs.callPackage ../../files/tower-project/status.nix { inherit server; };
      control = pkgs.callPackage ../../files/tower-project/control.nix {
        inherit
          state
          host
          pins
          syncthing
          ;
        tailscale = config.services.tailscale.package;
      };
      sandbox = {
        User = "tower-sync";
        Group = "tower-sync";
        SupplementaryGroups = [ "tower-editors" ];
        WorkingDirectory = identity;
        UMask = "0007";
        ProtectSystem = "strict";
        ProtectHome = true;
        PrivateDevices = true;
        PrivateTmp = true;
        NoNewPrivileges = true;
        ProtectProc = "invisible";
        ProtectControlGroups = true;
        ProtectKernelTunables = true;
        ProtectKernelModules = true;
        RestrictSUIDSGID = true;
        RestrictNamespaces = true;
        CapabilityBoundingSet = "";
        ReadWritePaths = [
          identity
          share
        ];
        InaccessiblePaths = [
          "-/nix/state"
          "-/storage"
          "-/storage-bulk"
          "-/srv"
          "-/var/lib"
          "-/run/secrets"
          "-/run/tailscale"
          "-/run/user"
        ];
        MemoryMax = "512M";
        TasksMax = 128;
      };
      # Keep the agent sandbox intact if the new volume is unavailable.
      # A missing volume leaves no fallback folder at the public path.
      editor = {
        after = [ "tower-identity.service" ];
        serviceConfig = {
          SupplementaryGroups = [ "tower-editors" ];
          ReadWritePaths = [ "-${folder}" ];
        };
      };
    in
    {
      assertions = [
        {
          assertion = lib.versionAtLeast syncthing.version "2.2.0";
          message = "The Tower pilot needs Syncthing's peer separation fix.";
        }
      ];
      users.groups.tower-editors = {
        gid = vars.towerEditorsGid;
        members = lib.optional (!server) vars.username;
      };
      users.groups.tower-sync.gid = vars.towerSyncUid;
      users.users.tower-sync = {
        uid = vars.towerSyncUid;
        isSystemUser = true;
        group = "tower-sync";
        home = identity;
      };
      environment.systemPackages = [ control ];
      systemd.services.paseo = editor;
      systemd.services."agent-task@" = editor;

      # All three hosts mount zroot/local/nix here. Unlike /home, / and
      # /nix/state, it is persistent and outside snapshot/replication jobs.
      systemd.tmpfiles.rules = [
        "d ${state} 0711 root root -"
        "d ${identity} 0700 tower-sync tower-sync -"
      ];

      # Existing pools predate this module. Provision the same way on a
      # switch and on first boot. No new dependency of local-fs.target.
      systemd.services.tower-storage = {
        description = "Mount the bounded Tower workspace";
        wantedBy = [ "multi-user.target" ];
        after = [
          "zfs-import.target"
          "zfs-mount.service"
          "zfs-dataset-properties.service"
        ];
        before = [ "zrepl.service" ];
        unitConfig.RequiresMountsFor = "/nix";
        path = [
          config.boot.zfs.package
          pkgs.util-linux
          pkgs.findutils
        ];
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
        };
        script = ''
          set -euo pipefail
          ds=${dataset}
          trap 'echo "Tower storage stopped on $ds at $BASH_COMMAND" >&2' ERR
          test "$(findmnt -n -T ${state} -o SOURCE)" = zroot/local/nix
          test "$(zfs get -H -o value acltype zroot/local/nix)" = posix
          if [[ -e /tower || -L /tower ]]; then
            test "$(readlink /tower)" = ${volume}
          fi
          test ! -L ${volume}
          if mountpoint -q ${volume}; then
            test "$(findmnt -n -M ${volume} -o SOURCE)" = "$ds"
          elif test -e ${volume}; then
            test -d ${volume}
            test -z "$(find ${volume} -mindepth 1 -print -quit)"
          fi
          if ! zfs list -H -o name "$ds" >/dev/null 2>&1; then
            # Never replace lost data with an empty replica, even on a reboot.
            test ! -e ${state}/volume
            test "$(zpool list -H -o health ${pool})" = ONLINE
            test "$(zfs get -Hp -o value available ${pool})" -gt 1073741824
            zfs create -o mountpoint=${volume} -o canmount=noauto -o org.tower:pilot=1 \
              -o quota=1G -o refquota=768M -o acltype=posixacl -o xattr=sa -o snapdir=disabled \
              -o sync=standard -o exec=off -o devices=off -o setuid=off "$ds"
          fi
          test "$(zfs get -H -o value -s local org.tower:pilot "$ds")" = 1
          check() {
            if [[ $(zfs get -Hp -o value "$1" "$ds") != "$2" ]]; then
              echo "$ds must have $1=$2. Check the volume before continuing." >&2
              exit 1
            fi
          }
          check mountpoint ${volume}
          check canmount noauto
          check quota 1073741824
          check refquota 805306368
          check sync standard
          check snapdir disabled
          check exec off
          check devices off
          check setuid off
          check acltype posix
          if ! mountpoint -q ${volume}; then zfs mount "$ds"; fi
          test "$(findmnt -n -M ${volume} -o SOURCE)" = "$ds"
          if [[ ! -L /tower ]]; then ln -sT ${volume} /tower; fi
          # A full volume can reject even a chmod to the existing mode.
          [[ $(stat -c %a ${volume}) == 711 ]] || chmod 0711 ${volume}
          if [[ ! -d ${share} ]]; then
            install -d -m 2710 -o tower-sync -g tower-editors ${share}
          fi
          test "$(stat -c %a:%U:%G ${share})" = 2710:tower-sync:tower-editors
          ${lib.optionalString server ''
            if [[ ! -d /tower/.backup-canary ]]; then
              install -d -m 0700 /tower/.backup-canary
            fi
            test "$(stat -c %a:%U /tower/.backup-canary)" = 700:root
            file=/tower/.backup-canary/canary.txt
            if [[ ! -f $file || $(cat "$file") != '${canary}' ]]; then
              tmp=$(mktemp /tower/.backup-canary/.new.XXXXXX)
              trap 'rm -f "$tmp"' EXIT
              printf '%s\n' '${canary}' > "$tmp"
              mv -T "$tmp" "$file"
            fi
          ''}
          touch ${state}/volume
        '';
      };

      # Only the service owns the folder marker and ignore file. Editors
      # can freely change contents of fleet-status, not its parent.
      systemd.services.tower-identity = {
        description = "Prepare the local Tower folder and private sync identity";
        wantedBy = [ "multi-user.target" ];
        requires = [ "tower-storage.service" ];
        after = [ "tower-storage.service" ];
        before = [ "zrepl.service" ];
        serviceConfig = sandbox // {
          Type = "oneshot";
          RemainAfterExit = true;
          PrivateNetwork = true;
        };
        script = ''
          set -euo pipefail
          umask 0077
          if [[ ! -e cert.pem && ! -e key.pem ]]; then
            test ! -e ${state}/peer
            ${program} generate --home="$PWD" --no-port-probing
          fi
          test -s cert.pem
          test -s key.pem
          # Keep unrelated siblings out even if an operator creates one later.
          ignores=${share}/.stignore
          if [[ ! -f $ignores || $(cat "$ignores") != $'!/fleet-status\n*' ]]; then
            tmp=$(mktemp ${share}/.ignore.XXXXXX)
            trap 'rm -f "$tmp"' EXIT
            printf '%s\n' '!/fleet-status' '*' > "$tmp"
            mv -T "$tmp" "$ignores"
          fi
          # Inherit setgid from the parent. The sandbox refuses an explicit
          # chmod +s, even on a directory.
          umask 0007
          mkdir -p ${folder}
          test "$(stat -c %a:%G ${folder})" = 2770:tower-editors
          if ! ${pkgs.acl}/bin/getfacl -cp ${folder} | grep -Fx 'default:group::rwx' >/dev/null; then
            ${pkgs.acl}/bin/setfacl -m d:u::rwx,d:g::rwx,d:m::rwx,d:o::--- ${folder}
          fi
        '';
      };

      # Put the query socket behind the same revocable traversal ACL.
      systemd.sockets.tower-status = {
        wantedBy = [ "multi-user.target" ];
        after = [ "tower-identity.service" ];
        unitConfig.DefaultDependencies = false;
        conflicts = [ "shutdown.target" ];
        before = [ "shutdown.target" ];
        socketConfig = {
          ListenStream = "${state}/status.sock";
          SocketGroup = "tower-editors";
          SocketMode = "0660";
          Accept = true;
          MaxConnections = 4;
          TriggerLimitIntervalSec = 0;
          RemoveOnStop = true;
        };
      };
      # A disconnected reader must not leave a failed unit in host alerts.
      systemd.services."tower-status@".unitConfig.CollectMode = "inactive-or-failed";
      systemd.services."tower-status@".serviceConfig = sandbox // {
        ExecStart = lib.getExe status;
        PrivateNetwork = true;
        RestrictAddressFamilies = [ "AF_UNIX" ];
        ReadWritePaths = [ ];
        StandardInput = "socket";
        StandardOutput = "socket";
        StandardError = "journal";
        RuntimeMaxSec = 25;
        MemoryMax = "64M";
      };

      networking.firewall.interfaces.tailscale0.allowedTCPPorts = lib.optional server port;
      # Match by name. An interface index goes stale when tailscaled
      # recreates the device, sometimes before systemd sees it disappear.
      networking.firewall.extraCommands = ''
        iptables -C ${egress} 2>/dev/null || iptables -I ${egress}
      '';
      networking.firewall.extraStopCommands = ''
        iptables -D ${egress} 2>/dev/null || true
      '';
      systemd.services.tower-sync = {
        description = "Sync the paired Tower folder over Tailscale";
        wantedBy = [ "multi-user.target" ];
        bindsTo = [ "firewall.service" ];
        requires = [ "tower-identity.service" ];
        after = [
          "tower-identity.service"
          "tailscaled.service"
          "firewall.service"
        ];
        unitConfig.ConditionPathExists = "${state}/peer";
        serviceConfig = sandbox // {
          LoadCredential = "peer:${state}/peer";
          RestrictAddressFamilies = [
            "AF_UNIX"
            "AF_INET"
            "AF_NETLINK"
          ];
          IPAddressDeny = "any";
          IPAddressAllow = if server then builtins.attrValues pins else [ "100.64.0.0/10" ];
          Restart = "on-failure";
          RestartSec = 10;
          ExecStart = "${program} serve --home=${identity} --no-browser --no-restart --no-upgrade";
        };
        # Seed the entire config before the process can announce itself.
        # The standard NixOS module reconciles through the API after start.
        preStart = ''
          set -euo pipefail
          umask 0077
          self=$(${program} device-id --home="$PWD")
          # One line per peer, including the original single ThinkPad record.
          # Preserve membership by name if the operator changes a pin.
          # Only the matching rows go into the running configuration.
          localIP=
          members=
          devices=
          : > skipped
          while read -r id ip peerIP name; do
            [[ $id =~ ^[A-Z2-7]{7}(-[A-Z2-7]{7}){7}$ && $id != "$self" ]]
            [[ -z $localIP || $localIP == "$ip" ]]
            localIP=$ip
            ${
              if server then
                ''
                  name=''${name:-thinkpad}
                  case "$name:$peerIP" in
                    torrent:${pins.torrent}|thinkpad:${pins.thinkpad}) ;;
                    *)
                      echo "Skipping $name. Address pin changed, review pairing." >&2
                      printf '%s\n' "$name" >> skipped
                      continue
                      ;;
                  esac
                  address=dynamic
                ''
              else
                ''
                  [[ $ip == "${pins.${host}}" && -z $members ]]
                  name=homelab
                  address="tcp4://$peerIP:${toString port}"
                ''
            }
            members+="<device id=\"$id\"/>"
            devices+="<device id=\"$id\" name=\"$name\"><address>$address</address><allowedNetwork>$peerIP/32</allowedNetwork></device>"
          done < "$CREDENTIALS_DIRECTORY/peer"
          if [[ -z $members ]]; then
            echo "No usable Tower pairing. Check the peer addresses." >&2
            exit 1
          fi
          if ! ${pkgs.iproute2}/bin/ip -4 -o addr show dev tailscale0 | grep -F " inet $localIP/" >/dev/null; then
            echo "Waiting for the paired Tailscale address on tailscale0" >&2
            exit 1
          fi
          apiKey=$(head -c 32 /dev/urandom | base64)
          cat > config.new <<EOF
          <configuration version="52">
            <folder id="fleet-status" path="${share}" type="sendreceive"
                    ignorePerms="true" fsWatcherDelayS="2" rescanIntervalS="300">
              <device id="$self"/>
              $members
            </folder>
            <device id="$self"/>
            $devices
            <gui enabled="true">
              <address>${identity}/api.sock</address>
              <apikey>$apiKey</apikey>
            </gui>
            <options>
              <listenAddress>${if server then "tcp4://$localIP:${toString port}" else ""}</listenAddress>
              <globalAnnounceEnabled>false</globalAnnounceEnabled>
              <localAnnounceEnabled>false</localAnnounceEnabled>
              <relaysEnabled>false</relaysEnabled>
              <natEnabled>false</natEnabled>
              <urAccepted>-1</urAccepted>
              <autoUpgradeIntervalH>0</autoUpgradeIntervalH>
              <crashReportingEnabled>false</crashReportingEnabled>
            </options>
          </configuration>
          EOF
          mv -T config.new config.xml
        '';
      };
    };
in
{
  flake.modules.nixos.tower-thinkpad = common "thinkpad";
  flake.modules.nixos.tower-torrent = common "torrent";
  flake.modules.nixos.tower-homelab = {
    imports = [ (common "homelab") ];
    myZrepl.local.datasets = [ archiveDataset ];
    myHealthAlerts.backupStaleness."zbackup/backup/homelab/${archiveDataset}" = 6;
    myBackupRestoreTest.zbackup.targets."zbackup/backup/homelab/${archiveDataset}".expectedContent =
      canary;
    myBackupRestoreTest.restic.targets.${archiveDataset}.expectedContent = canary;
  };
}
