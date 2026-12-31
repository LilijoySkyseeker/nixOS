{
  config,
  pkgs-stable,
  lib,
  vars,
  ...
}:
{
  imports = [
    ./hardware-configuration.nix
    ./disko.nix
  ];

  boot = {
    # force BOT instead of UAS for the TerraMaster enclosure's ASMedia bridge
    # (174c:55aa), which silently corrupts in-flight data under UAS load
    kernelParams = [ "usb-storage.quirks=174c:55aa:u" ];
  };

  # SECURITY: the LAN NIC has a public IPv6 and myDockerPublishGuard is
  # IPv4-only; do not set `ipv6 = true` or restore userland-proxy without
  # extending the guard to ip6tables, or the game ports go internet-facing
  virtualisation.docker.daemon.settings = {
    userland-proxy = false;
  };

  # docker-published ports bypass networking.firewall.interfaces, so the
  # game ports' wg0/tailscale0 scoping is enforced here in DOCKER-USER;
  # no LAN exception on purpose
  myDockerPublishGuard = {
    enable = true;
    allowedInterfaces = [
      "wg0" # public players, DNAT'd in by vps (its networking.nat.forwardPorts)
      "tailscale0"
    ];
    ports = [
      {
        port = 25565;
        protocol = "tcp";
        comment = "minecraft: java edition";
      }
      {
        port = 19132;
        protocol = "udp";
        comment = "minecraft: geyser bedrock listener";
      }
    ];
  };

  virtualisation.oci-containers.backend = "docker";

  # container uid 0 != host uid 0
  myDockerUserns.enable = true;

  time.timeZone = "America/Los_Angeles";

  networking.networkmanager = {
    enable = true;
    insertNameservers = [
      "8.8.8.8"
      "1.1.1.1"
    ];
  };

  # don't lock down /srv itself (0770 root breaks traversal for its non-root
  # services); its secrets are protected at the leaves, in each service module
  systemd.tmpfiles.rules = [
    "A /storage - - - - group:multimedia:rwx"
    "A /storage-bulk - - - - group:multimedia:rwx"
  ];

  sops.secrets = {
    homelab_backblaze_rclone_config = { };
    homelab_backblaze_restic_password = { };
    discord_webhook = {
      owner = "health-check";
      group = "health-check";
    };
  };

  services.restic.backups = {
    backblazeWeekly = {
      initialize = true;
      createWrapper = true;
      passwordFile = "${config.sops.secrets.homelab_backblaze_restic_password.path}";
      # using rclone because the normal restic s3 b2 integration did not work with both the service and the wrapper, "Daily" name is legacy
      repository = "rclone:backblazeDaily:restic21029709384";
      rcloneOptions = {
        transfers = "32";
        b2-hard-delete = "false";
      };
      rcloneConfigFile = config.sops.secrets.homelab_backblaze_rclone_config.path;
      # mount each dataset's latest snapshot under $RUNTIME_DIRECTORY, not
      # /tmp: a pre-planted symlink there would be followed by mkdir -p
      # Include the legacy list, the pilot and every offsite-tier myDatasets root
      # (`zfs list -r` orders parents first); newline-delimited since dataset
      # names may contain spaces
      backupPrepareCommand = ''
        datasets="zroot/local/state"$'\n'"zdata/storage/storage"
        # A missing pilot must still fail its restore check, without
        # interrupting backups of the existing datasets.
        if [[ $(zfs get -H -o value -s local org.tower:pilot zdata/tower-projects 2>/dev/null) == 1 ]]; then
          datasets="$datasets"$'\n'"zdata/tower-projects"
        fi

        for root in zroot/offsite zdata/offsite; do
          if names=$(zfs list -H -o name -t filesystem -r "$root" 2>/dev/null); then
            datasets="$datasets"$'\n'"$names"
          fi
        done

        printf '%s\n' "$datasets" | while IFS= read -r dataset; do
          [ -n "$dataset" ] || continue
          # A newer child snapshot must never replace its parent's.
          snapshot=$(zfs list -H -t snapshot -o name -s creation -d 1 "$dataset" | tail -n 1)
          if [[ -n "$snapshot" ]]; then
            mkdir -p "$RUNTIME_DIRECTORY/$snapshot"
            mount -t zfs "$snapshot" "$RUNTIME_DIRECTORY/$snapshot"
          fi
        done
        echo "### Mounted Snapshots ###"
      '';
      backupCleanupCommand = ''
        # unmount only what this run mounted; cut, not awk: no gawk on this unit's path
        # /proc/mounts is "src target fstype ...", no " on " (that's mount(8) output)
        grep " $RUNTIME_DIRECTORY/" /proc/mounts \
          | cut -d' ' -f2 \
          | tac \
          | xargs -r -I{} umount -t zfs {}
        echo "### Unmounted Snapshots ###"
      '';
      user = "root";
      paths = [ "/run/restic-backups-backblazeWeekly" ];
      timerConfig = {
        OnCalendar = "Fri 03:00:00";
        # no catch-up run at boot: it would pile ~2.9TiB of I/O onto zrepl's
        # post-boot catch-up; a skipped week still pages via staleMarkerFiles
        Persistent = false;
      };
      # daily means keep n runs, so actually 2 snapshots, 1 per week
      pruneOpts = [
        "--retry-lock 15m"
        "--keep-daily 2"
      ];
      runCheck = true;
      checkOpts = [
        "--retry-lock 15m"
        "--read-data-subset=1%"
      ];
    };
  };
  systemd.services.restic-backups-backblazeWeekly = {
    path = with pkgs-stable; [
      zfs
      coreutils-full
      mount
      umount
      findutils
      bash
    ];
    serviceConfig = {
      NoNewPrivileges = true;
      PrivateTmp = lib.mkForce false;
      TimeoutStartSec = "1w";
      StateDirectory = "restic-backups-backblazeWeekly";
      # 0700: holds the mounted snapshots of the persisted-state and media trees
      RuntimeDirectory = "restic-backups-backblazeWeekly";
      RuntimeDirectoryMode = "0700";
      ExecStartPre = "${pkgs-stable.rclone}/bin/rclone backend lifecycle backblazeDaily:restic21029709384 --config ${config.sops.secrets.homelab_backblaze_rclone_config.path} -o daysFromHidingToDeleting=1";
      # time since last success timer for alerting
      ExecStartPost = "${pkgs-stable.coreutils}/bin/touch /var/lib/restic-backups-backblazeWeekly/last-success";
    };
  };

  # backup restore-and-verify canaries; content strings must match each
  # source host's myBackupCanary.paths byte for byte
  myBackupCanary.paths = {
    "/storage/.backup-canary/canary.txt" = "backup-canary homelab zdata/storage/storage v1";
    "/storage-bulk/.backup-canary/canary.txt" = "backup-canary homelab zdata/storage/storage-bulk v1";
    "/nix/state/.backup-canary/canary.txt" = "backup-canary homelab zroot/local/state v1";
  };

  myBackupRestoreTest = {
    zbackup = {
      enable = true;
      targets = {
        "zbackup/backup/homelab/zdata/storage/storage".expectedContent =
          "backup-canary homelab zdata/storage/storage v1";
        "zbackup/backup/homelab/zdata/storage/storage-bulk".expectedContent =
          "backup-canary homelab zdata/storage/storage-bulk v1";
        "zbackup/backup/homelab/zroot/local/state".expectedContent =
          "backup-canary homelab zroot/local/state v1";
        "zbackup/backup/torrent/zroot/local/home".expectedContent =
          "backup-canary torrent zroot/local/home v1";
        "zbackup/backup/torrent/zroot/local/root".expectedContent =
          "backup-canary torrent zroot/local/root v1";
        "zbackup/backup/torrent/zroot/local/models".expectedContent =
          "backup-canary torrent zroot/local/models v1";
        "zbackup/backup/thinkpad/zroot/local/home".expectedContent =
          "backup-canary thinkpad zroot/local/home v1";
        "zbackup/backup/thinkpad/zroot/local/root".expectedContent =
          "backup-canary thinkpad zroot/local/root v1";
      };
    };
    restic = {
      enable = true;
      wrapperCommand = "restic-backblazeWeekly";
      # must match backupPrepareCommand's RuntimeDirectory above
      mountPrefix = "/run/restic-backups-backblazeWeekly";
      triggerUnit = "restic-backups-backblazeWeekly.service";
      # only the datasets restic actually backs up (see backupPrepareCommand)
      targets = {
        "zroot/local/state".expectedContent = "backup-canary homelab zroot/local/state v1";
        "zdata/storage/storage".expectedContent = "backup-canary homelab zdata/storage/storage v1";
      };
    };
  };

  # import zbackup at boot: no fileSystems entry references it (all
  # mountpoint=none), so nixpkgs otherwise generates no import unit
  boot.zfs.extraPools = [ "zbackup" ];

  # pull, never push: zrepl's receiver exposes DestroySnapshots, so a
  # compromised source must have no handle on this host's backup history
  # restart on key rotation; a killed pull just retries next interval
  sops.secrets.homelab_zrepl_key.restartUnits = [ "zrepl.service" ];

  # zrepl's ssh has no TTY to accept an unknown host key, so pin source hosts' keys
  programs.ssh.knownHosts.torrent = {
    hostNames = [ "torrent" ];
    publicKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIJESBjkAOLvKdaRlpAg/CiBh/WvW0lzb4QScEw40o3Kc";
  };

  programs.ssh.knownHosts.thinkpad = {
    hostNames = [ "thinkpad" ];
    publicKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIF2TU4+7NDf2QOY8x/48KYt/1WX1jtCRhUOwKgYW7pNY";
  };

  myZrepl = {
    enable = true;

    pull.remotes = {
      # received filesystems land at <rootFs>/<full source dataset path>,
      # e.g. zbackup/backup/torrent/zroot/local/home
      torrent = {
        host = "torrent";
        identityFile = config.sops.secrets.homelab_zrepl_key.path;
        rootFs = "zbackup/backup/torrent";
      };
      thinkpad = {
        host = "thinkpad";
        identityFile = config.sops.secrets.homelab_zrepl_key.path;
        rootFs = "zbackup/backup/thinkpad";
      };
    };

    local = {
      enable = true;
      datasets = [
        "zdata/storage/storage"
        "zdata/storage/storage-bulk"
        "zroot/local/state"
      ];
      rootFs = "zbackup/backup";
      clientIdentity = "homelab";
    };
  };

  systemd.enableEmergencyMode = false;

  # The 26.05 -> 26.11 move's maintenance state (projects/homelab-2611/RUNBOOK.md):
  # the apps whose databases migrate, and every unattended job, are removed, so
  # nothing starts them while the data is copied, reindexed or restored, even
  # across a reboot when this is the boot default
  # TODO: drop when homelab runs 26.11 with Immich 3 and the move's recovery copy is deleted
  specialisation.maintenance.configuration = {
    systemd.services =
      lib.genAttrs
        [
          "immich-server"
          "immich-machine-learning"
          "jellyfin"
        ]
        (_: {
          enable = lib.mkForce false;
        });
    systemd.timers =
      lib.genAttrs
        [
          "pull-deploy"
          "push-deploy-vps"
          "restic-backups-backblazeWeekly"
          "backup-restore-test-zbackup"
          "website-deploy"
        ]
        (_: {
          enable = lib.mkForce false;
        });
  };

  # accounts are only what this config declares; `passwd` or `useradd` here does not outlive a switch
  users.mutableUsers = false;

  networking.hostName = "homelab";

  # nightly deploy of master; vps follows homelab's revision, so homelab
  # goes first (03:00) and vps after it (04:00)
  myPullDeploy = {
    enable = true;
    hostAttr = "homelab";
    dates = "03:00";
    operation = "switch";
    # the weekly restic->Backblaze run can take days (~2.9TiB), and a switch
    # restarts any changed unit, so defer rather than kill it
    protectedUnits = [ "restic-backups-backblazeWeekly.service" ];
  };

  # vps can't build its own closure (~2GB RAM), so homelab builds it and
  # pushes it over SSH as the unprivileged vps-deploy user (activation via
  # nixos-rebuild's run0 elevator; see hosts/vps/configuration.nix)
  sops.secrets.homelab_vps_deploy_key = { };
  myPushDeploy = {
    enable = true;
    hostAttr = "vps";
    targetHost = "vps-deploy@vps";
    identityFile = config.sops.secrets.homelab_vps_deploy_key.path;
    dates = "04:00";
  };
  # a homelab deploy still running at 04:00 holds vps's push until it ends
  systemd.services.push-deploy-vps.after = [ "pull-deploy.service" ];
  # heartbeat: check in with vps every 5m through the deploy key's
  # dispatcher. vps alerts when homelab goes silent; vps-ok below goes stale
  # when vps does. own known_hosts in the state dir: ProtectHome hides /root
  systemd.services.heartbeat-vps = {
    description = "Check in with vps, so each notices the other going silent";
    path = with pkgs-stable; [
      openssh
      coreutils
    ];
    script = ''
      ssh -i ${config.sops.secrets.homelab_vps_deploy_key.path} \
        -o BatchMode=yes -o ConnectTimeout=20 \
        -o StrictHostKeyChecking=accept-new \
        -o UserKnownHostsFile=/var/lib/heartbeat/known_hosts \
        vps-deploy@vps heartbeat
      touch /var/lib/heartbeat/vps-ok
    '';
    serviceConfig = {
      Type = "oneshot";
      # under the 5m interval: a hung run would block every later tick
      TimeoutStartSec = "2min";
      StateDirectory = "heartbeat";
      # root only to read the key
      NoNewPrivileges = true;
      ProtectSystem = "strict";
      ProtectHome = true;
      ProtectKernelModules = true;
      ProtectKernelTunables = true;
      ProtectKernelLogs = true;
      ProtectControlGroups = true;
      RestrictNamespaces = true;
      PrivateTmp = true;
      PrivateDevices = true;
    };
  };
  systemd.timers.heartbeat-vps = {
    wantedBy = [ "timers.target" ];
    timerConfig.OnCalendar = "*:0/5";
  };

  # no catch-up run at boot after an outage: it would contend with zrepl's
  # own post-boot catch-up replication; the next night's run is soon enough
  systemd.timers.pull-deploy.timerConfig.Persistent = lib.mkForce false;
  systemd.timers.push-deploy-vps.timerConfig.Persistent = lib.mkForce false;

  myHealthAlerts = {
    enable = true;
    webhookUrlFile = config.sops.secrets.discord_webhook.path;
    # hours; zrepl replicates every 15m
    backupStaleness = {
      "zbackup/backup/homelab/zdata/storage/storage" = 6;
      "zbackup/backup/homelab/zdata/storage/storage-bulk" = 6;
      "zbackup/backup/homelab/zroot/local/state" = 6;
      # PCs can be off for long stretches; 336h = 2 weeks
      "zbackup/backup/torrent/zroot/local/home" = 336;
      "zbackup/backup/torrent/zroot/local/root" = 336;
      "zbackup/backup/torrent/zroot/local/models" = 336;
      "zbackup/backup/thinkpad/zroot/local/home" = 336;
      "zbackup/backup/thinkpad/zroot/local/root" = 336;
    };
    staleMarkerFiles = {
      # weekly restic: 312h = 13 days, deliberately not 336h (2 weeks), which
      # coincides with the next scheduled run and lets it mask a missed one
      "/var/lib/restic-backups-backblazeWeekly/last-success" = 312;
      # a failed deploy pages via the failed-units check; these catch one
      # that stops running or keeps deferring (restic). 504h = 21 days:
      # room for a restic run of days, which defers every night's deploy
      "/var/lib/pull-deploy/deployed" = 504;
      "/var/lib/push-deploy/deployed-vps" = 504;
      # mtime is the deployed nixpkgs' date: no input update has reached
      # this host in 30 days, wherever the chain stalled
      "/var/lib/pull-deploy/nixpkgs-date" = 720;
      # touched by an all-PASS scripts/restore-drill run
      # (docs/procedures/backup-restore.md); 2160h = 90 days, quarterly drills
      "/var/lib/restore-drill/last-drill-success" = 2160;
      # myBackupRestoreTest's canary restore-and-verify, catches it stopping entirely
      "/var/lib/backup-restore-test/zbackup-last-success" = 30; # daily check
      "/var/lib/backup-restore-test/restic-last-success" = 312; # matches restic's own staleness threshold above
      # heartbeat-vps succeeding; stale means vps or the path to it is down
      "/var/lib/heartbeat/vps-ok" = 1;
    };
  };

  users.users.root.openssh.authorizedKeys.keys = vars.publicSshKeys;
  services.openssh = {
    enable = true;
    # LAN NIC has a public IPv6; port 22 is opened on tailscale0 only, below
    openFirewall = false;
    settings.PermitRootLogin = "prohibit-password";
    hostKeys = [
      {
        path = "/etc/ssh/ssh_host_ed25519_key";
        type = "ed25519";
      }
    ];
  };
  networking.firewall.interfaces.tailscale0.allowedTCPPorts = [ 22 ];

  services.zfs.autoScrub.enable = true;
  networking.hostId = "e0019fd8";

  # tailscale: act as an exit node (no LAN subnet route)
  # "both" adds ip forwarding to the fleet's "client" (keeps its loose rp filter);
  # without forwarding the exit node silently passes no traffic
  services.tailscale.useRoutingFeatures = lib.mkForce "both";
  # set, not up flags: extraUpFlags only apply at first login, and
  # /var/lib/tailscale persists, so `tailscale set` re-applies this every boot
  # empty --advertise-routes clears a saved LAN route (advertised until 10-31)
  services.tailscale.extraSetFlags = [
    "--advertise-exit-node"
    "--advertise-routes="
  ];

  # wireguard: dial out to the vps as our public endpoint from behind CGNAT
  # wireguard-wg0 is a RemainAfterExit oneshot that reads the key once, so a
  # rotation needs an explicit restart (cycles the peer units too)
  sops.secrets.homelab_wireguard_private_key.restartUnits = [ "wireguard-wg0.service" ];
  networking.wireguard.interfaces.wg0 = {
    ips = [ "10.100.0.2/24" ];
    privateKeyFile = config.sops.secrets.homelab_wireguard_private_key.path;
    peers = [
      {
        # vps
        publicKey = "ngxeCJV7bMtJQS1x93UhEuiWdLNXbCAsESrN4bcOrxk=";
        # IPv4, not IPv6: homelab's rotating IPv6 privacy addresses leave
        # vps's learned endpoint stale and the tunnel silently dies
        endpoint = "137.184.45.18:51820";
        allowedIPs = [ "10.100.0.1/32" ];
        # CGNAT mappings expire without periodic traffic
        persistentKeepalive = 25;
      }
    ];
  };

  # Keep work and transcripts in the backed-up state tree. Cap live agent
  # data separately from system services. Snapshots and Nix builds are extra.
  myZfsDatasetProperties."zroot/local/state"."userquota@${toString vars.agentNodeUid}" = "8G";
  # .zfs/snapshot is world-traversable and exposes old secrets at their old
  # modes; takes full effect only after a mount cycle, not just a switch
  myZfsDatasetProperties."zroot/local/state".snapdir = "disabled";

  myZfsDatasetProperties."zroot" = vars.zfsRootFsOptions;
  myZfsDatasetProperties."zdata" = vars.zfsRootFsOptions;
  myZfsDatasetProperties."zbackup" = vars.zfsRootFsOptions;

  # a new entry needs a manual zfs create on the live host before deploy
  myDatasets = {
    "zroot/persist/jellyfin-cache".mountpoint = config.services.jellyfin.cacheDir;
    "zroot/persist/docker".mountpoint = "/var/lib/docker";
  };

  fileSystems."/nix/state".neededForBoot = true;
  fileSystems."/nix".neededForBoot = true;
  boot.initrd = {
    # 26.11's initrd is always systemd's
    systemd = {
      services.rollback = {
        description = "Rollback root filesystem to a pristine state on boot";
        wantedBy = [ "initrd.target" ];
        after = [ "zfs-import-zroot.service" ];
        before = [ "sysroot.mount" ];
        path = with pkgs-stable; [ zfs ];
        unitConfig.DefaultDependencies = "no";
        serviceConfig.Type = "oneshot";
        script = ''
          zfs rollback -r zroot/local/root@blank && echo "  >> >> ROLLBACK COMPLETE << <<"
        '';
      };
    };
  };

  environment.persistence."/nix/state" = {
    enable = true;
    users.root.directories = vars.rootShellState;
    hideMounts = true;
    directories = [
      "/etc/nixos"
      {
        directory = "/home/agent";
        user = "agent";
        group = "agent";
        mode = "0700";
      }
      {
        directory = "/var/lib/agent-project";
        user = "agent-project";
        group = "agent-project";
        mode = "0700";
      }
      {
        directory = "/var/lib/agent-paseo";
        mode = "0700";
      }
      "/var/log"
      "/var/lib/systemd/timers" # for systemd persistant timers during off time
      "/var/lib/nixos" # to stop complaiing about uid and guid on reboot
      "/var/lib/tailscale" # node identity/state; authKeyFile is single-use
      "/var/lib/health-alerts" # alert dedup stamps
      "/var/lib/docker" # container images/layers, avoids re-pulling the game server images every boot
      # no zrepl entry: its cursors, holds and bookmarks live in ZFS
      "/var/lib/restic-backups-backblazeWeekly" # last-success marker for staleness alerting
      "/var/lib/restore-drill" # restore-drill success marker, same staleness pattern
      "/var/lib/backup-restore-test" # canary restore-test success markers, same staleness pattern
      "/var/lib/heartbeat" # vps heartbeat marker and vps's pinned host key
      "/var/lib/pull-deploy" # deploy staleness markers and the repo mirror
      "/var/lib/push-deploy" # vps deploy staleness marker and the repo mirror
      "/var/lib/caddy" # ACME account and certs, so a reboot doesn't re-request them
      "/var/lib/website" # the site's mirror, its built GC root and status.json
    ];
    files = [
      "/etc/machine-id"
      "/etc/ssh/ssh_host_ed25519_key"
      "/etc/ssh/ssh_host_ed25519_key.pub"
    ];
  };
}
