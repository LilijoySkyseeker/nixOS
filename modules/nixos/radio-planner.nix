# The host owns the socket and the Serve session. The private flake and its
# study stay on torrent, pinned independently of the system closure.
{
  flake.modules.nixos."radio-planner" =
    {
      agentUnit,
      config,
      lib,
      pkgs,
      ...
    }:
    let
      state = "/home/agent/.local/state/radio-planner";
      socket = "/run/radio-planner.sock";
      # On boot the same check gates the first Serve session. For a release,
      # the caller supplies the expected package instead of trusting the selection.
      probe = pkgs.writeShellScript "radio-planner-probe" ''
        set -eu
        if [[ $# == 0 ]]; then
          read -r release _ < ${state}/verified
          set -- ${socket} "$release"
        fi
        id=$(${pkgs.curl}/bin/curl --disable --fail --silent --show-error --max-time 15 --noproxy '*' \
          --unix-socket "$1" http://localhost/api/study -o /dev/null \
          --write-out '%{http_code} %header{x-radio-release}')
        [[ $id == "200 ''${2##*/}" ]] || { echo 'unexpected Radio Planner release' >&2; exit 1; }
      '';
      run = pkgs.writeShellScript "radio-planner-run" ''
        set -eu
        release=$1
        # Run both probes and live builds with the same isolation.
        exec ${pkgs.bubblewrap}/bin/bwrap \
          --unshare-all --die-with-parent --new-session --clearenv \
          --ro-bind /nix/store /nix/store --dev /dev --proc /proc --chdir / \
          --setenv RADIO_RELEASE_ID "''${release##*/}" \
          -- "$release/bin/radio-planner" --unix-stdin
      '';
    in
    {
      systemd.sockets.radio-planner = {
        description = "Private Radio Planner HTTP listener";
        wantedBy = [ "sockets.target" ];
        # No activation path back to a deliberately stopped firewall.
        inherit (agentUnit) bindsTo;
        after = agentUnit.bindsTo;
        socketConfig = {
          ListenStream = socket;
          SocketGroup = "agent";
          SocketMode = "0660";
          RemoveOnStop = true;
        };
      };

      systemd.services.radio-planner = {
        description = "Radio Planner";
        inherit (agentUnit) wantedBy wants;
        bindsTo = agentUnit.bindsTo ++ [ "radio-planner.socket" ];
        after = agentUnit.after ++ [ "radio-planner.socket" ];
        serviceConfig = agentUnit.serviceConfig // {
          # Resolve the verified selection only after dropping privileges.
          ExecCondition = "${pkgs.coreutils}/bin/test -s ${state}/verified";
          ExecStart = pkgs.writeShellScript "radio-planner-start" ''
            read -r release _ < ${state}/verified || exit 1
            exec ${run} "$release"
          '';
          ExecStartPost = probe;
          StandardInput = "socket";
          StandardOutput = "journal";
          RestartSec = 3;
          WorkingDirectory = "/";
          PrivateNetwork = true;
          ProtectHome = "read-only";
          ReadWritePaths = [ ];
          BindPaths = [ ];
          DeviceAllow = [ ];
          SupplementaryGroups = [ ];
        };
      };

      # Run in the foreground. A dead process or daemon loses just this
      # session. Serialize the initial Serve config edits with Paseo's.
      systemd.services.radio-planner-serve = {
        description = "Radio Planner HTTPS on the tailnet";
        wantedBy = [ "radio-planner.service" ];
        bindsTo = [ "radio-planner.socket" ];
        after = [
          "radio-planner.service"
          "radio-planner.socket"
          "tailscaled-autoconnect.service"
          "paseo-tailscale-serve.service"
        ];
        serviceConfig = {
          # Only start after an actual release. Keep the session across
          # app restarts while the system-owned listener is still present.
          ExecCondition = "${pkgs.systemd}/bin/systemctl is-active --quiet radio-planner.service";
          ExecStart = "${lib.getExe' config.services.tailscale.package "tailscale"} serve --https=4187 unix:${socket}";
          Restart = "always";
          RestartSec = 10;
        };
      };

      users.users.agent.packages = [
        (pkgs.writeShellApplication {
          name = "radio-planner-release";
          runtimeInputs = with pkgs; [
            coreutils
            config.nix.package
            procps
            systemd
            util-linux
          ];
          text = ''
            state=${state}
            run=${run}
            probe=${probe}
            socket=${socket}
          ''
          + builtins.readFile ./radio-planner-release.sh;
        })
      ];
    };
}
