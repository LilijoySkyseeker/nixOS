{
  pkgs,
  client,
  server,
  agentNode,
  impermanence,
  vars,
}:
let
  # Exercise the real CLI in the relay sandbox without joining a tailnet.
  peers = pkgs.writeShellScript "peer-status-fixture" ''
    read -r request
    [[ $request == "GET /localapi/v0/status "* ]] || exit 1
    while read -r line && [[ $line != $'\r' ]]; do :; done
    tag=tag:homelab
    if [[ -e /run/wrong-tag ]]; then tag=tag:other; fi
    printf 'HTTP/1.0 200 OK\r\nContent-Type: application/json\r\n\r\n'
    printf '{"BackendState":"Running","Peer":{"nodekey:%064d":{"DNSName":"homelab.taila4ae6c.ts.net.","TailscaleIPs":["100.64.1.1"],"Tags":["%s"]}}}' 1 "$tag"
  '';
in
pkgs.testers.runNixOSTest {
  name = "agent-project";
  defaults = {
    imports = [ agentNode ];
    networking.nftables.enable = false;
    environment.systemPackages = [
      pkgs.git
      pkgs.socat
      pkgs.netcat
    ];
    virtualisation.memorySize = 1536;
    virtualisation.writableStore = true;
    nix.settings.experimental-features = [
      "nix-command"
      "flakes"
    ];
    boot.kernelModules = [ "8021q" ];
  };
  nodes.archive = {
    boot.supportedFilesystems = [ "zfs" ];
    boot.zfs.forceImportRoot = false;
    networking.hostId = "deadbeef";
    virtualisation.emptyDiskImages = [ 3072 ];
    specialisation.activate.configuration = {
      imports = [
        server
        impermanence
      ];
      environment.persistence."/nix/state" = {
        enable = true;
        directories = [
          {
            directory = "/var/lib/agent-project";
            user = "agent-project";
            group = "agent-project";
            mode = "0700";
          }
        ];
      };
    };
  };
  nodes.pc = {
    imports = [ client ];
    systemd.sockets.peer-fixture = {
      wantedBy = [ "sockets.target" ];
      socketConfig = {
        Accept = true;
        ListenStream = "/run/tailscale/tailscaled.sock";
      };
    };
    systemd.services."peer-fixture@".serviceConfig = {
      StandardInput = "socket";
      StandardOutput = "socket";
      ExecStart = peers;
    };
  };

  testScript = ''
    import shlex
    start_all()
    def agent(cmd):
        return "su -s /bin/sh agent -c " + shlex.quote("export PATH=/etc/profiles/per-user/agent/bin:/run/current-system/sw/bin; cd ~/work/repos && " + cmd)

    for host, ip in [(archive, "100.64.1.1"), (pc, "${vars.tailnetIPv4.thinkpad}")]:
        host.wait_for_unit("multi-user.target")

        host.succeed(f"ip link add link eth1 name tailscale0 type vlan id 78; ip addr add {ip}/10 dev tailscale0; ip link set tailscale0 up")
        if host == archive:
            archive.succeed("zpool create -m none zroot /dev/vdb && zfs create -p -o mountpoint=/nix/state zroot/local/state")
            archive.succeed("/run/current-system/specialisation/activate/bin/switch-to-configuration test 2>&1")
            archive.succeed("mountpoint /var/lib/agent-project")
            archive.wait_for_unit("agent-project-quota.service")
            archive.succeed("test $(zfs get -Hp -o value userquota@${toString vars.agentProjectUid} zroot/local/state) = 1073741824")
            quota_run = archive.succeed("systemctl show -p InvocationID agent-project-quota")
        host.wait_for_unit("agent-project.socket")
        host.fail("su nobody -s /bin/sh -c 'socat - UNIX-CONNECT:/run/agent-project.sock </dev/null'")
        host.fail(agent("test -r /var/lib/agent-project/host-status.git/config"))
    archive.wait_for_unit("agent-project-peer.socket", timeout=30)
    archive.succeed(agent("agent-project status | grep 'Homelab: empty'"))
    archive.fail(agent("agent-project clone"))
    archive.succeed(agent("test ! -e host-status"))
    archive.succeed(agent("agent-project init && cd host-status && nix run --offline .#job | grep archive && agent-project push"))
    archive.fail(agent("agent-project init"))
    pc.succeed(agent("agent-project status | grep refs/heads/main"))
    pc.succeed("touch /run/wrong-tag")
    pc.fail(agent("timeout 15 agent-project status"))
    pc.succeed("unlink /run/wrong-tag")
    # A different peer on the same interface, even with a low source port.
    pc.succeed("ip addr del ${vars.tailnetIPv4.thinkpad}/10 dev tailscale0 && ip addr add 100.64.1.22/10 dev tailscale0")
    pc.succeed("ping -c 1 100.64.1.1")
    pc.fail(agent("timeout 15 agent-project status"))
    pc.succeed("ip addr del 100.64.1.22/10 dev tailscale0 && ip addr add ${vars.tailnetIPv4.thinkpad}/10 dev tailscale0")
    pc.succeed(agent("agent-project status | grep refs/heads/main"))
    pc.succeed("ping -c 1 100.64.1.1")
    pc.fail("nc -zw 2 archive 9419")
    pc.fail("timeout 5 git ls-remote git://100.64.1.1:9419/host-status.git")
    pc.fail(agent("nc -zw 2 100.64.1.1 9419"))
    pc.succeed(agent("agent-task start handoff -- /bin/sh -ec 'agent-project clone && cd host-status && grep starter README.md && nix run --offline .#job | grep pc && echo second >>README.md && git commit -am second && agent-project push'"))
    pc.wait_until_succeeds("grep -q 'exited' /home/agent/.local/state/agent-task/handoff/log", timeout=45)
    pc.succeed("cat /home/agent/.local/state/agent-task/handoff/log >&2; grep -q 'exited 0' /home/agent/.local/state/agent-task/handoff/log")
    archive.succeed(agent("cd host-status && agent-project fetch && git merge --ff-only FETCH_HEAD && grep second README.md"))
    archive.succeed("test -f /nix/state/var/lib/agent-project/host-status.git/config")
    # Bypass the convenience wrapper and check the server's own policy.
    raw = "cd host-status && export GIT_PROXY_COMMAND=/tmp/test-proxy && git push origin "
    archive.succeed("printf '#!/bin/sh\\nexec socat STDIO UNIX-CONNECT:/run/agent-project.sock\\n' >/tmp/test-proxy; chmod 755 /tmp/test-proxy")
    archive.succeed(agent("cd host-status && git remote add origin git://agent-project.invalid/host-status.git && GIT_PROXY_COMMAND=/tmp/test-proxy git ls-remote origin | grep main"))
    for refspec in ["+HEAD~:refs/heads/main", ":refs/heads/main", "HEAD:refs/heads/other"]:
        archive.fail(agent(raw + refspec))
    archive.succeed(agent("cd host-status && git reset --hard HEAD~"))
    archive.fail(agent("cd host-status && agent-project push"))
    archive.succeed(agent("cd host-status && agent-project fetch && git show FETCH_HEAD:README.md | grep second"))
    # Incoming size cap is enforced on the server, not by the wrapper.
    pc.succeed(agent("cd host-status && head -c 34M /dev/urandom >bulk && git add bulk && git commit -m oversized"))
    pc.fail(agent("agent-project push >reject.log 2>&1"))
    pc.succeed(agent("grep -i 'maximum allowed size' reject.log"))
    pc.succeed(agent("cd host-status && agent-project fetch && test $(git rev-parse FETCH_HEAD) = $(git rev-parse HEAD~)"))
    assert archive.succeed("systemctl show -p InvocationID agent-project-quota") == quota_run
    archive.succeed("zpool sync zroot; test $(zfs get -Hp -o value userused@${toString vars.agentProjectUid} zroot/local/state) -gt 0")
    pc.succeed("ip link del tailscale0")
    pc.fail(agent("timeout 15 agent-project status >offline.log 2>&1"))
    pc.succeed(agent("grep -F \"Local: $(git -C host-status rev-parse HEAD)\" offline.log && grep 'remote revision unknown' offline.log"))
    pc.succeed(agent("cd host-status && grep second README.md && git fsck && nix run --offline .#job | grep pc"))
  '';
}
