# All agent accounts, systemd limits, firewalls, brokers and OpenSSH are
# real. An isolated VLAN and Tailscale status fixture replace the tailnet.
{
  pkgs,
  desktopPkgs,
  modules,
  vars,
}:
let
  addresses = vars.tailnetIPv4 // {
    homelab = "100.64.1.1";
  };
  names = builtins.attrNames addresses;
  fixture =
    name:
    let
      others = pkgs.lib.remove name names;
      view = builtins.toJSON {
        BackendState = "Running";
        Self.TailscaleIPs = [ addresses.${name} ];
        Peer = builtins.listToAttrs (
          pkgs.lib.imap1 (i: peer: {
            name = "nodekey:${pkgs.lib.fixedWidthString 64 "0" (toString i)}";
            value = {
              DNSName = "${peer}.taila4ae6c.ts.net.";
              TailscaleIPs = [ addresses.${peer} ];
              Tags = [ "tag:${peer}" ];
            };
          }) others
        );
      };
      reply = pkgs.writeShellScript "peer-map" ''
        read -r request
        [[ $request == "GET /localapi/v0/status "* ]] || exit 1
        while read -r line && [[ $line != $'\r' ]]; do :; done
        view='${view}'
        if [[ -e /run/wrong-tag ]]; then view="''${view//tag:/other:}"; fi
        printf 'HTTP/1.0 200 OK\r\nContent-Type: application/json\r\nConnection: close\r\n\r\n%s' "$view"
      '';
    in
    {
      imports = [
        modules."tower-ssh-${name}"
        (if name == "torrent" then modules.agent-user else modules.agent-node)
      ]
      ++ pkgs.lib.optional (name != "homelab") modules.agent-project-client;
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
    };
in
pkgs.testers.runNixOSTest {
  name = "tower-ssh";
  node.pkgsReadOnly = false;
  defaults = {
    nixpkgs.config.allowUnfree = true;
    networking.nftables.enable = false;
    services.openssh.enable = true;
    security.polkit.enable = true;
    networking.firewall.allowedTCPPorts = [ ];
    virtualisation.memorySize = 2048;
    virtualisation.cores = 4;
    boot.kernelModules = [ "8021q" ];
    environment.systemPackages = [
      pkgs.netcat
      pkgs.socat
      pkgs.jq
    ];
    # Reproduce the existing project module's per-service access.
    users.groups.tower-editors = { };
    systemd.services."agent-task@".serviceConfig = {
      SupplementaryGroups = [ "tower-editors" ];
      ReadWritePaths = [ "-/tower/Projects/fleet-status" ];
    };
    systemd.tmpfiles.rules = [
      "d /tower/Projects/fleet-status 2770 root tower-editors -"
      "f /home/owner/marker 0600 root root - private"
    ];
  };
  nodes.torrent = {
    imports = [ (fixture "torrent") ];
    users.users.${vars.username}.isNormalUser = true;
    nixpkgs.overlays = [ (_: _: { inherit (desktopPkgs) curl-impersonate; }) ];
  };
  nodes.homelab = { lib, ... }: {
    imports = [ (fixture "homelab") ];
    # Switch a live relay to a generation changing both service templates
    # and the secondary workspace initializer.
    specialisation.update.configuration.systemd.services = {
      "tower-ssh-in@".environment.SWITCH_PROBE = "1";
      "tower-ssh-to-thinkpad@".environment.SWITCH_PROBE = "1";
      agent-workspace.environment.SWITCH_PROBE = "1";
    };
    # Offline synthetic provider for a complete Paseo request/response.
    systemd.services.paseo.environment.PASEO_NODE_ENV = "development";
    systemd.services.paseo-tailscale-serve.serviceConfig.ExecStart =
      lib.mkForce "${pkgs.coreutils}/bin/sleep infinity";
  };
  nodes.thinkpad = fixture "thinkpad";
  testScript = ''
    ips = ${builtins.toJSON addresses}
  ''
  + builtins.readFile ./tower-ssh.py;
}
