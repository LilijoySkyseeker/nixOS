# local-ai: torrent's local models for every agent and the user
# - llama-swap on 127.0.0.1:8080 loads one model at a time on the RX 7900 XTX
#   and kills it after 5 idle minutes, so all its VRAM comes back
# - /srv/models: the model store (zroot/local/models, replicated to homelab)
# - gamemode hook: a game unloads every model and blocks loads until it exits
# - paseo: one remote way into the agent sandbox for Claude, Codex or a local
#   model, tailnet-only through tailscale serve; the agents' subagents and
#   scheduled jobs run in it too, so the owner sees them there
_: {
  flake.modules.nixos."local-ai" =
    {
      config,
      lib,
      pkgs,
      agentUnit,
      ...
    }:
    let
      # the daemon JSON.parses a client's hello before its password check
      # TODO: drop when nixos-unstable's nodejs_26 is 26.15.1 or later (CVE-2026-143945, https://nodejs.org/en/blog/vulnerability/december-2026-json-parse-vulnerability, NixOS/nixpkgs#603772)
      nodejs-paseo =
        let
          version = "26.15.1";
          slim = pkgs.nodejs-slim_26.overrideAttrs (old: {
            inherit version;
            src = pkgs.fetchurl {
              url = "https://nodejs.org/dist/v${version}/node-v${version}.tar.xz";
              sha256 = "d8c56403ffefb6540335541eb03261a3bb107ada6f4f5798b39890f35556e1f7";
            };
            # 26.15.1 carries this histogram commit itself
            patches = builtins.filter (
              p: !(lib.hasInfix "9f57d91e42c7400cf0a5d22ea2aface1e9077531" (p.name or ""))
            ) old.patches;
            doCheck = false;
          });
        in
        if lib.versionAtLeast pkgs.nodejs-slim_26.version version then
          pkgs.nodejs_26
        else
          pkgs.callPackage "${pkgs.path}/pkgs/development/web/nodejs/symlink.nix" { nodejs-slim = slim; };
      # TODO: drop when Paseo supports provider default modes: https://github.com/getpaseo/paseo/blob/main/docs/custom-providers.md
      paseo = (pkgs.paseo.override { nodejs_26 = nodejs-paseo; }).overrideAttrs (old: {
        patches = (old.patches or [ ]) ++ [
          ./paseo/default-permissions.patch
          # TODO: drop when https://github.com/getpaseo/paseo/issues/3248 is fixed
          ./paseo/cli-notify.patch
        ];
      });
      models = "/srv/models";
      llamaServer = lib.getExe' pkgs.llama-cpp-vulkan "llama-server";
      qwen4Server = lib.getExe' (pkgs.callPackage ../../files/llama-qwen4.nix { }) "llama-server";
      qwen4Guard = "${pkgs.python3}/bin/python3 -I ${./local-ai/desktop-guard.py}";
      swapUrl = "http://127.0.0.1:${toString config.services.llama-swap.port}";

      # qwen's template raises on a system message after the first; this one
      # renders it as a system turn
      qwenTemplate = ./local-ai/qwen3.8-mid-system.jinja;

      gamingMarker = "/run/local-ai/gaming";

      # gamemode runs these as the user who started the game
      gamingStart = pkgs.writeShellScript "local-ai-gaming-start" ''
        touch ${gamingMarker} || true
        # block loads first, so nothing reloads behind the unload
        ${lib.getExe pkgs.curl} -s -m 4 -X PUT -H 'Content-Type: application/json' \
          -d '{"name":"gaming"}' ${swapUrl}/api/profiles/active || true
        ${lib.getExe pkgs.curl} -s -m 14 -X POST ${swapUrl}/api/models/unload || true
      '';
      gamingEnd = pkgs.writeShellScript "local-ai-gaming-end" ''
        rm -f ${gamingMarker}
        ${lib.getExe pkgs.curl} -s -m 4 -X PUT -H 'Content-Type: application/json' \
          -d '{"name":null}' ${swapUrl}/api/profiles/active || true
      '';

      # repo-owned keys merged into the agent's ~/.paseo/config.json; the
      # daemon password's bcrypt hash comes from the host's sops secret, never here
      paseoManaged = pkgs.writeText "paseo-managed.json" (
        builtins.toJSON {
          daemon = {
            listen = "127.0.0.1:6767";
            # tailscale serve forwards this Host; ip and localhost are allowed by default
            hostnames = [ "torrent.taila4ae6c.ts.net" ];
            # explicit: a config that omits it keeps the legacy relay-on behavior
            relay.enabled = false;
            # agents delegate with the `paseo` cli, one way for every harness
            mcp.injectIntoAgents = false;
          };
          features.webUi.enabled = false;
          agents.providers = {
            # the same binaries the other agent units run
            claude.command = [ (lib.getExe pkgs.claude-code) ];
            codex.command = [ (lib.getExe pkgs.codex) ];
            # the local model in Pi: four tools and a ~1.5K-token system prompt,
            # where Codex's ~10-25K re-prefilled on every cold start (trial
            # 2026-11-18: 9/9 tasks in 238 s, OpenCode 9/9 in 673 s). Pi reads
            # its model and default from piModels and piSettings
            local-pi = {
              extends = "pi";
              label = "Local";
              description = "A local model on torrent's GPU (llama-swap), in the Pi harness";
              command = [ (lib.getExe pkgs.pi-coding-agent) ];
            };
          }
          # providers removed from torrent: the merge keeps old keys, so their
          # live `enabled = true` must be overwritten
          //
            lib.genAttrs
              [
                "opencode"
                "antigravity"
                # the local model moved to Pi (2026-11-18)
                "local-codex"
              ]
              (_: {
                enabled = false;
              });
        }
      );

      qwen4Pi = {
        reasoning = true;
        input = [
          "text"
          "image"
        ];
        # Qwen4 has no medium: retain Pi's middle level as high.
        thinkingLevelMap = {
          minimal = null;
          low = "low";
          medium = "high";
          high = "high";
          xhigh = "xhigh";
        };
        samplingParamsByThinkingLevel.off = {
          temperature = 0.7;
          top_p = 0.8;
          presence_penalty = 1.5;
        };
        contextWindow = 262144;
        maxTokens = 8192;
      };

      qwen4Backend = directory: shard: {
        cmd = lib.concatStringsSep " " [
          qwen4Guard
          qwen4Server
          "--host 127.0.0.1 --port \${PORT}"
          "-m ${models}/${directory}/${shard}"
          "--mmproj ${models}/${directory}/mmproj-BF16.gguf --no-mmproj-offload"
          # CPU28 leaves daytime headroom at 256K; table is lazy on CPU.
          "-ngl 99 --n-cpu-moe 28 -c 262144 -np 1 -fa on -ctk q8_0 -ctv q8_0"
          "--load-mode mmap --lazy-mode on -ot per_layer_token_embd=CPU --fit off"
          "--spec-type draft-mtp --spec-draft-n-max 2"
          "--temp 1.0 --top-p 0.95 --top-k 20 --min-p 0"
          # Native defaults are high/preserve_thinking; forcing high here
          # conflicts with enable_thinking=false in off-mode requests.
          "--jinja"
          "--metrics"
        ];
      };

      # Pi's endpoint for the local model, wholly the repo's; Pi only reads it
      piModels = pkgs.writeText "pi-models.json" (
        builtins.toJSON {
          providers.local = {
            baseUrl = "${swapUrl}/v1";
            api = "openai-completions";
            apiKey = "local";
            # Each model maps Pi's levels to its native template efforts.
            compat = {
              thinkingFormat = "chat-template";
              chatTemplateKwargs = {
                enable_thinking."$var" = "thinking.enabled";
                reasoning_effort."$var" = "thinking.effort";
                preserve_thinking = true;
              };
            };
            models = [
              (
                qwen4Pi
                // {
                  id = "qwen4-35b-a3b";
                  name = "Qwen4-35B-A3B IQ4_XS (local)";
                }
              )
              (
                qwen4Pi
                // {
                  id = "qwen4-35b-a3b-unbound";
                  name = "Qwen4-35B-A3B-Unbound by nokeep (IQ4_XS, optional)";
                }
              )
              {
                id = "qwen3.8-27b";
                name = "Qwen3.8-27B (local)";
                reasoning = true;
                input = [
                  "text"
                  "image"
                ];
                # the template knows low, medium and xhigh
                thinkingLevelMap = {
                  minimal = null;
                  low = "low";
                  medium = "medium";
                  high = "xhigh";
                };
                # Qwen's non-thinking sampling; thinking uses the server's
                samplingParamsByThinkingLevel.off = {
                  temperature = 0.7;
                  top_p = 0.8;
                  presence_penalty = 1.5;
                };
                # the server's -c
                contextWindow = 65536;
                maxTokens = 32768;
              }
            ];
          };
        }
      );
      # merged into Pi's settings.json, which Pi also writes itself
      piSettings = pkgs.writeText "pi-settings.json" (
        builtins.toJSON {
          defaultProvider = "local";
          defaultModel = "qwen4-35b-a3b";
          # Reserve response/safety room plus tool bursts; keep useful recent work.
          compaction.modelOverrides =
            lib.genAttrs [ "local/qwen4-35b-a3b" "local/qwen4-35b-a3b-unbound" ]
              (_: {
                reserveTokens = 32768;
                keepRecentTokens = 16384;
              });
          # local work stays local: no install/update reporting
          enableInstallTelemetry = false;
          # llama-swap manages models, not Pi's /llama router
          extensions = [ "-builtin:llama.cpp" ];
        }
      );

      # the hash paseo-agent-config writes from the host's sops secret
      paseoHasPassword = pkgs.writeShellScript "paseo-has-password" ''
        exec ${lib.getExe pkgs.jq} -e '.daemon.auth.password | strings | startswith("$2")' /home/agent/.paseo/config.json
      '';

      # the agent's sessions write models; privilege on the units, not the user
      agentModelAccess = {
        ReadWritePaths = [ models ];
        SupplementaryGroups = [ "models" ];
      };
      # the agents' scheduled jobs; a prompt changes only through a reviewed PR,
      # and reaches paseo at torrent's next boot or switch (agent-schedules).
      # Maintenance runs at noon, well after the update, and reads its runs.
      agentJobs = [
        {
          name = "job:update";
          cron = "15 0 * * *";
          prompt = ./agent-jobs/update.md;
        }
        {
          name = "job:maintenance";
          cron = "0 12 * * 1";
          prompt = ./agent-jobs/maintenance.md;
        }
      ];
      agentJobsFile = pkgs.writeText "agent-jobs.json" (
        builtins.toJSON (
          map (
            j: j // { prompt = builtins.readFile j.prompt + builtins.readFile ./agent-jobs/ending.md; }
          ) agentJobs
        )
      );
      # makes the daemon's job:* schedules match agentJobs. It updates only
      # what differs, since a new cadence resets the next run and would drop
      # one missed while torrent was off. The owner's pause from the app stays;
      # an edited prompt, time, provider, folder or archive switch goes back
      agentSchedulesSync = pkgs.writeShellApplication {
        name = "agent-schedules-sync";
        runtimeInputs = [
          paseo
          pkgs.jq
        ];
        text = ''
          want=${agentJobsFile}
          tz=${config.time.timeZone}
          have=""
          for _ in $(seq 60); do
            have=$(paseo schedule ls --json 2>/dev/null) && break
            sleep 2
          done
          [ -n "$have" ] || { echo "paseo daemon not reachable" >&2; exit 1; }

          # job:* schedules no longer declared, and duplicates of declared ones
          jq -r --slurpfile want "$want" '
            [.[] | select((.name // "") | startswith("job:"))] | group_by(.name)[]
            | .[0].name as $n
            | if any($want[0][]; .name == $n) then .[1:][] else .[] end
            | .id' <<<"$have" | while read -r id; do
            paseo schedule delete "$id" >/dev/null
          done

          jq -c '.[]' "$want" | while read -r job; do
            name=$(jq -r .name <<<"$job")
            cron=$(jq -r .cron <<<"$job")
            prompt=$(jq -r .prompt <<<"$job")
            id=$(jq -r --arg n "$name" 'map(select(.name == $n))[0].id // empty' <<<"$have")
            if [ -z "$id" ]; then
              id=$(paseo schedule create --name "$name" --cron "$cron" --timezone "$tz" \
                --provider claude --cwd /home/agent/work --no-archive-on-finish "$prompt" --json | jq -r .id)
            fi
            cur=$(paseo schedule inspect "$id" --json)
            args=()
            [ "$(jq -r '.cadence.expression + " " + .cadence.timezone' <<<"$cur")" = "$cron $tz" ] \
              || args+=(--cron "$cron" --timezone "$tz")
            [ "$(jq -r .prompt <<<"$cur")" = "$prompt" ] || args+=(--prompt "$prompt")
            [ "$(jq -r '.target.config | .provider + " " + .cwd' <<<"$cur")" = "claude /home/agent/work" ] \
              || args+=(--provider claude --cwd /home/agent/work)
            # a run archives itself unless it needs the owner (agent-jobs/ending.md),
            # so paseo must not archive every run when it ends
            [ "$(jq -r .target.config.archiveOnFinish <<<"$cur")" = false ] \
              || args+=(--no-archive-on-finish)
            [ ''${#args[@]} -eq 0 ] || paseo schedule update "$id" "''${args[@]}" >/dev/null
          done
        '';
      };
    in
    {
      # model store: the agent downloads into it, llama-swap reads it
      users.groups.models = { };
      systemd.tmpfiles.rules = [
        "d ${models} 0775 root models -"
        # the gamemode hooks run as whoever plays
        "d /run/local-ai 1777 root root -"
      ];

      services.llama-swap = {
        enable = true;
        # swapUrl and the gaming hooks call this address; the module default is `localhost`
        listenAddress = "127.0.0.1";
        port = 8080;
        settings = {
          # no stored request/response bodies: private prompts stay out of its api
          captureBuffer = 0;
          globalTTL = 300;
          models = {
            "qwen4-35b-a3b" = qwen4Backend "qwen4-35b-a3b" "Qwen4-35B-A3B-UD-IQ4_XS-00001-of-00002.gguf";
            "qwen4-35b-a3b-unbound" =
              qwen4Backend "qwen4-35b-a3b-unbound" "Qwen4-35B-A3B-Unbound-IQ4_XS-00001-of-00002.gguf";
            "qwen3.8-27b" = {
              cmd = lib.concatStringsSep " " [
                llamaServer
                "--port \${PORT}"
                # Unsloth's Dynamic 3.1 re-upload of 2026-11-11
                "-m ${models}/qwen3.8-27b/Qwen3.8-27B-UD3.1-Q4_K_M.gguf"
                "--mmproj ${models}/qwen3.8-27b/mmproj-F16.gguf"
                # one slot, flash attention on, q8_0 KV: about 20.5 GB in VRAM,
                # where f16 KV over 4 auto slots filled the card and spilled to GTT
                "-ngl 99 -c 65536 -np 1 -fa on -ctk q8_0 -ctv q8_0"
                # the model's own multi-token prediction head, about 2x generation
                "--spec-type draft-mtp"
                # Qwen's thinking-mode sampling; llama-server's defaults differ
                "--temp 1.0 --top-p 0.95 --top-k 20 --min-p 0"
                "--jinja --chat-template-file ${qwenTemplate}"
                # the template defaults to xhigh, which thinks for minutes over small tasks
                "--chat-template-kwargs '{\"reasoning_effort\":\"medium\"}'"
                "--metrics"
              ];
            };
          };
          # the gamemode hook's profile: every model answers 404, so nothing loads
          profiles.gaming = {
            pins = lib.genAttrs (lib.attrNames config.services.llama-swap.settings.models) (_: null);
          };
        };
      };

      systemd.services.llama-swap = {
        serviceConfig = {
          # CPU experts yield to the desktop when cores are contended.
          CPUWeight = 20;
          # loopback only: models come from /srv/models, never the network
          IPAddressAllow = "localhost";
          IPAddressDeny = "any";
        };
      };

      # games have the GPU first
      programs.gamemode.settings.custom = {
        start = "${gamingStart}";
        end = "${gamingEnd}";
      };

      # paseo: merge the keys this repo owns into the agent's CLI-owned config
      systemd.services.paseo-agent-config = {
        description = "Merge repo-owned keys into the agent's Paseo config";
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          User = "agent";
        };
        script = ''
          f=/home/agent/.paseo/config.json
          mkdir -p -m 700 /home/agent/.paseo
          [ -s "$f" ] || echo '{}' > "$f"
          # the merge keeps old keys; local-pi is wholly the repo's, so a key
          # removed from it here also goes from the live config. Gone with the
          # patches that added them (2026-11-29): the API-credit profile, and
          # GPT-Live's voice keys, which Paseo's strict config would refuse
          ${lib.getExe pkgs.jq} -s '
            .[1].agents.providers."local-pi" as $local
            | (.[0] * .[1])
            | .agents.providers."local-pi" = $local
            | del(.agents.providers."claude-api-credits")
            | del(.features.voiceMode.idleCloseSeconds, .features.voiceMode.liveVoice, .features.voiceMode.whileAgentWorks)
          ' "$f" ${paseoManaged} > "$f.tmp"
          # the password hash, from a paseo-password-hash credential the host
          # loads from sops
          hash="''${CREDENTIALS_DIRECTORY:-}/paseo-password-hash"
          ${lib.getExe pkgs.jq} --rawfile h "$hash" '.daemon.auth.password = ($h | rtrimstr("\n"))' "$f.tmp" > "$f.tmp2"
          mv "$f.tmp2" "$f.tmp"
          mv "$f.tmp" "$f"
          # Pi, local-pi's harness
          mkdir -p -m 700 /home/agent/.pi/agent
          ln -sfn ${piModels} /home/agent/.pi/agent/models.json
          p=/home/agent/.pi/agent/settings.json
          [ -s "$p" ] || echo '{}' > "$p"
          ${lib.getExe pkgs.jq} -s '.[0] * .[1]' "$p" ${piSettings} > "$p.tmp"
          mv "$p.tmp" "$p"
          # a switch re-runs this step but leaves Paseo running: hand it the
          # new config (new sessions get the new Claude Code and Codex). Not
          # running yet at boot; Paseo reads the file when it starts
          if ${pkgs.systemd}/bin/systemctl is-active -q paseo.service; then
            HOME=/home/agent ${lib.getExe paseo} daemon reload --json || true
          fi
        '';
      };

      # the paseo daemon, in the same sandbox as the agents' units
      systemd.services.paseo = {
        description = "Paseo daemon: Claude, Codex and local-model sessions in the agent sandbox";
        inherit (agentUnit)
          wantedBy
          bindsTo
          environment
          ;
        # wants, not requires: the switch's restart of the config step would
        # stop Paseo with it
        wants = agentUnit.wants ++ [ "paseo-agent-config.service" ];
        after = agentUnit.after ++ [ "paseo-agent-config.service" ];
        # a switch leaves every agent session and its jobs running (owner,
        # 2026-11-09); a new Paseo takes effect at the next boot or
        # `systemctl restart paseo`, its config at once (paseo-agent-config)
        restartIfChanged = false;
        serviceConfig = lib.mkMerge [
          agentUnit.serviceConfig
          agentModelAccess
          {
            # without a password paseo grants owner rights to any client, and a
            # web page's websocket to loopback needs no cors: no password, no daemon
            ExecCondition = "${paseoHasPassword}";
            ExecStart = "${lib.getExe paseo} daemon run";
          }
        ];
      };

      # agents start subagents with `paseo run`; job runs end with job-done
      users.users.agent.packages = [
        paseo
        (pkgs.writeShellApplication {
          name = "job-done";
          runtimeInputs = [
            paseo
            pkgs.jq
            pkgs.util-linux
          ];
          text = builtins.readFile ./paseo/job-done.sh;
        })
      ];

      # the scheduled jobs live in the daemon, so each run shows in the app;
      # this unit declares them there again whenever they change
      systemd.services.agent-schedules = {
        description = "Declare the agents' scheduled jobs as Paseo schedules";
        wantedBy = [ "multi-user.target" ];
        wants = [ "paseo.service" ];
        after = [ "paseo.service" ];
        environment.HOME = "/home/agent";
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          User = "agent";
          Group = "agent";
          ExecStart = lib.getExe agentSchedulesSync;
        };
      };

      # sends "continue" to a Claude or Codex agent stopped on a usage limit once its
      # quota is back
      # TODO: drop when Paseo resumes agents after a usage limit itself
      systemd.services.paseo-resume = {
        description = "Resume Paseo agents after their usage limit resets";
        # multi-user.target, so activation starts it while paseo is already running
        wantedBy = [ "multi-user.target" ];
        after = [ "paseo.service" ];
        serviceConfig = {
          ExecStart = "${lib.getExe pkgs.nodejs} ${./paseo/resume-after-limit.mjs} ${paseo}/lib/paseo";
          Restart = "always";
          RestartSec = 30;
          User = "agent";
        };
      };

      # tailnet-only https in front of paseo; tailscaled (root) proxies to loopback,
      # which the agent's egress rules never see. never funnel
      systemd.services.paseo-tailscale-serve = {
        description = "Expose Paseo on the tailnet (tailscale serve, not funnel)";
        # after the config step has written the password, or the condition below
        # fails on a first boot and nothing retries it
        after = [
          "tailscaled-autoconnect.service"
          "paseo-agent-config.service"
        ];
        wantedBy = [ "multi-user.target" ];
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          # never publish a paseo without its password (a fresh ~/.paseo has none)
          ExecCondition = "${paseoHasPassword}";
          ExecStart = "${lib.getExe config.services.tailscale.package} serve --bg --https=6767 http://127.0.0.1:6767";
          ExecStop = "${lib.getExe config.services.tailscale.package} serve --https=6767 off";
        };
      };
    };
}
