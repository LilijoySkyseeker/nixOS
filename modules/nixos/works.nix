{
  flake.modules.nixos.works =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      python = "${pkgs.python3}/bin/python3 -IuB";
      keeper = "works-keeper";
      # Owner-controlled even when the keeper cannot start.
      uninhibited = "!/nix/var/works.inhibit";
      slots = [
        "works-a"
        "works-b"
      ];
      accounts = slots ++ [
        keeper
        "works-front"
      ];
      sandbox = {
        ProtectSystem = "strict";
        ProtectHome = true;
        PrivateNetwork = true;
        PrivateDevices = true;
        PrivateTmp = true;
        NoNewPrivileges = true;
        CapabilityBoundingSet = "";
        ProtectProc = "invisible";
        ProtectControlGroups = true;
        ProtectKernelTunables = true;
        ProtectKernelModules = true;
        RestrictNamespaces = true;
        RestrictSUIDSGID = true;
        RestrictAddressFamilies = [ "AF_UNIX" ];
        IPAddressDeny = "any";
        TasksMax = 32;
        MemoryMax = "128M";
        MemorySwapMax = 0;
        LimitCORE = 0;
        UMask = "0077";
        TimeoutStopSec = 8;
      };
      listen = name: group: {
        unitConfig.ConditionPathExists = uninhibited;
        partOf = [ "works.target" ];
        socketConfig = {
          ListenStream = "/run/${name}.sock";
          SocketGroup = group;
          SocketMode = if group == "root" then "0600" else "0660";
          RemoveOnStop = true;
        };
      };
      control =
        name: group:
        lib.recursiveUpdate (listen name group) {
          socketConfig.Service = "works.service";
        };
      single =
        name:
        lib.recursiveUpdate (listen name keeper) {
          socketConfig = {
            Accept = true;
            MaxConnections = 1;
            TriggerLimitIntervalSec = 0;
          };
        };
      guest = slot: {
        description = "Disposable Works VM ${slot}";
        restartIfChanged = false;
        partOf = [ "works.target" ];
        unitConfig.ConditionPathExists = uninhibited;
        unitConfig.CollectMode = "inactive-or-failed";
        environment.WORKS_QEMU = "${pkgs.qemu_test}/bin/qemu-system-x86_64";
        environment.TMPDIR = "/var/tmp";
        serviceConfig = sandbox // {
          User = "works-${slot}";
          RuntimeDirectory = "works-${slot}";
          RuntimeDirectoryMode = "0750";
          UMask = "0007";
          StandardInput = "socket";
          StandardOutput = "socket";
          StandardError = "journal";
          ExecStart = "${python} ${../../files/works/runner.py} ${slot}";
          SupplementaryGroups = [ "kvm" ];
          BindPaths = [ "/dev/kvm" ];
          DeviceAllow = [ "/dev/kvm rw" ];
          InaccessiblePaths = [
            "/nix/var"
            "-/run/user"
            "-/run/secrets"
            "-/run/tailscale"
            "-/run/libvirt"
            "-/run/mullvad-vpn"
          ];
          RestrictAddressFamilies = [
            "AF_UNIX"
            "AF_INET"
            "AF_NETLINK"
          ];
          # Bound the temporary disk overlay as well as the guest itself.
          TemporaryFileSystem = [ "/var/tmp:size=512M,mode=1777" ];
          PrivateTmp = false;
          MemoryMax = "1792M";
          CPUQuota = "125%";
          CPUWeight = 25;
        };
      };
      sockets = map (n: "works-${n}.socket") [
        "admin"
        "submit"
        "a"
        "b"
        "drain"
        "front"
      ];
    in
    {
      options.myWorks.enable = lib.mkEnableOption "publication to the stateless local Works group";

      config = lib.mkIf config.myWorks.enable {
        users.groups = lib.genAttrs accounts (_: { });
        users.users = lib.genAttrs accounts (user: {
          isSystemUser = true;
          group = user;
        });

        # The keeper may retain fixed-output files. It is never trusted by Nix.
        nix.settings.allowed-users = [ keeper ];
        systemd.tmpfiles.rules = [ "d /nix/var/works 0700 ${keeper} ${keeper} -" ];
        environment.systemPackages = [
          (pkgs.writeShellScriptBin "works" ''
            export PATH=${
              lib.makeBinPath [
                config.nix.package
                config.systemd.package
              ]
            }
            exec ${python} ${../../files/works/client.py} "$@"
          '')
        ];

        systemd.targets.works = {
          description = "Local Works publication and serving";
          unitConfig.ConditionPathExists = uninhibited;
          wantedBy = [ "multi-user.target" ];
          wants = [ "works.service" ];
        };
        systemd.sockets = {
          works-admin = control "works-admin" "root";
          works-submit = control "works-submit" "agent";
          works-a = single "works-a";
          works-b = single "works-b";
          works-drain = single "works-drain";
          works-front = lib.recursiveUpdate (listen "works" "agent") {
            socketConfig = {
              SocketUser = keeper;
              Service = "works-front.service";
            };
          };
        };

        systemd.services = {
          "works-a@" = guest "a";
          "works-b@" = guest "b";
          # A keeper-only connection drops even half-open clients. Only
          # the proxy stops. Its listening socket accepts fresh readers.
          "works-drain@" = {
            restartIfChanged = false;
            partOf = [ "works.target" ];
            unitConfig.ConditionPathExists = uninhibited;
            unitConfig.CollectMode = "inactive-or-failed";
            conflicts = [ "works-front.service" ];
            after = [ "works-front.service" ];
            serviceConfig = sandbox // {
              User = keeper;
              StandardInput = "socket";
              StandardOutput = "socket";
              StandardError = "journal";
              ExecStart = "${pkgs.coreutils}/bin/echo ok";
            };
          };
          works-front = {
            unitConfig.ConditionPathExists = uninhibited;
            bindsTo = [ "works-front.socket" ];
            after = [ "works-front.socket" ];
            partOf = [ "works.target" ];
            serviceConfig = sandbox // {
              User = "works-front";
              SupplementaryGroups = slots;
              ExecStart = "${config.systemd.package}/lib/systemd/systemd-socket-proxyd /run/works/current";
            };
          };
          works = {
            description = "Works release keeper";
            unitConfig.ConditionPathExists = uninhibited;
            partOf = [ "works.target" ];
            requires = sockets;
            after = sockets ++ [
              "systemd-tmpfiles-setup.service"
              "nix-daemon.socket"
            ];
            path = [ config.nix.package ];
            environment.NIX_REMOTE = "daemon";
            restartTriggers = [
              ../../files/works/runner.py
              pkgs.qemu_test
            ];
            startLimitBurst = 3;
            startLimitIntervalSec = 90;
            serviceConfig = sandbox // {
              Type = "notify";
              TimeoutStartSec = 45;
              User = keeper;
              Group = "works-front";
              SupplementaryGroups = slots ++ [ keeper ];
              RuntimeDirectory = "works";
              RuntimeDirectoryMode = "0750";
              # Separate from /nix/var/works so loss of the release
              # directory cannot silently restore the initial grant.
              StateDirectory = "works";
              StateDirectoryMode = "0700";
              ReadWritePaths = [ "/nix/var/works" ];
              ExecStart = "${python} ${../../files/works/keeper.py}";
              Restart = "on-failure";
              RestartSec = 3;
            };
          };
        };
      };
    };
}
