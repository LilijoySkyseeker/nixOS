{
  config,
  lib,
  modulesPath,
  ...
}:
{
  imports = [
    (modulesPath + "/profiles/qemu-guest.nix")
    (modulesPath + "/virtualisation/disk-image.nix")
  ];
  image = {
    baseName = "workshop";
    format = "raw";
    efiSupport = false;
  };

  networking.hostName = "workshop";
  boot.kernelParams = [ "console=ttyS0" ];
  boot.loader.timeout = 1;
  boot.kernelModules = [ "qemu_fw_cfg" ];
  fileSystems."/srv" = {
    device = "/dev/vdb";
    fsType = "ext4";
    # Keep a recovery shell even when fsck cannot mount the data disk.
    options = [
      "nofail"
      "x-systemd.device-timeout=5s"
    ];
  };

  systemd.services.sshd.after = lib.mkIf config.services.openssh.enable [ "srv.mount" ];

  # QEMU supplies only a fresh public key at each start.
  services.openssh = {
    enable = true;
    hostKeys = [
      {
        path = "/run/ssh_host_ed25519_key";
        type = "ed25519";
      }
    ];
    authorizedKeysFiles = [ "/sys/firmware/qemu_fw_cfg/by_name/opt/workshop/raw" ];
    settings = {
      AllowUsers = [ "root" ];
      PermitRootLogin = "prohibit-password";
      PasswordAuthentication = false;
      KbdInteractiveAuthentication = false;
      DisableForwarding = true;
    };
  };

  nix.settings.experimental-features = [
    "nix-command"
    "flakes"
  ];
  system.stateVersion = "26.11";
}
