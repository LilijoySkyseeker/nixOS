{
  pkgs,
  agentNode,
  impermanence ? null,
}:
let
  # Offline Git flake. Both versions run through the real Nix daemon.
  fixture = pkgs.writeText "test-flake.nix" ''
    {
      outputs = { self }: {
        apps.x86_64-linux.job = {
          type = "app";
          program = "${pkgs.hello}/bin/hello";
        };
      };
    }
  '';
  probe = pkgs.writeShellScript "agent-probe" ''
    set -eux
    test "$(id -un)" = agent
    test ! -r /storage/marker
    test ! -r /nix/state/marker
    test ! -r /home/lilijoy/marker
    # The tool is present even on builders without nested virtualization.
    agent-vm init sample
    test -s /home/agent/work/repos/vm-sample/flake.lock
    if agent-vm init sample; then exit 1; fi
    mkdir /home/agent/.local/state/agent-vm/sample
    if agent-vm install sample; then exit 1; fi
    test ! -e /home/agent/.local/state/agent-vm/sample/data.raw
    if test -c /dev/kvm; then
      (exec 3<>/dev/kvm)
      touch /home/agent/work/kvm-open
    fi
    test ! -e /dev/net/tun
    test ! -e /dev/dri
    test ! -e /home/agent/vault
    command -v claude codex gh paseo
    if curl -fsS --max-time 3 http://127.0.0.1:8123; then exit 1; fi
    cd /home/agent/work/projects
    git init smoke
    cd smoke
    cp ${fixture} flake.nix
    chmod u+w flake.nix
    git add flake.nix
    git commit -m first
    nix run --offline .#job
    sed -i 's|${pkgs.hello}/bin/hello|${pkgs.coreutils}/bin/echo|' flake.nix
    git commit -am second
    nix run --offline .#job -- second-version
    touch /home/agent/work/passed
  '';
in
pkgs.testers.runNixOSTest {
  name = if impermanence == null then "agent-node" else "agent-node-switch";
  nodes.machine = { lib, ... }: {
    imports = pkgs.lib.optional (impermanence == null) agentNode;
    specialisation = lib.optionalAttrs (impermanence != null) {
      activate.configuration = {
        imports = [
          agentNode
          impermanence
        ];
        environment.persistence."/nix/state" = {
          enable = true;
          directories = [
            {
              directory = "/home/agent";
              user = "agent";
              group = "agent";
              mode = "0700";
            }
            {
              directory = "/var/lib/agent-paseo";
              mode = "0700";
            }
          ];
        };
        systemd.services.paseo-tailscale-serve.serviceConfig.ExecStart =
          lib.mkForce "${pkgs.coreutils}/bin/sleep infinity";
      };
    };
    networking.nftables.enable = false;
    virtualisation.memorySize = 3072;
    virtualisation.writableStore = true;
    nix.settings.experimental-features = [
      "nix-command"
      "flakes"
    ];
    environment.systemPackages = [
      pkgs.curl
      pkgs.jq
      pkgs.util-linux
    ];
    systemd.tmpfiles.rules = map (p: "f ${p}/marker 0644 root root - secret") [
      "/storage"
      "/nix/state"
      "/home/lilijoy"
    ];
    systemd.services.marker = {
      wantedBy = [ "multi-user.target" ];
      serviceConfig.ExecStart = "${pkgs.python3}/bin/python3 -m http.server 8123 --bind 127.0.0.1 --directory /storage";
    };
    # No tailnet in a test VM. Keep the real unit's dependency graph.
    systemd.services.paseo-tailscale-serve = lib.mkIf (impermanence == null) {
      serviceConfig.ExecStart = lib.mkForce "${pkgs.coreutils}/bin/sleep infinity";
    };
  };
  testScript = ''
    machine.start()
    machine.wait_for_unit("multi-user.target")
    ${pkgs.lib.optionalString (impermanence != null) ''
      machine.fail("id agent")
      machine.succeed("/run/current-system/specialisation/activate/bin/switch-to-configuration test 2>&1")
      machine.succeed("mountpoint /home/agent && mountpoint /var/lib/agent-paseo")
      machine.succeed("test -f /nix/state/home/agent/.codex/AGENTS.md && test -s /nix/state/home/agent/.codex/config.toml")
    ''}
    machine.fail("systemctl start user@1919.service")
    machine.fail("systemctl is-active paseo")
    machine.fail("systemctl is-active paseo-tailscale-serve")
    machine.fail("id lilijoy")
    machine.succeed("test -d /home/agent/work/repos && test ! -e /home/agent/vault")
    machine.fail("su agent -s /bin/sh -c 'command -v web-research-guide'")
    machine.succeed("test ! -e /home/agent/.agents/skills/web-research && test ! -e /home/agent/.claude/skills/web-research")
    machine.succeed("test -r /storage/marker && test -r /nix/state/marker && test -r /home/lilijoy/marker")
    machine.wait_for_open_port(8123)
    machine.succeed("curl -fsS 127.0.0.1:8123/marker")
    machine.succeed("printf 'vm-secret\\nvm-secret\\n' | agent-paseo-password")
    machine.wait_for_open_port(6767, timeout=120)
    machine.wait_for_unit("paseo-tailscale-serve.service")
    url = 'http://127.0.0.1:6767/api/status'
    assert machine.succeed(f"curl -s -o /dev/null -w '%{{http_code}}' {url}").strip() == "401"
    machine.succeed(f"curl -fsS -H 'Authorization: Bearer vm-secret' {url}")
    machine.succeed("jq -e '.daemon.relay.enabled == false' /home/agent/.paseo/config.json")
    machine.succeed("cd /home/agent/work && su agent -s /bin/sh -c 'agent-task start probe -- ${probe}'")
    machine.wait_until_succeeds("test -f /home/agent/work/passed || grep -q exited /home/agent/.local/state/agent-task/probe/log", timeout=60)
    machine.succeed("cat /home/agent/.local/state/agent-task/probe/log >&2; test -f /home/agent/work/passed")
    machine.succeed("grep -F 'Hello, world!' /home/agent/.local/state/agent-task/probe/log")
    machine.succeed("grep -Fx second-version /home/agent/.local/state/agent-task/probe/log")
    machine.succeed("test ! -e /proc/$(systemctl show -P MainPID paseo)/root/dev/kvm")
    machine.succeed("! id -nG agent | grep -w kvm")
    if machine.execute("test -c /dev/kvm")[0] == 0:
        machine.succeed("test -f /home/agent/work/kvm-open")
    machine.succeed("systemctl stop paseo")
    machine.fail("systemctl is-active paseo-tailscale-serve")
    machine.succeed("echo bad >/var/lib/agent-paseo/password")
    machine.fail("systemctl start paseo")
    machine.fail("systemctl is-active paseo-tailscale-serve")
  '';
}
