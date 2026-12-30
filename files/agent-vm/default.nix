pkgs:
let
  # A new guest starts on the fleet's pin. After that it owns its lock.
  pin = (builtins.fromJSON (builtins.readFile ../../flake.lock)).nodes.nixpkgs-unstable;
  lock = pkgs.writeText "guest-flake.lock" (
    builtins.toJSON {
      version = 7;
      root = "root";
      nodes = {
        nixpkgs = pin;
        root.inputs.nixpkgs = "nixpkgs";
      };
    }
  );
  boot = pkgs.writeShellApplication {
    name = "agent-vm-boot";
    runtimeInputs = with pkgs; [
      coreutils
      openssh
      qemu_test
    ];
    text = builtins.readFile ./boot.sh;
  };
in
pkgs.writeShellApplication {
  name = "agent-vm";
  runtimeInputs = with pkgs; [
    coreutils
    e2fsprogs
    gitMinimal
    netcat
    openssh
    qemu_test
    systemd
    util-linux
  ];
  text = ''
    template=${./guest}
    lock=${lock}
    boot=${pkgs.lib.getExe boot}
  ''
  + builtins.readFile ./agent-vm.sh;
}
