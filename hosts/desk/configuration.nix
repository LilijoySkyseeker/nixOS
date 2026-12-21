{
  pkgs,
  lib,
  deskPalette,
  ...
}:
let
  python = import ./python.nix pkgs;
  display = pkgs.writeShellScript "desk" ''
    exec ${pkgs.chromium}/bin/chromium --ozone-platform=wayland --kiosk \
      --disable-background-networking --disable-pinch --no-first-run --disable-session-crashed-bubble --incognito \
      file://${./ui}/index.html
  '';
in
{
  networking.hostName = "desk";
  networking.networkmanager.enable = true;
  boot.supportedFilesystems.zfs = lib.mkForce false;
  boot.swraid.enable = false;
  users.users.root.hashedPasswordFile = "/var/lib/desk/root.hash";
  time.timeZone = "America/Los_Angeles";
  system.stateVersion = "26.11";
  nix.settings.experimental-features = [
    "nix-command"
    "flakes"
  ];
  nix.gc = {
    automatic = true;
    options = "--delete-older-than 14d";
  };
  myPullDeploy = {
    enable = true;
    hostAttr = "desk";
    dates = "04:35";
  };

  users.groups.desk = { };
  users.users.desk = {
    isNormalUser = true;
    group = "desk";
  };
  environment.etc."desk-palette.css".text =
    ":root {"
    + lib.concatStrings (lib.mapAttrsToList (name: color: "--${name}:${color};") deskPalette)
    + "}";
  fonts.packages = [ pkgs.inter ];
  services.cage = {
    enable = true;
    user = "desk";
    program = display;
    restartIfChanged = true;
  };
  systemd.services.cage-tty1.serviceConfig.Restart = "always";
  systemd.services.cage-tty1.serviceConfig.RestartSec = 5;
  systemd.services.desk-data = {
    wantedBy = [ "multi-user.target" ];
    serviceConfig = {
      ExecStart = "${python}/bin/python ${./data.py}";
      DynamicUser = true;
      Group = "desk";
      RuntimeDirectory = "desk-data";
      RuntimeDirectoryMode = "0750";
      LoadCredential = "settings:/var/lib/desk/settings.json";
      ProtectHome = true;
      PrivateTmp = true;
      NoNewPrivileges = true;
      Restart = "always";
      RestartSec = 10;
    };
  };
}
