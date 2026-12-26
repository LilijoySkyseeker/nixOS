# no `inputs` here: the inner module gets its own via specialArgs
{ config, ... }:
let
  # captured before the inner module's `config` shadows the flake-parts one
  debugTools = config.flake.debugTools;
in
{
  flake.modules.nixos.base =
    {
      config,
      pkgs,
      pkgs-unstable,
      pkgs-stable,
      inputs,
      lib,
      vars,
      options,
      ...
    }:
    {
      imports = [
        inputs.sops-nix.nixosModules.sops
        inputs.nix-index-database.nixosModules.nix-index
        inputs.home-manager.nixosModules.home-manager
        inputs.disko.nixosModules.disko
        inputs.impermanence.nixosModules.impermanence
        inputs.nix-flatpak.nixosModules.nix-flatpak
      ];
      # the commit this system was built from; pull-deploy/push-deploy
      # compare it with master
      system.configurationRevision = inputs.self.rev or inputs.self.dirtyRev or null;
      environment.systemPackages =
        with pkgs-unstable;
        [
          btop
          wget
          eza
          bat
          tldr
          glow
          zoxide
          git
          rsync
          sops
          smartmontools
          psmisc
          ffmpeg
          flac
          tmux
        ]
        # modules/flake/debug-tools.nix; always unstable,
        # even on stable-pinned homelab, so debug tools match fleet-wide
        ++ debugTools pkgs-unstable;

      security = lib.mkMerge [
        # run0 sudo alias, only where nixpkgs ships the run0 module;
        # newer run0 modules dropped `enable`
        (lib.optionalAttrs (options.security ? run0) {
          run0 = {
            enableSudoAlias = true;
          }
          // lib.optionalAttrs (options.security.run0 ? enable) { enable = true; };
        })
        {
          sudo.enable = false;
        }
      ];

      boot.zfs.forceImportRoot = false;

      # SCTP can't load, even on request: nothing here uses kernel SCTP, and an unprivileged
      # socket() would autoload it for nginx2root's undisclosed SCTP privilege escalation.
      # TODO: drop when the nginx2root SCTP kernel fix (https://nginx2root.com/) is in every host's locked kernel
      boot.extraModprobeConfig = "install sctp ${pkgs.coreutils}/bin/false";

      # authKeyFile logs in on boot; per-host non-reusable key, pre-tagged tag:<hostname>
      services.tailscale = {
        enable = true;
        # "client", not "both": "both" forces ip forwarding on; only homelab routes
        # (it opts in with mkForce). the module sets those sysctls at
        # mkOverride 97, so a plain boot.kernel.sysctl loses -- change this instead
        useRoutingFeatures = "client";
        authKeyFile = config.sops.secrets."tailscale_authkey_${config.networking.hostName}".path;
        # no --ssh: tailscale ssh intercepts all ssh and bypasses real sshd,
        # including authorized_keys ForceCommand (vps push-deploy allowlist)
        extraUpFlags = [
          "--advertise-tags=tag:${config.networking.hostName}"
        ];
      };
      sops.secrets."tailscale_authkey_${config.networking.hostName}" = { };

      # pin github.com: root fetches deploys from it, and /root isn't persisted so
      # accept-new would be TOFU every boot. key checked against github's published
      # fingerprint; on rotation, unattended deploys fail closed until updated here
      programs.ssh.knownHosts."github.com" = {
        hostNames = [
          "github.com"
          "ssh.github.com"
        ];
        publicKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl";
      };

      # journald: persistent, size-capped; 26.05 only has `extraConfig`,
      # 26.11 only `settings.Journal`, and 26.11 no longer pins Storage
      services.journald =
        if options.services.journald ? settings then
          {
            settings.Journal = {
              Storage = "persistent";
              SystemMaxUse = lib.mkDefault "2G";
            };
          }
        else
          { extraConfig = "SystemMaxUse=2G"; };

      services.fwupd.enable = true;

      services.smartd = {
        enable = true;
        autodetect = true;
        notifications = {
          systembus-notify.enable = true;
          wall.enable = true;
        };
      };

      nixpkgs.config.allowUnfree = true;

      hardware.enableAllFirmware = true;

      # gnustep-base 1.29.0 fails to configure with Clang 23 (nixos-unstable); it is in the
      # firmware closure via unar -> facetimehd-calibration. The upstream nixpkgs fix's patches.
      # TODO: drop when NixOS/nixpkgs#607236 is in nixos-unstable
      nixpkgs.overlays = [
        (_: prev: {
          gnustep-base =
            if
              prev.gnustep-base.version == "1.29.0"
              && lib.versionAtLeast prev.gnustep-base.stdenv.cc.version "23"
              && !lib.any (p: lib.hasInfix "bace6f54" (p.name or "")) prev.gnustep-base.patches
            then
              prev.gnustep-base.overrideAttrs (old: {
                patches = old.patches ++ [
                  # https://github.com/gnustep/libs-base/issues/589
                  (prev.fetchpatch {
                    url = "https://github.com/gnustep/libs-base/commit/bace6f54fd5fb882cb3adc79c87cc82d5c6d9c70.patch";
                    hash = "sha256-+dYOpMulyB2A4O2yILrE0EhrerEmhmN1jY4xwgdxcYo=";
                  })
                  # https://github.com/gnustep/libs-base/issues/809
                  (prev.fetchpatch {
                    url = "https://github.com/gnustep/libs-base/commit/4a61eee44f537e5f83f68d447c29a6e5b6e40fdc.patch";
                    hash = "sha256-f3v4JxHnUnIoyfecXx4B051OKyWXLLpHrUZbP9N4WYI=";
                  })
                ];
              })
            else
              prev.gnustep-base;
        })
      ];

      home-manager = {
        extraSpecialArgs = {
          inherit
            inputs
            pkgs-unstable
            pkgs-stable
            vars
            ;
        };
        useGlobalPkgs = true;
        useUserPackages = true;
        backupFileExtension = "backup";
        overwriteBackup = true;
      };

      programs.nix-index-database.comma.enable = true;

      programs.neovim = {
        enable = true;
        defaultEditor = lib.mkForce true;
      };

      sops = {
        defaultSopsFile = ../../secrets/secrets.yaml;
        defaultSopsFormat = "yaml";
      };

      programs.nh = {
        enable = true;
        clean = {
          enable = true;
          dates = "daily";
          extraArgs = "--keep-since 7d --keep 7";
        };
      };

      services.fstrim.enable = true;

      programs.command-not-found.enable = false;

      environment.defaultPackages = lib.mkForce [ ];

      networking.firewall.enable = true;

      nix.settings.experimental-features = [
        "nix-command"
        "flakes"
      ];

      programs.direnv = {
        enable = true;
        nix-direnv.enable = true;
      };

      boot.loader.systemd-boot = {
        enable = true;
        editor = false;
      };
      boot.loader.efi.canTouchEfiVariables = true;

      boot.tmp.useTmpfs = true;

      networking.networkmanager.enable = true;
      networking.nameservers = [
        "8.8.8.8"
        "1.1.1.1"
      ];
      services.resolved.enable = true;

      i18n.defaultLocale = "en_US.UTF-8";
      i18n.extraLocaleSettings = {
        LC_MEASUREMENT = "en_GB.UTF-8";
      };

      nixpkgs.hostPlatform = "x86_64-linux";

      # State Version for first install, don't touch
      system.stateVersion = "23.11";
    };
}
