# Independent, on-demand Paseo for machines without Torrent's model stack.
{ config, ... }:
let
  account = config.flake.modules.nixos.agent-secondary-user;
  tools = config.flake.pkgsUnstable;
  agentNodeUid = config.flake.vars.agentNodeUid;
  paseo = import ../../files/paseo.nix tools;
in
{
  flake.modules.nixos.agent-node =
    {
      config,
      lib,
      pkgs,
      agentUnit,
      ...
    }:
    let
      passwordFile = "/var/lib/agent-paseo/password";
      managed = pkgs.writeText "agent-paseo.json" (
        builtins.toJSON {
          daemon = {
            listen = "127.0.0.1:6767";
            hostnames = [ "${config.networking.hostName}.taila4ae6c.ts.net" ];
            relay.enabled = false;
            mcp.injectIntoAgents = false;
          };
          features.webUi.enabled = false;
          # Follow the current profile across switches and garbage collection.
          agents.providers = {
            claude.command = [ "/etc/profiles/per-user/agent/bin/claude" ];
            codex.command = [ "/etc/profiles/per-user/agent/bin/codex" ];
          };
        }
      );
      # Start with the host's policy on every launch, even after rotation.
      configure = pkgs.writeShellScript "configure-paseo" ''
        set -euo pipefail
        umask 077
        d=/home/agent/.paseo
        mkdir -p "$d"
        tmp=$(mktemp "$d/config.XXXXXX")
        trap 'rm -f "$tmp"' EXIT
        ${lib.getExe pkgs.jq} -e --rawfile hash "$CREDENTIALS_DIRECTORY/password" '
          ($hash | rtrimstr("\n")) as $pw
          | if ($pw | test("^[$]2[aby][$]12[$][./A-Za-z0-9]{53}$"))
            then .daemon.auth.password = $pw else error("invalid Paseo password hash") end
        ' ${managed} > "$tmp"
        mv -fT "$tmp" "$d/config.json"
      '';
      setPassword = pkgs.writeShellApplication {
        name = "agent-paseo-password";
        runtimeInputs = [
          pkgs.apacheHttpd
          pkgs.coreutils
          pkgs.systemd
        ];
        text = ''
          if (( EUID != 0 )); then echo 'Run as root' >&2; exit 1; fi
          umask 077
          tmp=$(mktemp /var/lib/agent-paseo/.password.XXXXXX)
          trap 'rm -f "$tmp"' EXIT
          export LC_ALL=C
          IFS= read -rsp 'New Paseo password: ' password
          echo
          IFS= read -rsp 'Repeat password: ' repeat
          echo
          if [[ $password != "$repeat" || -z $password ]] || (( ''${#password} > 72 )); then
            echo 'Use matching passwords of 1 to 72 bytes' >&2
            exit 1
          fi
          printf '%s\n' "$password" | htpasswd -niBC 12 paseo | cut -d: -f2 | head -n1 > "$tmp"
          test -s "$tmp"
          mv -fT "$tmp" ${passwordFile}
          systemctl restart paseo.service
        '';
      };
    in
    {
      imports = [ account ];
      users.users.agent.packages = [ paseo ];
      environment.systemPackages = [ setPassword ];
      systemd.tmpfiles.rules = [ "d /var/lib/agent-paseo 0700 root root -" ];
      # No user manager outside the bounded service slice, even if logind
      # would let this account enable lingering.
      systemd.services."user@${toString agentNodeUid}".enable = false;
      security.polkit.extraConfig = ''
        polkit.addRule(function(action, subject) {
          if (subject.user == "agent" && action.id == "org.freedesktop.login1.set-self-linger")
            return polkit.Result.NO;
        });
      '';

      # A live switch can run the system tmpfiles pass before the new
      # persistent bind mount is in place. Populate the visible tree too.
      systemd.services.agent-workspace = {
        description = "Initialize the mounted agent workspace";
        unitConfig.RequiresMountsFor = "/home/agent";
        wantedBy = [ "multi-user.target" ];
        after = [ "systemd-tmpfiles-setup.service" ];
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          ExecStart = "${pkgs.systemd}/bin/systemd-tmpfiles --create --prefix=/home/agent";
        };
      };
      systemd.services.claude-agent-settings = {
        requires = [ "agent-workspace.service" ];
        after = [ "agent-workspace.service" ];
      };
      systemd.services.codex-agent-config = {
        requires = [ "agent-workspace.service" ];
        after = [ "agent-workspace.service" ];
      };
      systemd.services.paseo = agentUnit // {
        requires = [ "agent-workspace.service" ];
        unitConfig.RequiresMountsFor = "/var/lib/agent-paseo";
        description = "Paseo for the independent agent workspace";
        after = agentUnit.after ++ [
          "agent-workspace.service"
          "claude-agent-settings.service"
          "codex-agent-config.service"
        ];
        wants = agentUnit.wants ++ [ "paseo-tailscale-serve.service" ];
        unitConfig.ConditionPathExists = passwordFile;
        restartIfChanged = false;
        serviceConfig = agentUnit.serviceConfig // {
          Type = "exec";
          LoadCredential = "password:${passwordFile}";
          ExecStartPre = configure;
          ExecStart = "${lib.getExe paseo} daemon run";
        };
      };
      # Foreground serve withdraws the route when the unit stops.
      systemd.services.paseo-tailscale-serve = {
        description = "Tailnet-only Paseo endpoint";
        bindsTo = [ "paseo.service" ];
        partOf = [ "paseo.service" ];
        after = [
          "paseo.service"
          "tailscaled-autoconnect.service"
        ];
        unitConfig.ConditionPathExists = passwordFile;
        serviceConfig = {
          ExecStart = "${lib.getExe' config.services.tailscale.package "tailscale"} serve --https=6767 http://127.0.0.1:6767";
          Restart = "always";
          RestartSec = 10;
        };
      };
    };
}
