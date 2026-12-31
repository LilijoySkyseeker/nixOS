# Direct commands among the three ordinary agents. The login sshd still
# denies agent. These sockets are inert until the owner pairs and enables.
{ config, ... }:
let
  inherit (config.flake) vars;
  link =
    host:
    {
      config,
      pkgs,
      lib,
      agentUnit,
      ...
    }:
    let
      hosts = [
        "torrent"
        "homelab"
        "thinkpad"
      ];
      peers = lib.remove host hosts;
      port = 922;
      state = "/nix/var/tower-ssh";
      socat = lib.getExe pkgs.socat;
      ssh = pkgs.openssh;
      # Check the exact peer, including its Tailscale tag, when enrolling
      # and again before connecting. The configured PCs also have IP pins.
      resolve = pkgs.writeShellScript "tower-ssh-peer" ''
        set -euo pipefail
        ${pkgs.coreutils}/bin/timeout 6 ${config.services.tailscale.package}/bin/tailscale status --json |
          ${pkgs.jq}/bin/jq -er --arg peer "$1" --argjson pins '${builtins.toJSON vars.tailnetIPv4}' '
            select(.BackendState == "Running")
            | [.Peer[] | select(.DNSName == ($peer + ".taila4ae6c.ts.net.")
                and (.Tags | index("tag:" + $peer))) | .TailscaleIPs[]
                | select(test("^100[.](6[4-9]|[7-9][0-9]|1[01][0-9]|12[0-7])[.][0-9]+[.][0-9]+$"))]
            | select(length == 1) | .[0]
            | select($pins[$peer] == null or $pins[$peer] == .)'
      '';
      common = ''
        state=${state}
        peers=(${lib.concatStringsSep " " peers})
      '';
      admin = pkgs.writeShellApplication {
        name = "tower-ssh-admin";
        runtimeInputs = with pkgs; [
          coreutils
          gnugrep
          util-linux
          systemd
          ssh
        ];
        text =
          common
          + ''
            host=${host}
            resolve=${resolve}
          ''
          + builtins.readFile ../../files/tower-ssh/admin.sh;
      };
      client = pkgs.writeShellApplication {
        name = "tower-ssh";
        runtimeInputs = [ ssh ];
        text =
          common
          + ''
            socat=${socat}
          ''
          + builtins.readFile ../../files/tower-ssh/client.sh;
      };
      sshd = pkgs.writeText "tower-sshd.conf" ''
        AllowUsers agent
        UsePAM no
        AuthenticationMethods publickey
        PasswordAuthentication no
        KbdInteractiveAuthentication no
        PermitRootLogin no
        PermitUserEnvironment no
        PermitUserRC no
        PermitTTY no
        DisableForwarding yes
        MaxSessions 1
        MaxAuthTries 2
        LoginGraceTime 15
        ClientAliveInterval 15
        ClientAliveCountMax 2
        UseDNS no
        SetEnv PATH=/run/wrappers/bin:/etc/profiles/per-user/agent/bin:/run/current-system/sw/bin ENABLE_CLAUDEAI_MCP_SERVERS=false
      '';
      # Peer address and source port come from systemd, never the client.
      # Only the key paired for that address can start a command.
      accept = pkgs.writeShellScript "tower-ssh-accept" ''
        set -eu
        (( REMOTE_PORT > 0 && REMOTE_PORT < 1024 )) || exit 1
        for peer in ${lib.concatStringsSep " " peers}; do
          dir=${state}/$peer
          if [[ -f $dir/address && $(<"$dir/address") == "$REMOTE_ADDR" ]]; then
            exec ${ssh}/bin/sshd -i -e -f ${sshd} -h "$CREDENTIALS_DIRECTORY/host" \
              -o "AuthorizedKeysFile=$dir/authorized"
          fi
        done
        exit 1
      '';
      socket = {
        Accept = true;
        MaxConnections = 12;
        TriggerLimitIntervalSec = 0;
      };
      stream = {
        StandardInput = "socket";
        StandardOutput = "socket";
        StandardError = "journal";
        NoNewPrivileges = true;
        TimeoutStopSec = 5;
      };
      enabled = "${state}/enabled";
      connect =
        peer:
        pkgs.writeShellScript "tower-ssh-to-${peer}" ''
          set -eu
          ip=$(${resolve} ${peer})
          [[ $ip == "$(<${state}/${peer}/address)" ]] || exit 1
          exec ${socat} -t 30 STDIO "TCP4:$ip:${toString port},lowport,connect-timeout=8,so-bindtodevice=tailscale0"
        '';
      outgoing = peer: {
        systemd.sockets."tower-ssh-to-${peer}" = {
          wantedBy = [ "sockets.target" ];
          unitConfig.ConditionPathExists = [
            enabled
            "${state}/${peer}/address"
          ];
          socketConfig = socket // {
            ListenStream = "/run/tower-ssh-to-${peer}.sock";
            SocketMode = "0600";
            SocketUser = "agent";
            RemoveOnStop = true;
          };
        };
        systemd.services."tower-ssh-to-${peer}@" = {
          # A connection belongs to the socket that accepted it. Never
          # ask a configuration switch to restart it without its stream.
          restartIfChanged = false;
          partOf = [ "tower-ssh-to-${peer}.socket" ];
          unitConfig.ConditionPathExists = enabled;
          unitConfig.CollectMode = "inactive-or-failed";
          serviceConfig = stream // {
            ExecStart = connect peer;
            DynamicUser = true;
            ProtectHome = true;
            ProtectSystem = "strict";
            PrivateDevices = true;
            PrivateTmp = true;
            CapabilityBoundingSet = [ "CAP_NET_BIND_SERVICE" ];
            AmbientCapabilities = [ "CAP_NET_BIND_SERVICE" ];
            RestrictAddressFamilies = [
              "AF_INET"
              "AF_UNIX"
            ];
            IPAddressDeny = "any";
            IPAddressAllow = "100.64.0.0/10";
            TasksMax = 64; # includes the Tailscale CLI's Go threads
            MemoryMax = "128M";
          };
        };
      };
      task = config.systemd.services."agent-task@";
    in
    lib.mkMerge (
      map outgoing peers
      ++ [
        {
          assertions = [
            {
              assertion = config.networking.hostName == host;
              message = "Only ordinary Tower hosts can enable tower-ssh.";
            }
            {
              assertion = config.boot.kernel.sysctl."net.ipv4.ip_unprivileged_port_start" == 1024;
              message = "Tower SSH relies on reserved ports below 1024.";
            }
          ];
          environment.systemPackages = [ admin ];
          users.users.agent.packages = [ client ];
          systemd.tmpfiles.rules = [ "d ${state} 0711 root root -" ];

          # Reserve both the listener and the proxy source ports. The
          # ordinary account's LAN and tailnet firewall remains unchanged.
          boot.kernel.sysctl."net.ipv4.ip_unprivileged_port_start" = lib.mkDefault 1024;
          networking.firewall.interfaces.tailscale0.allowedTCPPorts = [ port ];
          systemd.sockets.tower-ssh-in = {
            wantedBy = [ "sys-subsystem-net-devices-tailscale0.device" ];
            unitConfig = {
              DefaultDependencies = false;
              ConditionPathExists = enabled;
            };
            conflicts = [ "shutdown.target" ];
            before = [ "shutdown.target" ];
            socketConfig = socket // {
              ListenStream = "0.0.0.0:${toString port}";
              BindToDevice = "tailscale0";
            };
          };

          # Never run the login server as root or enter a PAM login session.
          # Keep project access. Secondary KVM access belongs to tasks.
          systemd.services."tower-ssh-in@" = {
            inherit (agentUnit) bindsTo environment;
            restartIfChanged = false;
            # Wait for the mounted workspace, but let its initializer
            # refresh during a switch without tearing down a live login.
            wants = agentUnit.wants ++ lib.optional (host != "torrent") "agent-workspace.service";
            after = task.after ++ lib.optional (host != "torrent") "agent-workspace.service";
            unitConfig.RequiresMountsFor = "/home/agent";
            partOf = [ "tower-ssh-in.socket" ];
            unitConfig.ConditionPathExists = enabled;
            unitConfig.CollectMode = "inactive-or-failed";
            serviceConfig =
              agentUnit.serviceConfig
              // stream
              // {
                inherit (task.serviceConfig) ReadWritePaths;
                SupplementaryGroups =
                  if host == "torrent" then
                    task.serviceConfig.SupplementaryGroups
                  else
                    lib.remove "kvm" task.serviceConfig.SupplementaryGroups;
                LoadCredential = "host:${state}/keys/host";
                ExecStart = accept;
                # OpenSSH can exit 255 on a clean client disconnect.
                # Keep the raw result in the journal. Command completion
                # belongs to the calling SSH client, not this unit.
                Restart = "no";
              };
          };
        }
      ]
    );
in
{
  flake.modules.nixos.tower-ssh-torrent = link "torrent";
  flake.modules.nixos.tower-ssh-thinkpad = link "thinkpad";
  flake.modules.nixos.tower-ssh-homelab = link "homelab";
}
