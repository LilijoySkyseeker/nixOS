_: {
  flake.modules.nixos.kde =
    { pkgs-stable, ... }:
    {
      services.xserver.enable = true;
      services.displayManager.sddm.enable = true;
      services.displayManager.sddm.wayland.enable = true;
      services.desktopManager.plasma6.enable = true;

      environment.systemPackages = with pkgs-stable; [
        kdePackages.filelight
        qalculate-qt
      ];

      programs.partition-manager.enable = true;

      # AccountsService hands a user's self-chosen real name to shadow's usermod as root, and
      # usermod takes a `--prefix=` anywhere in its arguments as the root of the passwd database:
      # a local root exploit (CVE-2026-150246, public exploit). Changing your own account data
      # (name, avatar, email, language) through AccountsService needs an admin's password until
      # usermod is fixed; changing your own password already did.
      # TODO: drop when nixos-unstable has shadow 4.20.5 or later (https://seclists.org/oss-sec/2026/q4/1161, NixOS/nixpkgs#602921)
      security.polkit.extraConfig = ''
        polkit.addRule(function (action, subject) {
          if (action.id == "org.freedesktop.accounts.change-own-user-data" && subject.user != "root") {
            return polkit.Result.AUTH_ADMIN;
          }
        });
      '';

      # TODO: drop when polkit-kde-agent-1 shows the requesting command upstream
      nixpkgs.overlays = [
        (_: prev: {
          kdePackages = prev.kdePackages.overrideScope (
            _: kprev: {
              polkit-kde-agent-1 = kprev.polkit-kde-agent-1.overrideAttrs (old: {
                patches = (old.patches or [ ]) ++ [ ./polkit-kde-agent-show-requester.patch ];
              });
            }
          );
        })
      ];
    };
}
