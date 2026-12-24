# Keep the release boundary testable without putting an actual study in the flake.
{
  pkgs,
  agentUserModule,
  radioPlannerModule,
}:
let
  release =
    version:
    pkgs.writeScriptBin "radio-planner" ''
      #!${pkgs.python3}/bin/python3 -I
      import os, socket, sys
      assert sys.argv[1:] == ["--unix-stdin"]
      assert os.getuid() != 0 and not os.path.exists("/home/agent")
      assert not os.path.exists("/run") and not os.path.exists("/sys")
      assert socket.if_nameindex() == [(1, "lo")]
      listener = socket.socket(fileno=0)
      assert listener.family == socket.AF_UNIX
      release = os.environ["RADIO_RELEASE_ID"].encode()
      if "${version}" == "wrong-id" or ("${version}" == "live-error" and listener.getsockname().startswith("/run/")):
          release = b"old"
      while True:
          conn, _ = listener.accept()
          with conn:
              request = conn.recv(4096)
              if request.startswith(b"GET /api/study "):
                  conn.sendall(b"HTTP/1.1 200 OK\r\nX-Radio-Release: " + release + b"\r\nConnection: close\r\n\r\n${version}")
    '';
  first = release "first";
  second = release "second";
  stale = release "wrong-id";
  liveError = release "live-error";
  broken = pkgs.writeShellScriptBin "radio-planner" "exit 1";
in
pkgs.testers.runNixOSTest {
  name = "radio-planner";
  node.pkgsReadOnly = false;
  defaults.nixpkgs.config.allowUnfree = true;
  nodes.machine = {
    imports = [
      agentUserModule
      radioPlannerModule
    ];
    users.users.lilijoy.isNormalUser = true;
    networking.nftables.enable = false;
    virtualisation.additionalPaths = [
      first
      second
      broken
      stale
      liveError
    ];
    nix.settings.experimental-features = [
      "nix-command"
      "flakes"
    ];
    environment.systemPackages = [ pkgs.curl ];

    # Capture the foreground session. No tailnet credentials in the VM.
    services.tailscale.package = pkgs.writeShellScriptBin "tailscale" ''
      echo "$@" > /run/serve-args
      exec ${pkgs.coreutils}/bin/sleep infinity
    '';
  };

  testScript = ''
    machine.wait_for_unit("multi-user.target")
    machine.wait_for_unit("radio-planner.socket")
    machine.fail("systemctl is-active radio-planner-serve")

    def agent(cmd):
        return f"su agent -s /bin/sh -c '{cmd}'"

    get = "curl -fsS --max-time 12 --unix-socket /run/radio-planner.sock http://localhost/api/study"
    publish = "radio-planner-release "
    socket = "stat -c '%U %G %a %i' /run/radio-planner.sock"
    proxy = "systemctl show -P MainPID radio-planner-serve"

    with subtest("no route or bad rollback target on an empty install"):
        machine.fail(agent(publish + "${broken}"))
        machine.fail(agent(publish + "${stale}"))
        machine.fail(agent(publish + "${liveError}"))
        machine.fail(agent("test -e ~/.local/state/radio-planner/verified"))
        machine.fail("test -e /run/serve-args")

    with subtest("agent installs a first release, unrelated users cannot access the socket"):
        machine.succeed(agent(publish + "${first}"))
        machine.fail(agent(publish + "rollback"))
        machine.wait_until_succeeds("grep -Fx 'serve --https=4187 unix:/run/radio-planner.sock' /run/serve-args", timeout=15)
        assert machine.succeed(get) == "first"
        machine.fail(f"su nobody -s /bin/sh -c '{get}'")
        machine.fail(agent("rm /run/radio-planner.sock"))
        machine.fail(agent(publish + "${pkgs.coreutils}"))

    with subtest("the selected release survives reboot"):
        machine.shutdown()
        machine.start()
        machine.wait_for_unit("multi-user.target")
        machine.wait_for_unit("radio-planner-serve.service")
        assert machine.succeed(get) == "first"
        before = machine.succeed(socket)
        assert before.startswith("root agent 660 ")
        pid = machine.succeed(proxy)
        machine.succeed("test $(systemctl show -P User radio-planner) = agent")
        machine.succeed("test $(systemctl show -P PrivateNetwork radio-planner) = yes")

    with subtest("update and rollback leave the listener and Serve session alone"):
        machine.succeed(agent(publish + "${second}"))
        assert machine.succeed(get) == "second"
        machine.succeed(agent(publish + "rollback"))
        assert machine.succeed(get) == "first"
        assert machine.succeed(socket) == before and machine.succeed(proxy) == pid

    with subtest("a candidate failure leaves the live process alone and a bad live ID rolls back"):
        app = "systemctl show -P MainPID radio-planner"
        running = machine.succeed(app)
        machine.fail(agent(publish + "${broken}"))
        assert machine.succeed(app) == running
        machine.fail(agent(publish + "${liveError}"))
        assert machine.succeed(get) == "first"
        assert machine.succeed(socket) == before and machine.succeed(proxy) == pid

    with subtest("a later rollback skips the failed release"):
        machine.succeed(agent(publish + "${second}"))
        machine.succeed(agent(publish + "rollback"))
        assert machine.succeed(get) == "first"

        roots = machine.succeed(agent("ls ~/.local/state/radio-planner/roots")).splitlines()
        assert sorted(roots) == sorted(["${builtins.baseNameOf first}", "${builtins.baseNameOf second}"])

    with subtest("a request cannot restart a deliberately stopped firewall"):
        machine.succeed("systemctl stop firewall.service")
        machine.fail("systemctl is-active radio-planner-serve")
        machine.fail("test -S /run/radio-planner.sock")
        machine.fail(get)
        machine.fail("systemctl is-active firewall.service")
  '';
}
