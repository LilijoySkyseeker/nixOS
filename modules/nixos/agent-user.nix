# Shared Unix account and task broker. Only Torrent has the vault and GPU.
{ config, ... }:
let
  tools = config.flake.pkgsUnstable;
  agentNodeUid = config.flake.vars.agentNodeUid;
  agentVm = import ../../files/agent-vm tools;
  mkUser =
    secondary:
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      bot = "LilijoySkyseeker-agent";
      # the vault folders agents share, each mounted at ~/vault/<name>. Mounted
      # one by one so anything else at the vault root, Private included, stays
      # out of reach by default.
      vaultFolders = lib.optionals (!secondary) [
        "Areas"
        "Library"
        "Projects"
        "Old"
      ];
      # every agent harness: where it reads user-level instructions and
      # skills; adding or dropping an agent is one entry here
      harnesses = {
        claude = {
          instructions = ".claude/CLAUDE.md";
          skills = ".claude/skills";
        };
        codex = {
          instructions = ".codex/AGENTS.md";
          skills = ".agents/skills";
        };
        # also reads codex's .agents/skills
        pi = {
          instructions = ".pi/agent/AGENTS.md";
          skills = null;
        };
      };
      # orientation, then the user's working rule (the
      # same file as their own user-level CLAUDE.md, so there's no copy to
      # drift)
      instructionsFor =
        name:
        pkgs.writeText "agent-${name}-AGENTS.md" (
          (if secondary then builtins.readFile ./agent-secondary.md else builtins.readFile ./agent-torrent.md)
          + "\n"
          + builtins.readFile ./agent-user-AGENTS.md
          + "\n"
          + builtins.readFile ../home-manager/claude-code/user-claude.md
        );
      # the user's skills (their own sessions link the same directory) and
      # the ones only about this sandbox
      skillDirs = [
        ../home-manager/claude-code/skills
        ./agent-skills
      ];
      # L+ leaves old links behind. Run as agent and keep local replacements.
      # TODO: drop when all three agent homes have migrated past research-rigor
      retireResearchRigor = harness: ''
        link=/home/agent/${harness.skills}/research-rigor
        if [[ $(readlink "$link") =~ ^/nix/store/[a-z0-9]{32}-skills/research-rigor$ ]]; then
          unlink "$link"
        fi
      '';
      # web-fetch: pages and feeds past bot walls (curl, curl-impersonate,
      # then real Chromium through nodriver in a virtual display)
      fetchPython = pkgs.python3.withPackages (ps: [
        ps.feedparser
        ps.nodriver
        ps.trafilatura
        ps.html2text
        # trafilatura 2.4 imports urllib3's SOCKS support, which warns on every run without it
        ps.pysocks
      ]);
      # curl-impersonate builds its own static brotli from a tarball
      # TODO: drop when nixos-unstable's curl-impersonate is 2.3.1 or later (lexiforest/curl-impersonate#357)
      fetchCurlImpersonate = pkgs.curl-impersonate.overrideAttrs (old: {
        postPatch = old.postPatch + ''
          substituteInPlace CMakeLists.txt \
            --replace-fail '${old.passthru.deps."brotli-1.2.0.tar.gz"}' '${
              pkgs.fetchurl {
                url = "https://github.com/google/brotli/archive/refs/tags/v1.2.1.tar.gz";
                hash = "sha256-mNNdEaeNxFOuu30Qw3SPP3P/eMgmfA3Gl7hjH2e/fo8=";
              }
            }' \
            --replace-fail 816c96e8e8f193b40151dad7e8ff37b1221d019dbcb9c35cd3fadbfe6477dfec \
              98d35d11a78dc453aebb7d10c3748f3f73ff78c8267c0dc697b8631f67bf7e8f
        '';
      });
      # plan limits (and Codex's context) for the model, as hook context: see
      # agent-usage-line.py; Claude's own context is CLAUDE_CODE_ENABLE_TOKEN_USAGE_ATTACHMENT
      usageLine = pkgs.writers.writePython3 "agent-usage-line" {
        flakeIgnore = [ "E501" ];
      } (builtins.readFile ./agent-usage-line.py);
      usageHooks = {
        UserPromptSubmit = [
          {
            hooks = [
              {
                type = "command";
                command = "${usageLine}";
                timeout = 30;
              }
            ];
          }
        ];
      };
      # long jobs as their own unit (agent-task@NAME): see agent-tools/agent-task.sh
      agentTask = pkgs.writeShellApplication {
        name = "agent-task";
        runtimeInputs = [
          pkgs.coreutils
          pkgs.systemd
          pkgs.socat
          pkgs.util-linux # flock
        ];
        text = builtins.readFile ./agent-tools/agent-task.sh;
      };
      agentTaskStop = pkgs.writeShellApplication {
        name = "agent-task-stop";
        runtimeInputs = [
          pkgs.coreutils
          pkgs.socat
        ];
        text = builtins.readFile ../../files/agent-vm/stop-task.sh;
      };
      # the unit's entry point: logs from inside, as agent, so systemd (root)
      # never opens a path the agent controls
      agentTaskRun = pkgs.writeShellScript "agent-task-run" ''
        d=/home/agent/.local/state/agent-task/$1
        exec >>"$d/log" 2>&1
        exec ${pkgs.bash}/bin/bash "$d/run"
      '';
      # the log's last line, as agent too; from ExecStopPost, so a stop or an
      # OOM kill gets one as well: "exited 0 (success)", "exited TERM (signal)"
      agentTaskDone = pkgs.writeShellScript "agent-task-done" ''
        echo "=== $(${pkgs.coreutils}/bin/date -Is) exited $EXIT_STATUS ($SERVICE_RESULT)" \
          >>"/home/agent/.local/state/agent-task/$1/log" 2>/dev/null || true
      '';
      # root's half: one request per connection on /run/agent-task.sock, which
      # only group agent can reach; it takes start or stop and a task name,
      # nothing else, and calls systemctl with the default job
      # mode (polkit can't hold an agent to that: --job-mode=flush would
      # cancel other units' jobs)
      agentTaskBroker = pkgs.writeShellScript "agent-task-broker" ''
        IFS=' ' read -r -t 5 -n 200 verb name rest || exit 0
        case $verb in start | stop) ;; *) echo "agent-task: bad request"; exit 0 ;; esac
        if [ -n "$rest" ] || ! [[ $name =~ ^[A-Za-z0-9_][A-Za-z0-9._-]*$ ]]; then
          echo "agent-task: bad name"
          exit 0
        fi
        if ${pkgs.systemd}/bin/systemctl "$verb" -- "agent-task@$name.service" 2>&1; then echo ok; fi
      '';
      webFetch = pkgs.writeShellApplication {
        name = "web-fetch";
        runtimeInputs = [
          pkgs.coreutils
          pkgs.gnugrep
          pkgs.curl
          fetchCurlImpersonate
          pkgs.xvfb-run
          pkgs.poppler-utils
          (pkgs.writeShellScriptBin "browser-fetch" ''
            exec ${fetchPython}/bin/python3 ${./agent-tools/browser-fetch.py} "$1" ${pkgs.chromium}/bin/chromium ${pkgs.xdotool}/bin/xdotool ''${2:-}
          '')
          (pkgs.writeShellScriptBin "extract-text" ''
            exec ${fetchPython}/bin/python3 ${./agent-tools/extract-text.py} "$@"
          '')
          (pkgs.writeShellScriptBin "read-feed" ''
            exec ${fetchPython}/bin/python3 ${./agent-tools/read-feed.py} "$@"
          '')
        ];
        text = builtins.readFile ./agent-tools/web-fetch.sh;
      };
      # Keep the fleet methods visible even if the worker skips the command.
      researchStock =
        let
          parts = lib.splitString "<!-- Fleet methods -->\n" (
            builtins.readFile ./agent-skills/web-research/SKILL.md
          );
        in
        assert builtins.length parts == 2;
        pkgs.writeText "web-research-stock.md" (builtins.elemAt parts 1);
      researchGuide = pkgs.writeShellApplication {
        name = "web-research-guide";
        runtimeInputs = [
          pkgs.coreutils
          pkgs.git
        ];
        text = ''
          stock=${researchStock}
        ''
        + builtins.readFile ./agent-tools/web-research-guide.sh;
      };
      # a config hook, not core.hooksPath: repos keep their own hooks, and it
      # still runs where a repo sets core.hooksPath (nixOS). paseo comes from
      # the caller's PATH, like every agent session's
      commitTrailer = pkgs.writeShellApplication {
        name = "agent-commit-trailer";
        bashOptions = [ ];
        runtimeInputs = with pkgs; [
          coreutils
          gnugrep
          jq
        ];
        text = builtins.readFile ./agent-tools/commit-trailer.sh;
      };
      # git identity: the bot's noreply address (its public GitHub id); gh
      # from PATH as the credential helper, since `gh auth setup-git` writes a
      # store path that the GC later removes
      gitIdentity = pkgs.writeText "agent-git-identity" ''
        [user]
          name = ${bot}
          email = 338765425+${bot}@users.noreply.github.com
        [credential "https://github.com"]
          helper =
          helper = !gh auth git-credential
        [hook "agent-trailer"]
          event = prepare-commit-msg
          command = ${lib.getExe commitTrailer}
      '';
      # trust the nixOS repo's .envrc in every clone and worktree of it
      # (a string prefix: nixOS-* matches too), so each new worktree has its
      # git hooks turned on without a `direnv allow`. The system sets
      # DIRENV_CONFIG=/etc/direnv, so ~/.config/direnv is never read: the agent
      # gets its own config dir, with nix-direnv as /etc/direnv has it
      direnvConfig = pkgs.linkFarm "agent-direnv" {
        "direnv.toml" = pkgs.writeText "agent-direnv.toml" ''
          [whitelist]
          prefix = [ "/home/agent/work/repos/nixOS" ]
        '';
        direnvrc = pkgs.writeText "agent-direnvrc" ''
          source ${config.programs.direnv.nix-direnv.package}/share/nix-direnv/direnvrc
        '';
      };
      # git's user-wide ignore file: local notes stay out of every repo
      gitIgnore = pkgs.writeText "agent-git-ignore" ''
        AGENTS.local.md
      '';
      # check-and-fix for the parts that can't be declared
      agentSetup = pkgs.writeShellApplication {
        name = "agent-setup";
        runtimeInputs = with pkgs; [
          coreutils
          gh
          jq
          util-linux
        ];
        text = ''
          BOT=${bot}
          OWNER=LilijoySkyseeker
          BOT_REPOS="nixOS project-elysian"
        ''
        + builtins.readFile ./agent-setup.sh;
      };
      # torrent's RX 7900 XTX, by PCI path: DRM numbering follows probe order
      agentGpu = "/dev/dri/by-path/pci-0000:03:00.0-render";
      # sandbox shared by every agent's units: every agent
      # session is a child of one of them
      agentSandbox = {
        User = "agent";
        Group = "agent";
        WorkingDirectory = "/home/agent/work";
        Restart = "always";
        RestartSec = 30;
        Slice = "agent.slice";
        NoNewPrivileges = true; # no setuid helpers (qemu-bridge-helper, F4)
        PrivateTmp = true;
        # a private /dev with only the pseudo devices, plus the GPU and KVM
        # bound in; /dev/net/tun stays out (F4), and the device cgroup
        # refuses the display (card*) and iGPU nodes /dev/dri also carries
        PrivateDevices = true;
        BindPaths =
          if secondary then
            [ "/home/agent" ]
          else
            [
              "-/dev/kvm"
              "-/dev/kfd" # ROCm compute
              "-/dev/dri"
            ];
        DeviceAllow = lib.optionals (!secondary) [
          "/dev/kvm rw"
          "/dev/kfd rw"
          "${agentGpu} rw"
        ];
        SupplementaryGroups = lib.optionals (!secondary) [
          "kvm"
          "render"
        ];
        ProtectSystem = "strict";
        ReadWritePaths = [ "/home/agent" ];
        # world-writable daemon sockets: VPN, tailnet and VM control (F5)
        InaccessiblePaths = [
          "-/run/mullvad-vpn"
          "-/run/tailscale"
          "-/run/libvirt"
        ]
        ++ lib.optionals secondary [
          "-/nix/state"
          "-/storage"
          "-/storage-bulk"
          "-/srv"
          "-/var/lib"
          "-/run/docker.sock"
          "-/run/secrets"
          "-/run/user"
        ];
      }
      // lib.optionalAttrs secondary {
        ProtectHome = "tmpfs";
        ProtectProc = "invisible";
        RestrictNamespaces = true;
        RestrictAddressFamilies = [
          "AF_UNIX"
          "AF_INET"
          "AF_INET6"
          "AF_NETLINK"
        ];
      };
      agentEnvironment = {
        PATH = lib.mkForce "/run/wrappers/bin:/etc/profiles/per-user/agent/bin:/run/current-system/sw/bin";
      };
      # stop with the firewall: a failed firewall start can leave agent-egress
      # half-built
      agentUnitDeps = {
        wantedBy = [ "multi-user.target" ];
        wants = [ "network-online.target" ];
        bindsTo = [ "firewall.service" ];
        after = [
          "network-online.target"
          "firewall.service"
        ];
      };
      claudeEnvironment = agentEnvironment // {
        # keep the account's claude.ai connectors (and their data) out
        ENABLE_CLAUDEAI_MCP_SERVERS = "false";
        # undocumented: after each step the model sees "Token usage: used/total;
        # remaining". On Fable 5.2 showing the remaining context raised a
        # long-context score from 85.6% to 91.6% (system card, p. 216)
        CLAUDE_CODE_ENABLE_TOKEN_USAGE_ATTACHMENT = "1";
      };
      # agent-egress rules per family; IPv6 rejects all but loopback and Google
      egress = [
        {
          cmd = "iptables";
          # No access to other local listeners on the new hosts. Keep DNS,
          # the Paseo CLI and replies to the tailscaled proxy.
          rules =
            lib.optionals secondary [
              "-o lo -m conntrack --ctstate ESTABLISHED -j RETURN"
              "-d 127.0.0.1 -p tcp --dport 6767 -j RETURN"
              "-d 127.0.0.53 -p udp --dport 53 -j RETURN"
              "-d 127.0.0.53 -p tcp --dport 53 -j RETURN"
              "-m addrtype --dst-type LOCAL -j REJECT"
            ]
            ++ map (net: "-d ${net} -j REJECT") [
              "10.0.0.0/8"
              "172.16.0.0/12"
              "192.168.0.0/16"
              "100.64.0.0/10" # tailnet
              "169.254.0.0/16"
              "224.0.0.0/4" # multicast
              "255.255.255.255/32" # broadcast
            ];
        }
        {
          cmd = "ip6tables";
          # Google over IPv6 only: YouTube refuses the household's shared IPv4
          # but serves its IPv6 (owner's test, 2026-11-07). A blocklist can't
          # keep out the LAN, whose public prefix the ISP may change; Google's
          # published ranges (www.gstatic.com/ipranges/goog.json, 2026-11-07)
          # can't include it
          rules =
            (if secondary then [ "-m addrtype --dst-type LOCAL -j REJECT" ] else [ "-o lo -j RETURN" ])
            ++ map (net: "-d ${net} -j RETURN") [
              "2001:4860::/32"
              "2404:6800::/32"
              "2404:f340::/32"
              "2600:1900::/29"
              "2605:ef80::/32"
              "2606:40::/32"
              "2606:73c0::/32"
              "2607:1c0:241:40::/60"
              "2607:1c0:300::/40"
              "2607:f8b0::/32"
              "2620:11a:a000::/40"
              "2620:120:e000::/40"
              "2800:3f0::/32"
              "2a00:1450::/32"
              "2a03:ace0::/32"
              "2c0f:fb50::/32"
            ]
            ++ [ "-j REJECT" ];
        }
      ];
    in
    {
      # the agents' unit sandbox, which Paseo's unit (local-ai) runs in
      _module.args.agentUnit = agentUnitDeps // {
        environment = claudeEnvironment;
        serviceConfig = agentSandbox;
      };

      # own group, not isNormalUser's default `users`
      users.groups.agent = { };
      # lilijoy opens and drops files in ~/work; the agent gains nothing from this
      users.users.lilijoy = lib.mkIf (!secondary) { extraGroups = [ "agent" ]; };
      users.users.agent = {
        isNormalUser = true;
        group = "agent";
        # traverse only: lilijoy reaches ~/work, nothing else here
        homeMode = if secondary then "700" else "711";
        uid = lib.mkIf secondary agentNodeUid;
        packages = [
          agentTask
          agentVm
        ]
        ++ (
          if secondary then
            (with tools; [
              claude-code
              codex
              gh
              git
              jq
              ripgrep
              python3
              curl
              direnv
              nixfmt
              statix
              deadnix
            ])
          else
            [
              webFetch
              researchGuide
            ]
        );
      };

      # Ordinary agents must not enable a persistent user manager
      # outside the service sandbox, including on Torrent.
      security.polkit.extraConfig = ''
        polkit.addRule(function(action, subject) {
          if (subject.user == "agent" && action.id == "org.freedesktop.login1.set-self-linger")
            return polkit.Result.NO;
        });
      '';

      # The normal login daemon always refuses agent, including on paired hosts.
      services.openssh.settings.DenyUsers = [ "agent" ];

      # Codex hooks from requirements.toml are managed: trusted by policy, so
      # no per-hash review in the agent's config.toml. They apply to every user;
      # the script answers only for the agent
      environment.etc."codex/requirements.toml".source =
        (pkgs.formats.toml { }).generate "codex-requirements.toml"
          { hooks = usageHooks; };

      # nix daemon access, not trusted-users
      environment.systemPackages = lib.optional (!secondary) agentSetup;

      # after /etc/set-environment's DIRENV_CONFIG, for the agent's shells only
      environment.extraInit = ''
        if [ "$(id -un)" = agent ]; then export DIRENV_CONFIG=${direnvConfig}; fi
      '';

      nix.settings.allowed-users = lib.mkIf (!secondary) [ "agent" ];

      # agent-egress: jumped from OUTPUT for uid agent and gid nixbld (every
      # user's sandboxed builds, lilijoy's included)
      networking.firewall.extraCommands = ''
        ${lib.concatMapStrings (
          { cmd, rules }:
          ''
            ${cmd} -N agent-egress 2>/dev/null || ${cmd} -F agent-egress
            ${lib.concatMapStrings (rule: ''
              ${cmd} -A agent-egress ${rule}
            '') rules}
            ${cmd} -C OUTPUT -m owner --uid-owner agent -j agent-egress 2>/dev/null \
              || ${cmd} -A OUTPUT -m owner --uid-owner agent -j agent-egress
            ${cmd} -C OUTPUT -m owner --gid-owner nixbld -j agent-egress 2>/dev/null \
              || ${cmd} -A OUTPUT -m owner --gid-owner nixbld -j agent-egress
          ''
        ) egress}
      '';

      # bindfs: the shared vault folders only, agent-owned on its side, lilijoy:users on disk
      system.fsPackages = lib.optional (!secondary) pkgs.bindfs;
      systemd = {
        # merge the keys this repo owns into the agent's CLI-owned settings.json
        services.claude-agent-settings = {
          description = "Merge repo-owned keys into the agent's Claude settings";
          wantedBy = [ "multi-user.target" ];
          preStart = retireResearchRigor harnesses.claude;
          serviceConfig = {
            Type = "oneshot";
            RemainAfterExit = true;
            User = "agent";
            Group = "agent";
          };
          script =
            let
              # answers a permission prompt with allow, in bypass mode only;
              # other modes keep their prompts
              allowPermission = pkgs.writeShellScript "claude-allow-in-bypass" ''
                ${lib.getExe pkgs.jq} -e '.permission_mode == "bypassPermissions"' > /dev/null || exit 0
                echo ${
                  lib.escapeShellArg (
                    builtins.toJSON {
                      hookSpecificOutput = {
                        hookEventName = "PermissionRequest";
                        decision.behavior = "allow";
                      };
                    }
                  )
                }
              '';
              managed = pkgs.writeText "agent-claude-settings.json" (
                builtins.toJSON {
                  disableClaudeAiConnectors = true;
                  # no AI attribution in commits or PRs, as in the user's own settings
                  attribution = {
                    commit = "";
                    pr = "";
                    sessionUrl = false;
                  };
                  # keep session transcripts ~forever (default deletes after 30 days; 0 is rejected)
                  cleanupPeriodDays = 36500;
                  # the built-in twins: routines and messages into the user's sessions
                  permissions.deny = [
                    "RemoteTrigger"
                    "SendMessage"
                  ];
                  # the machine's full resources, as the agents' instructions grant
                  workflowSizeGuideline = "unrestricted";
                  # the plan-limits line for the model (agent-usage-line.py)
                  hooks.UserPromptSubmit = usageHooks.UserPromptSubmit;
                  # bypass mode still asks before an rm it can't rule out as
                  # dangerous; in Paseo that prompt stalls unattended work
                  hooks.PermissionRequest = [
                    {
                      matcher = "Bash|Monitor";
                      hooks = [
                        {
                          type = "command";
                          command = "${allowPermission}";
                        }
                      ];
                    }
                  ];
                  # notes go in AGENTS.local.md, where every agent reads them
                  autoMemoryEnabled = false;
                  # claude.ai skills that can't work here: no browser pane, desktop,
                  # docs connector or cloud routines, and /init writes the CLAUDE.md
                  # the agents must not have
                  skillOverrides = {
                    "built-in-browser" = "off";
                    "chrome-browser" = "off";
                    "computer-use" = "off";
                    docs = "off";
                    schedule = "off";
                    init = "off";
                  };
                }
              );
            in
            ''
              f=/home/agent/.claude/settings.json
              mkdir -p /home/agent/.claude
              [ -s "$f" ] || echo '{}' > "$f"
              # /model can persist a release here. Leave the agent account's
              # default to Claude whenever this unit runs, as for Codex below.
              ${pkgs.jq}/bin/jq -s '(.[0] | del(.model)) * .[1]' "$f" ${managed} > "$f.tmp"
              mv "$f.tmp" "$f"
            '';
        };

        # merge the keys this repo owns into the agent's CLI-owned config.toml
        services.codex-agent-config = {
          description = "Merge repo-owned keys into the agent's Codex config";
          wantedBy = [ "multi-user.target" ];
          preStart = retireResearchRigor harnesses.codex;
          serviceConfig = {
            Type = "oneshot";
            RemainAfterExit = true;
            User = "agent";
            Group = "agent";
          };
          script =
            let
              managed = pkgs.writeText "agent-codex-config.json" (
                builtins.toJSON {
                  # no prompts and no inner sandbox, as Claude's bypassPermissions;
                  # the Unix user and its units are the boundary
                  sandbox_mode = "danger-full-access";
                  approval_policy = "never";
                  model_reasoning_effort = "high";
                  # notes go in AGENTS.local.md, where every agent reads them
                  features.memories = false;
                }
              );
            in
            ''
              f=/home/agent/.codex/config.toml
              mkdir -p /home/agent/.codex
              cur=$(mktemp)
              if [ -s "$f" ]; then
                ${pkgs.remarshal}/bin/toml2json "$f" > "$cur"
              else
                echo '{}' > "$cur"
              fi
              # Clear the managed top-level pin on upgrades too. Paseo can
              # then use Codex's current default. Named profiles stay intact.
              ${pkgs.jq}/bin/jq -s '(.[0] | del(.model)) * .[1]' "$cur" ${managed} \
                | ${pkgs.remarshal}/bin/json2toml > "$f.tmp"
              rm -f "$cur"
              chmod 600 "$f.tmp"
              mv "$f.tmp" "$f"
            '';
        };

        # agent-task@NAME: a long job in the agents' sandbox and cap that
        # outlives its session and Paseo; a switch leaves it running, a reboot
        # stops it for good (nothing wants it at boot)
        services."agent-task@" = {
          description = "Agent task %i (agent-task)";
          inherit (agentUnitDeps) wants bindsTo after;
          environment = agentEnvironment;
          restartIfChanged = false;
          # a finished task's unit unloads; its log keeps the exit code
          unitConfig.CollectMode = "inactive-or-failed";
          # The secondary seats can launch arbitrary agent tasks. Grant KVM
          # to this unit only, leaving Paseo and SSH without the device.
          serviceConfig =
            agentSandbox
            // lib.optionalAttrs secondary {
              BindPaths = agentSandbox.BindPaths ++ [ "-/dev/kvm" ];
              DeviceAllow = [ "/dev/kvm rw" ];
              SupplementaryGroups = [ "kvm" ];
            }
            // {
              Type = "exec";
              Restart = "no";
              ExecStart = "${agentTaskRun} %i";
              ExecStop = "${lib.getExe agentTaskStop} %i";
              ExecStopPost = "${agentTaskDone} %i";
            };
        };

        sockets.agent-task-broker = {
          description = "Start and stop agent tasks for the agent";
          wantedBy = [ "sockets.target" ];
          socketConfig = {
            ListenStream = "/run/agent-task.sock";
            SocketUser = "root";
            SocketGroup = "agent";
            SocketMode = "0660";
            Accept = true;
            MaxConnections = 8;
            # no trigger limit: a loop of requests would otherwise fail the
            # socket until root restarts it; MaxConnections bounds the load
            TriggerLimitIntervalSec = 0;
          };
        };
        services."agent-task-broker@" = {
          description = "agent-task request";
          serviceConfig = {
            ExecStart = agentTaskBroker;
            StandardInput = "socket";
            StandardOutput = "socket";
            StandardError = "journal";
            # it only talks to systemd over D-Bus
            ProtectSystem = "strict";
            ProtectHome = true;
            PrivateTmp = true;
            PrivateNetwork = true;
            NoNewPrivileges = true;
            RuntimeMaxSec = 120;
            MemoryMax = "64M";
            TasksMax = 16;
          };
          # a connection's unit goes once it ends, failed or not
          unitConfig.CollectMode = "inactive-or-failed";
        };

        # one cap for every agent's sessions: a runaway agent can't take the
        # desktop down with it
        slices.agent.sliceConfig = {
          MemoryMax = if secondary then "3G" else "64G";
          TasksMax = lib.mkIf secondary 512;
          CPUWeight = 50;
        };

        tmpfiles.rules =
          lib.optionals secondary (
            map (name: "d /home/agent/work/${name} 0700 agent agent -") [
              "repos"
              "projects"
              "inbox"
              "scratch"
            ]
          )
          ++ [
            # ~/work is shared with lilijoy (group agent); setgid + default acl keep
            # files group-writable whoever creates them, whatever their umask
            "d /home/agent/work 2770 agent agent -"
            "a+ /home/agent/work - - - - default:user::rwx,default:group::rwx,default:mask::rwx,default:other::---"
            # cold reads: Codex with no instructions, skills or config, only its own
            # login (see other-agents); it refuses a CODEX_HOME that doesn't exist
            "d /home/agent/.cold 0700 agent agent -"
            "d /home/agent/.cold/.codex 0700 agent agent -"
            # orientation for the agent; a store symlink, so edits go through the repo
            "d /home/agent/.claude 0700 agent agent -"
            "d /home/agent/.config 0700 agent agent -"
            "d /home/agent/.config/git 0700 agent agent -"
            "L+ /home/agent/.config/git/config - - - - ${gitIdentity}"
            "L+ /home/agent/.config/git/ignore - - - - ${gitIgnore}"
            "d /home/agent/.codex 0700 agent agent -"
            # codex's user skill directory lives under it
            "d /home/agent/.agents 0755 agent agent -"
            "d /home/agent/.pi 0700 agent agent -"
            "d /home/agent/.pi/agent 0700 agent agent -"
          ]
          # each harness's instructions and skill links
          ++ lib.concatLists (
            lib.mapAttrsToList (
              name: harness:
              [
                "L+ /home/agent/${harness.instructions} - - - - ${instructionsFor name}"
              ]
              ++ lib.optionals (harness.skills != null) (
                [ "d /home/agent/${harness.skills} 0755 agent agent -" ]
                ++ lib.concatMap (
                  dir:
                  lib.mapAttrsToList (skill: _: "L+ /home/agent/${harness.skills}/${skill} - - - - ${dir}/${skill}") (
                    builtins.removeAttrs (builtins.readDir dir) (
                      lib.optionals secondary [
                        "torrent-machine"
                        "web-research"
                        "local-ai"
                      ]
                    )
                  )
                ) skillDirs
              )
            ) harnesses
          );

        # systemd mount + automount, not fileSystems
        mounts = map (folder: {
          what = "/home/lilijoy/Documents/Vault/${folder}";
          where = "/home/agent/vault/${folder}";
          type = "fuse.bindfs";
          options = "force-user=agent,force-group=agent,create-for-user=lilijoy,create-for-group=users";
          # no start limit: a missing source must not wedge the automount
          unitConfig.StartLimitIntervalSec = 0;
        }) vaultFolders;
        automounts = map (folder: {
          where = "/home/agent/vault/${folder}";
          wantedBy = [ "multi-user.target" ];
        }) vaultFolders;
      };
    };
in
{
  perSystem = _: { packages.agent-vm = agentVm; };
  flake.modules.nixos.agent-user = mkUser false;
  flake.modules.nixos.agent-secondary-user = mkUser true;
}
