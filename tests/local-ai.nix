# VM test: local-ai's services without a GPU: llama-swap's routing and the
# gamemode hook's block, paseo in the agent sandbox
{
  pkgs,
  agentUserModule,
  localAiModule,
}:
let
  # a Claude Code update, as the switch test sees it: a new store path in
  # Paseo's managed config
  newClaude = pkgs.writeShellScriptBin "claude" "echo 9.9.9";
in
pkgs.testers.runNixOSTest {
  name = "local-ai";

  # agent-user sets nixpkgs options of its own, so the node imports nixpkgs
  # itself and needs torrent's unfree setting and overlays
  node.pkgsReadOnly = false;
  defaults.nixpkgs.config.allowUnfree = true;
  defaults.nixpkgs.overlays = pkgs.overlays;

  nodes.machine =
    { lib, config, ... }:
    let
      # Keep the declared settings inspectable; replace only GPU children in this VM.
      stubSettings = pkgs.writeText "local-ai-stub.json" (
        builtins.toJSON (
          config.services.llama-swap.settings
          // {
            globalTTL = 30; # Exercise idle reload without a five-minute VM wait.
            models = lib.mapAttrs (
              _: model:
              model
              // {
                cmd =
                  "${pkgs.python3}/bin/python3 -I ${./local-ai-backend-stub.py} --port \${PORT} -m "
                  + (builtins.elemAt (builtins.match ".* -m ([^ ]+) .*" model.cmd) 0);
              }
            ) config.services.llama-swap.settings.models;
          }
        )
      );
    in
    {
      imports = [
        agentUserModule
        localAiModule
      ];
      users.users.lilijoy.isNormalUser = true;
      systemd.services.llama-swap.serviceConfig.ExecStart =
        lib.mkForce "${pkgs.lib.getExe pkgs.llama-swap} --config ${stubSettings} --listen 127.0.0.1:8080";
      # paseo 0.15's daemon, its worker and each CLI call outgrow the default 1 GiB
      virtualisation.memorySize = 2048;
      # mirror torrent: iptables firewall backend
      networking.nftables.enable = false;
      # mirror torrent: the agent jobs' schedules use it
      time.timeZone = "America/Los_Angeles";
      # no tailnet in the VM
      systemd.services.paseo-tailscale-serve.wantedBy = lib.mkForce [ ];
      # stands in for torrent's sops secret: bcrypt of "vm-secret"
      environment.etc."paseo-test-hash".text =
        "$2b$10$6uKC1atpyRerzGiJpPO.EuRdbYW2bfwXkdKbNKqvGrugpC4fA1K0O";
      systemd.services.paseo-agent-config.serviceConfig.LoadCredential =
        "paseo-password-hash:/etc/paseo-test-hash";
      environment.systemPackages = [
        pkgs.curl
        pkgs.jq
      ];
      # what a switch most often brings: a new Claude Code and an egress rule
      specialisation.update.configuration = {
        nixpkgs.overlays = [ (_: _: { claude-code = newClaude; }) ];
        networking.firewall.extraCommands = lib.mkAfter "# changed";
      };
    };

  testScript =
    { nodes, ... }:
    let
      custom = nodes.machine.programs.gamemode.settings.custom;
      resumeExec = nodes.machine.systemd.services.paseo-resume.serviceConfig.ExecStart;
      resumeScript = builtins.elemAt (pkgs.lib.splitString " " resumeExec) 1;
    in
    ''
      import json

      machine.wait_for_unit("multi-user.target")

      machine.wait_for_unit("llama-swap.service")
      machine.wait_for_open_port(8080)
      assert machine.succeed("systemctl show -P CPUWeight llama-swap").strip() == "20"

      with subtest("declared optional model preserves the normal stack and exclusive router"):
          declared = json.loads(${builtins.toJSON (builtins.toJSON nodes.machine.services.llama-swap.settings)})
          assert declared["globalTTL"] == 300 and declared["captureBuffer"] == 0
          assert all(pin is None for pin in declared["profiles"]["gaming"]["pins"].values())
          normal = declared["models"]["qwen4-35b-a3b"]["cmd"]
          optional = declared["models"]["qwen4-35b-a3b-unbound"]["cmd"]
          assert optional.replace("/qwen4-35b-a3b-unbound/v1.4-5602bf05/", "/qwen4-35b-a3b/").replace("Qwen4-35B-A3B-Unbound-IQ4_XS", "Qwen4-35B-A3B-UD-IQ4_XS") == normal
          for required in ["--n-cpu-moe 28", "-c 262144 -np 1", "-ctk q8_0 -ctv q8_0", "--spec-draft-n-max 2", "--no-mmproj-offload"]:
              assert required in optional, optional
          assert "--chat-template-kwargs" not in optional

      def selected(model):
          request = json.dumps({"model":model, "messages":[{"role":"user","content":"hi"}]})
          body = machine.succeed("curl -sf -m 30 127.0.0.1:8080/v1/chat/completions -H 'content-type: application/json' "
              + f"-d '{request}'")
          return json.loads(json.loads(body)["choices"][0]["message"]["content"])

      with subtest("gamemode hook blocks loads, and its end lifts the block"):
          def status(model):
              return machine.succeed(
                  "curl -s -o /dev/null -w '%{http_code}' -m 30 127.0.0.1:8080/v1/chat/completions "
                  "-H 'content-type: application/json' "
                  f"""-d '{{"model":"{model}","messages":[{{"role":"user","content":"hi"}}]}}'"""
              ).strip()
          gaming_child = selected("qwen4-35b-a3b-unbound")
          # the hooks run as the user who started the game
          machine.succeed("su lilijoy -s /bin/sh -c ${custom.start}")
          machine.fail(f"test -d /proc/{gaming_child['pid']}")
          active = machine.succeed("curl -sf 127.0.0.1:8080/api/profiles | jq -r .active").strip()
          assert active == "gaming", active
          for model in ["muse-glimmer-1.5-30b", "qwen4-35b-a3b", "qwen4-35b-a3b-unbound"]:
              assert status(model) == "404", f"{model} loaded while gaming"
          machine.succeed("su lilijoy -s /bin/sh -c ${custom.end}")
          active = machine.succeed("curl -sf 127.0.0.1:8080/api/profiles | jq -r .active").strip()
          assert active == "null", active
          # The VM stub can load after gaming; the real GPU path is checked separately.
          assert status("muse-glimmer-1.5-30b") != "404", "still blocked after the game ended"

      with subtest("optional selection is exclusive, Glimmer works, idle unloads"):
          previous = selected("qwen4-35b-a3b")
          for model in ["qwen4-35b-a3b-unbound", "muse-glimmer-1.5-30b", "qwen4-35b-a3b"]:
              current = selected(model)
              assert f"/{model}/" in current["path"], current
              machine.fail(f"test -d /proc/{previous['pid']}")
              previous = current
          machine.wait_until_fails(f"test -d /proc/{previous['pid']}", timeout=45)
          assert selected("qwen4-35b-a3b")["pid"] != previous["pid"]
          machine.succeed("curl -sf -X POST 127.0.0.1:8080/api/models/unload")

      with subtest("paseo: agent sandbox"):
          machine.wait_for_unit("paseo-agent-config.service")
          cfg = machine.succeed("cat /home/agent/.paseo/config.json")
          # local-pi's Pi lists the local model as its default, from the repo's files
          pi = machine.succeed("jq -r '.agents.providers.\"local-pi\".command[0]' /home/agent/.paseo/config.json").strip()
          models = machine.succeed(f"runuser -u agent -- {pi} --list-models")
          assert all(name in models for name in ["muse-glimmer-1.5-30b", "qwen4-35b-a3b", "qwen4-35b-a3b-unbound", "local"]), models
          pis = machine.succeed("jq -c . /home/agent/.pi/agent/settings.json")
          settings = json.loads(pis)
          assert settings["defaultModel"] == "qwen4-35b-a3b", settings
          assert settings["compaction"]["modelOverrides"]["local/qwen4-35b-a3b"] == {"reserveTokens":32768,"keepRecentTokens":16384}, settings
          assert settings["compaction"]["modelOverrides"]["local/qwen4-35b-a3b-unbound"] == {"reserveTokens":32768,"keepRecentTokens":16384}, settings
          assert "reserveTokens" not in settings["compaction"], "model override leaked into global settings"
          machine.succeed("${pkgs.nodejs}/bin/node ${./pi-compaction.mjs} ${pkgs.pi-coding-agent}/lib/node_modules/pi-monorepo /home/agent/.pi/agent/settings.json /home/agent/.pi/agent/models.json")
          assert machine.succeed("readlink /home/agent/.pi/agent/AGENTS.md").strip().startswith("/nix/store/")
          # what Pi sends per thinking level, caught by a stub in place of the server
          machine.succeed("mkdir -p /tmp/pihome/.pi/agent && sed s/:8080/:18093/ /home/agent/.pi/agent/models.json > /tmp/pihome/.pi/agent/models.json")
          machine.succeed("${pkgs.python3}/bin/python3 -I ${./pi-request-stub.py} /tmp/req.jsonl >/dev/null 2>&1 &")
          machine.wait_for_open_port(18093)
          def sent(level, model="muse-glimmer-1.5-30b"):
              machine.succeed("rm -f /tmp/req.jsonl")
              machine.succeed(f"PI_CODING_AGENT_DIR=/tmp/pihome/.pi/agent timeout 60 {pi} -p --no-session --model local/{model} --thinking {level} hi </dev/null >/dev/null 2>&1")
              receipts = machine.succeed("cat /tmp/req.jsonl").strip().splitlines()
              assert len(receipts) == 1, receipts
              request = json.loads(receipts[0])
              assert request["model"] == model, request
              return request
          for level in ["low", "medium", "high", "xhigh"]:
              request = sent(level)
              assert request["chat_template_kwargs"] == {"reasoning_effort": level}, request
              assert request["max_completion_tokens"] == 8192, request
          for qwen4_model in ["qwen4-35b-a3b", "qwen4-35b-a3b-unbound"]:
              for level, expected in [("low","low"), ("medium","high"), ("high","high"), ("xhigh","xhigh")]:
                  request = sent(level, qwen4_model)
                  assert request["chat_template_kwargs"]["reasoning_effort"] == expected, request
                  assert request["chat_template_kwargs"]["preserve_thinking"] is True, request
                  assert request["max_completion_tokens"] == 8192, request
              request = sent("off", qwen4_model)
              assert request["chat_template_kwargs"]["enable_thinking"] is False and request["temperature"] == 0.7, request
          assert machine.succeed("jq -r .daemon.mcp.injectIntoAgents /home/agent/.paseo/config.json").strip() == "false", cfg
          # the hash comes from the credential, and the merge writes it back over a
          # stale one
          want = machine.succeed("cat /etc/paseo-test-hash").strip()
          assert machine.succeed("jq -r .daemon.auth.password /home/agent/.paseo/config.json").strip() == want, cfg
          machine.succeed("""jq '.daemon.auth.password = "x" | .agents.providers.opencode.enabled = true | .agents.providers.antigravity.enabled = true | .agents.providers."local-pi".env.STALE = "1" | .agents.providers."local-codex".enabled = true | .agents.providers."claude-api-credits" = {extends: "claude", limitFallback: true} | .features.voiceMode = {enabled: true, liveVoice: "marin", idleCloseSeconds: 30, whileAgentWorks: "reopen"}' /home/agent/.paseo/config.json > /tmp/c && install -o agent -g agent -m 600 /tmp/c /home/agent/.paseo/config.json""")
          machine.succeed("systemctl restart paseo-agent-config")
          assert machine.succeed("jq -r .daemon.auth.password /home/agent/.paseo/config.json").strip() == want
          for p in ["opencode", "antigravity", "local-codex"]:
              assert machine.succeed(f"""jq -r '.agents.providers."{p}".enabled' /home/agent/.paseo/config.json""").strip() == "false", p
          # a key the repo dropped from local-pi goes from the live config too
          assert machine.succeed("""jq -r '.agents.providers."local-pi".env.STALE' /home/agent/.paseo/config.json""").strip() == "null"
          # the removed GPT-Live keys go, the upstream one stays
          assert machine.succeed("jq -c .features.voiceMode /home/agent/.paseo/config.json").strip() == '{"enabled":true}'
          # the removed API-credit profile is deleted, not left disabled
          assert machine.succeed("""jq -r '.agents.providers | has("claude-api-credits")' /home/agent/.paseo/config.json""").strip() == "false"
          prop = lambda p: machine.succeed(f"systemctl show paseo -p {p} --value").strip()
          # every agent session and scheduled job runs in this unit
          for p, want in [("User", "agent"), ("Slice", "agent.slice"), ("PrivateDevices", "yes"), ("NoNewPrivileges", "yes"),
                          ("PrivateTmp", "yes"), ("ProtectSystem", "strict")]:
              assert prop(p) == want, f"paseo {p}={prop(p)!r}"
          assert "/home/agent" in prop("ReadWritePaths"), prop("ReadWritePaths")
          for sock in ["/run/mullvad-vpn", "/run/tailscale", "/run/libvirt"]:
              assert sock in prop("InaccessiblePaths"), f"{sock} not inaccessible: {prop('InaccessiblePaths')!r}"
          assert "firewall.service" in prop("BindsTo"), prop("BindsTo")
          assert "firewall.service" in prop("After"), prop("After")
          allow, binds = prop("DeviceAllow"), prop("BindPaths")
          for dev in ["/dev/kvm", "/dev/kfd", "/dev/dri/by-path/"]:
              assert dev in allow, f"{dev} not allowed: {allow!r}"
          assert "/dev/dri" in binds and "/dev/kvm" in binds, binds
          assert "tun" not in allow + binds, "tun exposed"
          # no password (the hash removed): the daemon declines to start
          machine.succeed("systemctl stop paseo")
          machine.succeed("""jq 'del(.daemon.auth)' /home/agent/.paseo/config.json > /tmp/c && install -o agent -g agent -m 600 /tmp/c /home/agent/.paseo/config.json""")
          machine.succeed("systemctl start paseo || true")
          assert prop("ActiveState") != "active", "paseo ran without a password"
          # with the credential's hash back it starts, and refuses anonymous clients
          machine.succeed("systemctl restart paseo-agent-config")
          machine.succeed("systemctl start paseo")
          machine.wait_for_open_port(6767, timeout=120)
          anon = machine.succeed("curl -s -o /dev/null -w '%{http_code}' 127.0.0.1:6767/api/agents").strip()
          assert anon == "401", f"anonymous /api/agents: {anon}"
          authed = machine.succeed("curl -s -o /dev/null -w '%{http_code}' -H 'Authorization: Bearer vm-secret' 127.0.0.1:6767/api/agents").strip()
          assert authed != "401", f"authenticated /api/agents: {authed}"

      with subtest("paseo-resume: rides out a daemon restart without failing"):
          # a switch restarts both at once; the resumer must wait for the socket
          machine.succeed("systemctl restart paseo paseo-resume")
          machine.wait_for_open_port(6767, timeout=120)
          # a first poll against the real daemon answered (its query is accepted)
          machine.wait_until_succeeds("journalctl -u paseo-resume --since=-2min -o cat | grep -qx watching", timeout=60)
          n = machine.succeed("systemctl show -P NRestarts paseo-resume").strip()
          assert n == "0", f"paseo-resume restarted {n} times"
          machine.succeed("systemctl is-active paseo-resume")

      with subtest("paseo-resume: decides on recorded limit messages"):
          machine.succeed("${pkgs.nodejs}/bin/node ${./paseo-resume.mjs} ${resumeScript}")

      with subtest("agent-schedules: the jobs declared in the daemon, kept in step"):
          paseo = "runuser -u agent -- env HOME=/home/agent /etc/profiles/per-user/agent/bin/paseo"
          names = lambda: machine.succeed(f"{paseo} schedule ls --json | jq -r '[.[].name] | sort | join(\" \")'").strip()
          by_id = lambda n: machine.succeed(f"{paseo} schedule ls --json | jq -r --arg n {n} 'map(select(.name == $n))[0].id'").strip()
          # inspect, not ls: ls flattens cadence to a string and has no prompt
          field = lambda n, q: machine.succeed(f"{paseo} schedule inspect {by_id(n)} --json | jq -r '{q}'").strip()
          want = "job:maintenance job:update"
          machine.succeed("systemctl restart agent-schedules")
          assert names() == want, names()
          # a stray job, a hand-edited prompt; an untouched cadence keeps its next run
          machine.succeed(f"{paseo} schedule create --name job:old --cron '0 1 * * *' --provider claude --cwd /home/agent/work old")
          machine.succeed(f"{paseo} schedule update {by_id('job:maintenance')} --prompt drift --cwd /tmp --archive-on-finish")
          assert field("job:maintenance", ".target.config.archiveOnFinish") == "true"
          # runs archive themselves, so paseo's archive-on-finish is off
          assert field("job:update", ".target.config.archiveOnFinish") == "false"
          machine.succeed("test -x /etc/profiles/per-user/agent/bin/job-done")
          next_run = field("job:update", ".nextRunAt")
          machine.succeed("systemctl restart agent-schedules")
          assert names() == want, names()
          prompt = field("job:maintenance", '.prompt | split("\\n")[0]')
          assert "agent-maintenance" in prompt, prompt
          assert "tower-methods" in field("job:maintenance", ".prompt")
          for name in ("job:update", "job:maintenance"):
              assert "web-research-guide --stock" in field(name, ".prompt")
              assert "Limits in the installed `web-research` skill" in field(name, ".prompt")
          assert field("job:maintenance", ".target.config.cwd") == "/home/agent/work"
          assert field("job:maintenance", ".target.config.archiveOnFinish") == "false"
          assert field("job:update", ".nextRunAt") == next_run
          tz = field("job:update", ".cadence.timezone")
          assert tz == "America/Los_Angeles", tz

      with subtest("a switch leaves Paseo running and hands it the new config"):
          machine.wait_for_open_port(6767, timeout=120)
          pid = lambda: machine.succeed("systemctl show -P MainPID paseo").strip()
          before = pid()
          out = machine.succeed("/run/current-system/specialisation/update/bin/switch-to-configuration test 2>&1")
          assert "paseo-agent-config.service" in out, f"the switch didn't re-run the config step:\n{out}"
          machine.sleep(5)
          assert pid() == before, f"paseo was restarted: {before} -> {pid()}\n{out}"
          got = machine.succeed("jq -r '.agents.providers.claude.command[0]' /home/agent/.paseo/config.json").strip()
          assert got == "${pkgs.lib.getExe newClaude}", f"config.json has {got}"
          # the daemon took the new providers without a restart
          journal = machine.succeed("journalctl -b -u paseo-agent-config -o cat")
          assert '"agents.providers"' in journal, f"no reload of agents.providers:\n{journal}"
    '';
}
