# Requires nested KVM. Exercise the real secondary task broker without
# depending on a network, provider login or a compiler in the outer VM.
{
  host,
  pkgs,
  nixpkgs,
  agentNode,
}:
let
  marker = pkgs.writeTextDir "index.html" "host-only";
  guest =
    ((import ../files/agent-vm/guest/flake.nix).outputs { inherit nixpkgs; })
    .nixosConfigurations.workshop;
  candidate = module: (guest.extendModules { modules = [ module ]; }).config.system.build.toplevel;
  good = candidate { environment.etc."release".text = "new"; };
  broken = candidate {
    systemd.services.broken = {
      wantedBy = [ "multi-user.target" ];
      serviceConfig = {
        Type = "oneshot";
        ExecStart = "${pkgs.coreutils}/bin/false";
      };
    };
  };
  bad = candidate ({ lib, ... }: { services.openssh.settings.PermitRootLogin = lib.mkForce "no"; });
  # The builder creates the real image and both closures. A tiny fixture
  # returns their registered store paths to the offline guest project.
  fixture = pkgs.writeText "flake.nix" ''
    {
      outputs = { self }: let
        path = p: builtins.appendContext p { ''${p} = { path = true; }; };
      in {
        nixosConfigurations.workshop.config.system.build = {
          image = path "${guest.config.system.build.image}";
          toplevel = path (
            if builtins.pathExists ./bad then "${bad}"
            else if builtins.pathExists ./broken then "${broken}"
            else "${good}"
          );
        };
      };
    }
  '';
  exercise = pkgs.writeShellScript "exercise-guest" ''
    set -euxo pipefail
    test "$(uname -n)" = "${host}"
    test ! -e /dev/kvm
    test "$(curl -fsS http://127.0.0.1:6767/)" = host-only
    agent-vm init pilot
    cd ~/work/repos/vm-pilot
    nix flake metadata --offline --no-update-lock-file .
    cat ${fixture} >flake.nix
    nix flake lock --offline
    agent-vm install pilot
    agent-vm start pilot || { agent-task log vm-pilot; exit 1; }
    if agent-vm install pilot; then exit 1; fi
    agent-vm ssh pilot 'set -eu
      test "$(id -u)" = 0
      test ! -e /dev/kvm
      test ! -e /run/agent-task.sock
      test -z "$(findmnt -nr -t 9p,virtiofs)"
      test "$(findmnt -nM /srv -o SOURCE)" = /dev/vdb
      fstrim -v /
      fstrim -v /srv
      echo keep >/srv/marker
      touch /root/discard
      ip route replace default via 10.0.2.2
      if curl -fsS --max-time 2 http://10.0.2.2:6767/; then exit 1; fi'
    agent-vm deploy pilot
    agent-vm ssh pilot 'test "$(cat /etc/release)" = new'
    # Failed activation with working SSH must return to the selected
    # system before rolling back to the preceding generation.
    touch broken
    git add broken
    if agent-vm deploy pilot; then exit 1; fi
    agent-vm ssh pilot 'systemctl is-failed broken && test ! -e /etc/release'
    agent-vm rollback pilot
    agent-vm ssh pilot 'test "$(cat /etc/release)" = new'
    git rm -f broken
    agent-vm rollback pilot
    agent-vm ssh pilot 'test ! -e /etc/release'
    # A bad candidate should prevent fresh SSH logins without changing
    # the default boot. The task stop must deliver a power button event.
    agent-vm ssh pilot 'systemd-run -p ExecStop="/run/current-system/sw/bin/touch /srv/flushed" /run/current-system/sw/bin/sleep infinity'
    touch bad
    git add bad
    if agent-vm deploy pilot; then exit 1; fi
    if agent-vm ssh pilot true; then exit 1; fi
    agent-task stop vm-pilot
    agent-vm start pilot --agent-network
    agent-vm ssh pilot 'test "$(curl -fsS --max-time 5 http://10.0.2.2:6767/)" = host-only'
    agent-vm ssh pilot 'test ! -e /etc/release && test -f /root/discard && test -e /srv/flushed'
    agent-vm stop pilot
    agent-vm install pilot
    agent-vm start pilot
    agent-vm ssh pilot 'test -z "$(ip -4 route show default)" && test ! -e /root/discard && test "$(cat /srv/marker)" = keep'
    agent-vm stop pilot
    test ! -e ~/.local/state/agent-vm/pilot/ssh_config
  '';
in
pkgs.testers.runNixOSTest {
  name = "agent-vm-${host}";
  nodes.machine = { agentUnit, ... }: {
    imports = [ agentNode ];
    networking.hostName = host;
    networking.nftables.enable = false;
    virtualisation = {
      memorySize = 4096;
      cores = 3;
      writableStore = true;
    };
    nix.settings.experimental-features = [
      "nix-command"
      "flakes"
    ];
    # A service the ordinary agent can reach directly, but the guest cannot.
    systemd.services.marker = {
      wantedBy = [ "multi-user.target" ];
      serviceConfig.ExecStart = "${pkgs.python3}/bin/python3 -m http.server 6767 --bind 127.0.0.1 --directory ${marker}";
    };
    systemd.services.exercise = {
      inherit (agentUnit) environment;
      serviceConfig = agentUnit.serviceConfig // {
        Type = "oneshot";
        Restart = "no";
        TimeoutStartSec = 360;
        ExecStart = exercise;
      };
    };
  };
  testScript = ''
    machine.start()
    machine.wait_for_unit("multi-user.target")
    machine.succeed("test -c /dev/kvm")
    machine.wait_for_open_port(6767)
    machine.succeed("systemctl start exercise", timeout=390)
    machine.fail("systemctl is-active agent-task@vm-pilot")
  '';
}
