# Exercise the real keeper, process sandbox, store and sockets. Substitute
# only the hypervisor so that individual guest failures are deterministic.
{ pkgs, worksModule }:
let
  qemu = pkgs.writeScript "works-test-guest" ''
    #!${pkgs.python3}/bin/python3 -I
    import os, pathlib, pwd, re, signal, socket, sys, time
    assert os.getuid() != 0 and not os.path.exists("/home/agent")
    assert socket.if_nameindex() == [(1, "lo")]
    assert not os.access("/nix/var/works", os.R_OK)
    assert not os.access("/run/works-admin.sock", os.W_OK)
    assert not os.access("/run/works-submit.sock", os.W_OK)
    assert not os.access("/run/works-a.sock", os.W_OK)
    assert not os.access("/run/works-b.sock", os.W_OK)
    assert not os.access("/run/works-drain.sock", os.W_OK)
    if sys.argv[1:] == ["--version"]:
        sys.exit(0)
    def option(name):
        return sys.argv[sys.argv.index(name) + 1]
    assert option("-machine") == "q35,accel=kvm"
    assert option("-monitor") == "none" and option("-m") == "768"
    assert "spawn=deny" in option("-sandbox")
    path = re.fullmatch(r"file=(/nix/store/[a-z0-9]{32}-works\.img),format=raw,if=virtio,snapshot=on,werror=report", option("-drive"))[1]
    name = pwd.getpwuid(os.getuid()).pw_name
    address = "/run/" + name + "/http"
    assert option("-netdev") == "user,id=net0,ipv6=off,restrict=on,hostfwd=unix:" + address + "-:8080"
    assert not os.access(path, os.W_OK)
    payload = pathlib.Path(path).read_bytes()
    if payload == b"linger":
        def retire(*_):
            pathlib.Path("/run/" + name + "/retiring").touch()
            time.sleep(2)
            sys.exit(0)
        signal.signal(signal.SIGTERM, retire)
    if payload == b"broken":
        sys.exit(1)
    with socket.socket(socket.AF_UNIX) as listener:
        listener.bind(address)
        listener.listen()
        checks = 0
        if payload == b"slow" or (payload == b"two" and os.path.exists("/run/stall-two")):
            time.sleep(45)
        while True:
            peer, _ = listener.accept()
            with peer:
                request = peer.recv(256)
                if request == b"hold":
                    peer.sendall(b"held\n")
                    peer.recv(1)
                    continue
                if request.startswith(b"GET /healthz "):
                    checks += 1
                code = b"503 Failed" if checks > 1 and payload == b"partial" else b"200 OK"
                peer.sendall(b"HTTP/1.0 " + code + b"\r\n\r\n" + payload)
  '';
in
pkgs.testers.runNixOSTest {
  name = "works";
  nodes.machine =
    { lib, ... }:
    {
      imports = [ worksModule ];
      myWorks.enable = true;
      virtualisation = {
        memorySize = 2048;
        cores = 3;
        writableStore = true;
        writableStoreUseTmpfs = false;
      };
      users.groups.agent = { };
      users.users = {
        agent = {
          isSystemUser = true;
          group = "agent";
        };
        lilijoy = {
          isNormalUser = true;
          extraGroups = [ "agent" ];
        };
      };
      nix.settings.allowed-users = [
        "agent"
        "@wheel"
      ];
      environment.systemPackages = [
        pkgs.curl
        pkgs.socat
        pkgs.jq
      ];
      systemd.services."works-a@".environment.WORKS_QEMU = lib.mkForce "${qemu}";
      systemd.services."works-b@".environment.WORKS_QEMU = lib.mkForce "${qemu}";
      # Make it easy for one reader to occupy every available connection.
      systemd.services.works-front.serviceConfig.ExecStart =
        lib.mkForce "${pkgs.systemd}/lib/systemd/systemd-socket-proxyd --connections-max=1 /run/works/current";
      specialisation.update.configuration.systemd.services.works.environment.SWITCH_PROBE = "1";
    };
  testScript = builtins.readFile ./works.py;
}
