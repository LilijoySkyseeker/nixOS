# Requires nested KVM. A small real release exercises the raw drive,
# disposable overlay, sandbox and Unix forward across first activation.
{
  pkgs,
  nixpkgs,
  agentUserModule,
  worksModule,
}:
let
  guest = nixpkgs.lib.nixosSystem {
    system = "x86_64-linux";
    modules = [
      ({ modulesPath, ... }: {
        imports = [
          (modulesPath + "/profiles/minimal.nix")
          (modulesPath + "/profiles/qemu-guest.nix")
          (modulesPath + "/virtualisation/disk-image.nix")
        ];
        image = {
          baseName = "works";
          format = "raw";
          efiSupport = false;
        };
        boot.loader.timeout = 0;
        networking = {
          hostName = "works-smoke";
          usePredictableInterfaceNames = false;
          useDHCP = false;
          interfaces.eth0.ipv4.addresses = [
            {
              address = "10.0.2.15";
              prefixLength = 24;
            }
          ];
          firewall.allowedTCPPorts = [ 8080 ];
        };
        # Append on the guest root disk. A reused writable layer would return "xx".
        systemd.services.nginx.requires = [ "record-boot.service" ];
        systemd.services.record-boot = {
          before = [ "nginx.service" ];
          serviceConfig.Type = "oneshot";
          script = ''
            mkdir -p /works-test
            printf x >> /works-test/works-boots
            sync /works-test/works-boots
          '';
        };
        services.nginx.enable = true;
        services.nginx.virtualHosts.localhost = {
          listen = [
            {
              addr = "0.0.0.0";
              port = 8080;
            }
          ];
          locations."/healthz".return = "200 healthy";
          locations."/works-boots".root = "/works-test";
          locations."/".return = "200 Works-is-up";
        };
        system.stateVersion = "26.11";
      })
    ];
  };
  image = guest.config.system.build.image;
in
pkgs.testers.runNixOSTest {
  name = "works-boot";
  node.pkgsReadOnly = false;
  defaults.nixpkgs.config.allowUnfree = true;
  nodes.machine = { agentUnit, ... }: {
    imports = [
      worksModule
      agentUserModule
    ];
    users.users.lilijoy.isNormalUser = true;
    networking.nftables.enable = false;
    nix.settings.allowed-users = [ "@wheel" ];
    systemd.services.test-publish = {
      inherit (agentUnit) after wants bindsTo;
      serviceConfig = agentUnit.serviceConfig // {
        Type = "oneshot";
        Restart = "no";
        TimeoutStartSec = 360;
        ExecStart = "/run/current-system/sw/bin/works publish ${image}/works.img";
      };
    };
    environment.systemPackages = [ pkgs.curl ];
    virtualisation = {
      memorySize = 4096;
      cores = 4;
      writableStore = true;
      writableStoreUseTmpfs = false;
      diskSize = 8192;
      additionalPaths = [ image ];
    };
    specialisation.install.configuration.myWorks.enable = true;
  };

  testScript = ''
    from datetime import timedelta
    import json

    def install():
        machine.start()
        machine.wait_for_unit("multi-user.target")
        machine.fail("command -v works")
        machine.fail("test -S /run/works-submit.sock")
        machine.succeed("/run/current-system/specialisation/install/bin/switch-to-configuration test 2>&1", timeout=timedelta(seconds=90))
        machine.wait_for_unit("works.service", timeout=timedelta(seconds=50))

    get = "curl -fsS --max-time 4 --unix-socket /run/works.sock http://localhost/"
    with subtest("one switch enables publication, no owner unlock"):
        install()
        assert json.loads(machine.succeed("works status"))["mode"] == "open"
        machine.succeed("systemctl start test-publish", timeout=timedelta(minutes=7))
        machine.succeed("systemctl stop agent.slice")
        assert machine.succeed(get) == "Works-is-up"
        assert machine.succeed(get + "works-boots") == "x"
        machine.succeed("works freeze")
        machine.shutdown()

    with subtest("relaunch resets guest root and preserves selection and owner freeze"):
        install()
        assert json.loads(machine.succeed("works status"))["mode"] == "frozen"
        machine.wait_until_succeeds(get, timeout=timedelta(seconds=120))
        assert machine.succeed(get) == "Works-is-up"
        assert machine.succeed(get + "works-boots") == "x"
        machine.succeed("works stop")
        machine.fail(get)
        machine.wait_until_fails("pgrep -u works-a,works-b", timeout=timedelta(seconds=8))
  '';
}
