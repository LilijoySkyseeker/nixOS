# One explicit, private handoff. No network mounts or background sync.
{ config, ... }:
let
  inherit (config.flake) vars;
  tools = config.flake.pkgsUnstable;
  socket = "/run/agent-project.sock";
  port = 9419;
  store = "/var/lib/agent-project";
  repo = "${store}/host-status.git";
  # Both ends use the PCs' Git, including receive-pack on Homelab.
  git = "${tools.git}/bin/git";
  connection = {
    StandardInput = "socket";
    StandardOutput = "socket";
    StandardError = "journal";
    NoNewPrivileges = true;
    ProtectSystem = "strict";
    ProtectHome = true;
    PrivateDevices = true;
    PrivateTmp = true;
    ProtectProc = "invisible";
    MemoryMax = "256M";
    TasksMax = 32;
    RuntimeMaxSec = 180;
    UMask = "0077";
  };
  listener = {
    Accept = true;
    MaxConnections = 4;
    TriggerLimitIntervalSec = 0;
  };
  common =
    { pkgs, ... }:
    let
      proxy = pkgs.writeShellScript "agent-project-proxy" ''
        exec ${pkgs.socat}/bin/socat -t 30 STDIO UNIX-CONNECT:${socket}
      '';
      client = pkgs.writeShellApplication {
        name = "agent-project";
        runtimeInputs = [ pkgs.coreutils ];
        text = ''
          export GIT_PROXY_COMMAND=${proxy}
          url=git://agent-project.invalid/host-status.git
          if (( $# != 1 )); then set -- help; fi
          cd "$HOME/work/repos"
          case "$1" in
            init)
              # Never overlay an existing checkout or implicitly share a file.
              mkdir host-status
              cd host-status
              ${git} init --initial-branch=main
              cp -r ${../../files/host-status}/. .
              chmod u+w README.md status.sh flake.nix
              ${git} add README.md status.sh flake.nix
              exec ${git} commit -m 'Show the running and installed configuration revisions' ;;
            clone)
              ${git} ls-remote --exit-code "$url" refs/heads/main >/dev/null ||
                { echo 'Cannot verify a main branch on Homelab. Check agent-project status.' >&2; exit 1; }
              exec ${git} clone --no-tags "$url" host-status ;;
            status)
              if [[ -d host-status/.git ]]; then
                local_head=$(${git} -C host-status rev-parse --verify HEAD)
                echo "Local: $local_head"
                ${git} -C host-status status --short
              else
                echo 'Local: no checkout'
              fi
              remote=$(${git} ls-remote "$url" refs/heads/main) ||
                { echo 'Homelab: unavailable, remote revision unknown' >&2; exit 1; }
              echo "Homelab: ''${remote:-empty}" ;;
            fetch) cd host-status; exec ${git} fetch --no-tags "$url" refs/heads/main ;;
            push)
              cd host-status
              [[ $(${git} rev-parse --show-toplevel) == "$HOME/work/repos/host-status" ]] ||
                { echo 'Only push from ~/work/repos/host-status' >&2; exit 1; }
              exec ${git} -c push.followTags=false push --recurse-submodules=no "$url" HEAD:refs/heads/main ;;
            *) echo 'usage: agent-project init|clone|status|fetch|push' >&2; exit 2 ;;
          esac
        '';
      };
    in
    {
      users.users.agent.packages = [ client ];
      systemd.sockets.agent-project = {
        wantedBy = [ "sockets.target" ];
        socketConfig = listener // {
          ListenStream = socket;
          SocketMode = "0600";
          SocketUser = "agent";
          RemoveOnStop = true;
        };
      };
    };
in
{
  flake.modules.nixos.agent-project-client =
    { config, pkgs, ... }:
    let
      # Resolve the exact peer from tailscaled, never from the local network's DNS.
      connect = pkgs.writeShellScript "connect-agent-project" ''
        set -euo pipefail
        peer=$(${config.services.tailscale.package}/bin/tailscale status --json |
          ${pkgs.jq}/bin/jq -er '
            [.Peer[] | select(.DNSName == "homelab.taila4ae6c.ts.net." and (.Tags | index("tag:homelab")))
              | .TailscaleIPs[] | select(test("^100[.][0-9]+[.][0-9]+[.][0-9]+$"))]
            | select(length == 1) | .[0]')
        exec ${pkgs.socat}/bin/socat -t 30 STDIO "TCP4:$peer:${toString port},lowport,connect-timeout=10,so-bindtodevice=tailscale0"
      '';
    in
    {
      imports = [ common ];
      # The peer only accepts connections from a reserved source port.
      boot.kernel.sysctl."net.ipv4.ip_unprivileged_port_start" = 1024;
      systemd.services."agent-project@" = {
        unitConfig.CollectMode = "inactive-or-failed";
        serviceConfig = connection // {
          ExecStart = connect;
          DynamicUser = true;
          CapabilityBoundingSet = [ "CAP_NET_BIND_SERVICE" ];
          AmbientCapabilities = [ "CAP_NET_BIND_SERVICE" ];
          RestrictAddressFamilies = [
            "AF_UNIX"
            "AF_INET"
          ];
          IPAddressDeny = "any";
          IPAddressAllow = "100.64.0.0/10";
        };
      };
    };

  flake.modules.nixos.agent-project-server =
    { config, pkgs, ... }:
    let
      hooks = pkgs.linkFarm "agent-project-hooks" {
        update = pkgs.writeShellScript "agent-project-update" ''
          test "$1" = refs/heads/main
        '';
      };
      serve = pkgs.writeShellScript "serve-agent-project" ''
        set -eu
        if [[ $1 == peer ]]; then
          case "$REMOTE_ADDR" in
            ${vars.tailnetIPv4.torrent}|${vars.tailnetIPv4.thinkpad}) ;;
            *) exit 1 ;;
          esac
          (( REMOTE_PORT > 0 && REMOTE_PORT < 1024 )) || exit 1
        fi
        exec ${git} -c core.hooksPath=${hooks} -c receive.denyDeletes=true \
          -c receive.denyNonFastForwards=true -c receive.fsckObjects=true \
          -c receive.maxInputSize=32m -c receive.autogc=false \
          daemon --inetd --log-destination=stderr --export-all --enable=receive-pack \
          --strict-paths --base-path=${store} ${repo}
      '';
      localOnly = {
        User = "agent-project";
        Group = "agent-project";
        PrivateNetwork = true;
        RestrictAddressFamilies = [ "AF_UNIX" ];
        ReadWritePaths = [ store ];
        InaccessiblePaths = [
          "-/storage"
          "-/storage-bulk"
          "-/nix/state"
          "-/run/secrets"
        ];
      };
      session = mode: {
        unitConfig.CollectMode = "inactive-or-failed";
        requires = [ "agent-project-init.service" ];
        after = [ "agent-project-init.service" ];
        serviceConfig =
          connection
          // localOnly
          // {
            ExecStart = "${serve} ${mode}";
          };
      };
    in
    {
      imports = [ common ];
      users.groups.agent-project = { };
      users.users.agent-project = {
        isSystemUser = true;
        group = "agent-project";
        uid = vars.agentProjectUid;
      };
      # A connection must never trigger the fleet-wide ZFS property job.
      # Apply only this UID's quota on activation, independently of zbackup.
      systemd.services.agent-project-quota = {
        wantedBy = [ "multi-user.target" ];
        unitConfig.RequiresMountsFor = "/nix/state";
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          ExecStart = "${config.boot.zfs.package}/bin/zfs set userquota@${toString vars.agentProjectUid}=1G zroot/local/state";
        };
      };
      systemd.services.agent-project-init = {
        requires = [ "agent-project-quota.service" ];
        after = [ "agent-project-quota.service" ];
        unitConfig.RequiresMountsFor = store;
        unitConfig.AssertPathIsMountPoint = store;
        serviceConfig = localOnly // {
          Type = "oneshot";
          RemainAfterExit = true;
          ProtectHome = true;
          ProtectSystem = "strict";
          NoNewPrivileges = true;
          UMask = "0077";
          ExecStart = "${git} init --bare --initial-branch=main ${repo}";
        };
      };
      systemd.services."agent-project@" = session "local";
      systemd.services."agent-project-peer@" = session "peer";
      networking.firewall.interfaces.tailscale0.allowedTCPPorts = [ port ];
      systemd.paths.agent-project-peer = {
        wantedBy = [ "multi-user.target" ];
        pathConfig = {
          PathExists = "/sys/class/net/tailscale0";
          Unit = "agent-project-peer.socket";
        };
      };
      systemd.sockets.agent-project-peer = {
        # The device wants us when it appears. The path covers a live
        # switch where tailscale0 was already up before the unit existed.
        wantedBy = [ "sys-subsystem-net-devices-tailscale0.device" ];
        unitConfig.DefaultDependencies = false;
        conflicts = [ "shutdown.target" ];
        before = [ "shutdown.target" ];
        socketConfig = listener // {
          ListenStream = "0.0.0.0:${toString port}";
          BindToDevice = "tailscale0";
        };
      };
    };
}
