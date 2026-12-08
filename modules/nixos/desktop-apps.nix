_: {
  flake.modules.nixos."desktop-apps" =
    {
      lib,
      pkgs-unstable,
      inputs,
      vars,
      ...
    }:
    let
      # Discord 1.0.171 dropped its old module loader: with the updater off it
      # only loads modules from build_info.json's localModulesRoot, which the
      # nixos-unstable package doesn't set, so it dies with "Cannot find module
      # 'discord_desktop_core'". Same patch as nixpkgs 6199c76f81 (on master
      # 2026-12-02, not yet in nixos-unstable). Skipped once the package has it;
      # delete this then.
      discordUnwrapped = pkgs-unstable.discord.unwrappedDiscord;
      discordFixed =
        if
          lib.hasInfix "localModulesRoot" (discordUnwrapped.installPhase + discordUnwrapped.postInstall)
        then
          lib.warn "desktop-apps.nix: nixpkgs now fixes Discord's localModulesRoot; delete discordFixed" pkgs-unstable.discord
        else
          pkgs-unstable.discord.override {
            unwrappedDiscord = discordUnwrapped.overrideAttrs (old: {
              nativeBuildInputs = old.nativeBuildInputs ++ [ pkgs-unstable.jq ];
              postInstall = old.postInstall + ''
                bi=$out/opt/Discord/resources/build_info.json
                jq --arg root "$out/opt/Discord/modules" \
                  '. + { disableUpdater: true, localModulesRoot: $root }' "$bi" > build_info.json
                install -m444 build_info.json "$bi"
              '';
            });
          };
    in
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
        discordFixed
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
