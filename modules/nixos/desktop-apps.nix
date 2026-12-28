_: {
  flake.modules.nixos."desktop-apps" =
    {
      pkgs-unstable,
      inputs,
      vars,
      ...
    }:
    {
      environment.systemPackages = with pkgs-unstable; [
        ripgrep
        gh
        codex
        nodejs
        nixos-anywhere
        ssh-to-age
        age-plugin-yubikey

        # the nixOS repo's pre-commit hook
        nixfmt
        statix
        deadnix
        # lints the repo's shell scripts (writeShellApplication runs it at build time)
        shellcheck

        caligula
        scrcpy
        vipsdisp
        yt-dlp
        android-tools

        bitwarden-desktop
        thunderbird
        easyeffects
        qpwgraph
        libreoffice
        vlc
        r2modman
        nicotine-plus
        ungoogled-chromium
        signal-desktop
        picard
        calibre
        readest

        spotify
        claude-code
        chatgpt
        inputs.llm-agents.packages.${pkgs-unstable.stdenv.hostPlatform.system}.claude-desktop

        feishin
        prismlauncher
        vesktop
        discord
        kdePackages.kdenlive
        wl-clipboard
        quickemu
        qbittorrent

      ];

      programs.appimage = {
        enable = true;
        binfmt = true;
      };
      # gid pinned off its default (999): nfs-homelab-mounts.nix needs 999 for
      # "multimedia" to match homelab's NFS /storage group
      users.groups.flatpak.gid = vars.gids.flatpak;
      services.flatpak = {
        enable = true;
        # the list is all there is: anything else in the system installation is
        # uninstalled when this unit next runs (boot or switch); ~/.var/app stays
        uninstallUnmanaged = true;
        # setting remotes replaces nix-flatpak's default list, so flathub is restated
        remotes = [
          {
            name = "flathub";
            location = "https://dl.flathub.org/repo/flathub.flatpakrepo";
          }
          # Ladybird isn't on Flathub; this is the project's own repo, per
          # https://download.ladybird.org/releases.json
          {
            name = "ladybird";
            location = "https://flatpak.ladybird.org/ladybird.flatpakrepo";
          }
        ];
        packages = [
          "info.beyondallreason.bar"
          "com.github.tchx84.Flatseal"
          "io.github.amit9838.mousam"
          {
            appId = "org.ladybird.Ladybird";
            origin = "ladybird";
          }
        ];
      };
    };
}
