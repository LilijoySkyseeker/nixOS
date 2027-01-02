{ config, inputs, ... }:
let
  testAgentVm =
    host: pkgs:
    import ../../tests/agent-vm.nix {
      inherit host pkgs;
      nixpkgs = inputs.nixpkgs-unstable;
      agentNode = config.flake.modules.nixos.agent-node;
    };

  testTowerSsh =
    pkgs:
    import ../../tests/tower-ssh.nix {
      inherit pkgs;
      desktopPkgs = config.flake.pkgsUnstable;
      inherit (config.flake) vars;
      modules = config.flake.modules.nixos;
    };

  testTower =
    pkgs:
    import ../../tests/tower-project.nix {
      inherit pkgs;
      desktopPkgs = config.flake.pkgsUnstable;
      inherit (config.flake) vars;
      modules = config.flake.modules.nixos;
      prepare =
        config.flake.nixosConfigurations.homelab.config.services.restic.backups.backblazeWeekly.backupPrepareCommand;
    };

  testAgentProject =
    pkgs:
    import ../../tests/agent-project.nix {
      inherit pkgs;
      inherit (config.flake) vars;
      impermanence = inputs.impermanence.nixosModules.impermanence;
      client = config.flake.modules.nixos.agent-project-client;
      server = config.flake.modules.nixos.agent-project-server;
      agentNode = config.flake.modules.nixos.agent-node;
    };
in
{
  perSystem = _: {
    checks = {
      zrepl-replication = import ../../tests/zrepl-replication.nix {
        pkgs = config.flake.pkgsUnstable;
        zreplModule = config.flake.modules.nixos."zrepl";
      };

      health-alerts = import ../../tests/health-alerts.nix {
        pkgs = config.flake.pkgsUnstable;
        healthAlertsModule = config.flake.modules.nixos."health-alerts";
      };

      thinkpad-disk = import ../../tests/thinkpad-disk.nix {
        pkgs = config.flake.pkgsUnstable;
        inherit (config.flake) vars;
        diskoModule = inputs.disko.nixosModules.disko;
        encryptedRootModule = config.flake.modules.nixos."encrypted-root";
        hibernateModule = config.flake.modules.nixos."hibernate";
        hibernateOnlyModule = config.flake.modules.nixos."hibernate-only";
      };

      pc-desktop = import ../../tests/pc-desktop.nix {
        pkgs = config.flake.pkgsUnstable;
        specialArgs = {
          inherit inputs;
          inherit (config.flake) vars;
          pkgs-unstable = config.flake.pkgsUnstable;
          pkgs-stable = config.flake.pkgsStable;
        };
        profilePcModule = config.flake.modules.nixos."profile-pc";
      };

      server-shell = import ../../tests/server-shell.nix {
        pkgs = config.flake.pkgsUnstable;
        specialArgs = {
          inherit inputs;
          inherit (config.flake) vars;
          pkgs-unstable = config.flake.pkgsUnstable;
          pkgs-stable = config.flake.pkgsStable;
        };
        impermanenceModule = inputs.impermanence.nixosModules.impermanence;
        homeManagerModule = inputs.home-manager.nixosModules.home-manager;
        toolingModule = config.flake.modules.homeManager.tooling;
      };

      docker-publish-guard = import ../../tests/docker-publish-guard.nix {
        pkgs = config.flake.pkgsUnstable;
        dockerPublishGuardModule = config.flake.modules.nixos."docker-publish-guard";
      };

      works-boot = import ../../tests/works-boot.nix {
        pkgs = config.flake.pkgsUnstable;
        nixpkgs = inputs.nixpkgs-unstable;
        agentUserModule = config.flake.modules.nixos.agent-user;
        worksModule = config.flake.modules.nixos.works;
      };

      works = import ../../tests/works.nix {
        pkgs = config.flake.pkgsUnstable;
        worksModule = config.flake.modules.nixos.works;
      };

      tower-ssh = testTowerSsh config.flake.pkgsUnstable;
      tower-ssh-homelab = testTowerSsh config.flake.pkgsHomelab;

      tower-project = testTower config.flake.pkgsUnstable;
      tower-project-homelab = testTower config.flake.pkgsHomelab;

      agent-project = testAgentProject config.flake.pkgsUnstable;
      agent-project-homelab = testAgentProject config.flake.pkgsHomelab;

      agent-vm = testAgentVm "thinkpad" config.flake.pkgsUnstable;
      agent-vm-homelab = testAgentVm "homelab" config.flake.pkgsHomelab;

      agent-node = import ../../tests/agent-node.nix {
        pkgs = config.flake.pkgsUnstable;
        agentNode = config.flake.modules.nixos.agent-node;
      };

      agent-node-switch = import ../../tests/agent-node.nix {
        pkgs = config.flake.pkgsHomelab;
        agentNode = config.flake.modules.nixos.agent-node;
        impermanence = inputs.impermanence.nixosModules.impermanence;
      };

      agent-user = import ../../tests/agent-user.nix {
        pkgs = config.flake.pkgsUnstable;
        agentUserModule = config.flake.modules.nixos."agent-user";
      };

      book-catalog = import ../../tests/book-catalog.nix {
        pkgs = config.flake.pkgsUnstable;
        agentUserModule = config.flake.modules.nixos."agent-user";
        bookCatalogModule = config.flake.modules.nixos."book-catalog";
      };

      radio-planner = import ../../tests/radio-planner.nix {
        pkgs = config.flake.pkgsUnstable;
        agentUserModule = config.flake.modules.nixos."agent-user";
        radioPlannerModule = config.flake.modules.nixos."radio-planner";
      };

      local-ai-model-fetch = config.flake.pkgsUnstable.runCommand "local-ai-model-fetch" { } ''
        ${config.flake.pkgsUnstable.python3}/bin/python3 -I ${../../tests/model-fetch.py} ${../../files/fetch-qwen4.py}
        touch $out
      '';

      local-ai-speech = config.flake.pkgsUnstable.runCommand "local-ai-speech" { } ''
        ${config.flake.pkgsUnstable.python3}/bin/python3 -I ${../../tests/transcribe.py} ${../nixos/local-ai/transcribe.py}
        touch $out
      '';

      local-ai-desktop-guard = config.flake.pkgsUnstable.runCommand "local-ai-desktop-guard" { } ''
        ${config.flake.pkgsUnstable.python3}/bin/python3 -I ${../../tests/desktop-guard.py} ${../nixos/local-ai/desktop-guard.py}
        touch $out
      '';

      local-ai = import ../../tests/local-ai.nix {
        pkgs = config.flake.pkgsUnstable;
        agentUserModule = config.flake.modules.nixos."agent-user";
        localAiModule = config.flake.modules.nixos."local-ai";
      };

      docker-userns-remap = import ../../tests/docker-userns-remap.nix {
        pkgs = config.flake.pkgsUnstable;
        dockerUsernsModule = config.flake.modules.nixos."docker-userns-remap";
      };

      deploy-revision = import ../../tests/deploy-revision.nix {
        pkgs = config.flake.pkgsUnstable;
        deployRevisionScript = config.flake.deployRevisionScript;
      };

      downloads = import ../../tests/downloads.nix {
        pkgs = config.flake.pkgsHomelab;
        downloadsModule = config.flake.modules.nixos.downloads;
        smbShare = config.flake.nixosConfigurations.homelab.config.services.samba.settings."storage-bulk";
      };

      # the website runs on homelab, so test it on homelab's nixpkgs
      website = import ../../tests/website.nix {
        pkgs = config.flake.pkgsHomelab;
        websiteModule = config.flake.modules.nixos.website;
      };
    };
  };
}
