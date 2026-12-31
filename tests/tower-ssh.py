import json
import shlex

start_all()
fleet = {"torrent": torrent, "homelab": homelab, "thinkpad": thinkpad}
identities = {}


def agent(command):
    return "su agent -s /bin/sh -c " + shlex.quote(
        "export PATH=/etc/profiles/per-user/agent/bin:/run/current-system/sw/bin; cd ~/work && " + command
    )


def network(vm, name):
    vm.succeed(f"ip link add link eth1 name tailscale0 type vlan id 79; ip addr add {ips[name]}/10 dev tailscale0; ip link set tailscale0 up")


def diagnostics():
    for machine in fleet.values():
        print(machine.succeed(
            "systemctl --failed; journalctl -b -u 'tower-ssh*' --no-pager | tail -40"
        ))


for name, vm in fleet.items():
    vm.wait_for_unit("multi-user.target")
    vm.wait_for_unit("agent-task-broker.socket")
    network(vm, name)
    # Query authorization only. No user manager should be started.
    policy = "pkcheck --action-id org.freedesktop.login1.set-self-linger --process $$"
    vm.succeed("su nobody -s /bin/sh -c " + shlex.quote(policy))
    assert vm.execute(agent(policy))[0] == 1
    vm.succeed("mount -t tmpfs tmpfs /nix/var/tower-ssh; chmod 711 /nix/var/tower-ssh")
    vm.succeed("sshd -T -C user=agent,host=x,addr=127.0.0.1 | grep -Fxi 'denyusers agent'")
    vm.fail("systemctl is-active tower-ssh-in.socket")
    vm.fail("tower-ssh-admin on")
    vm.fail(agent("tower-ssh-admin id"))
    vm.fail(agent("tower-ssh vps hostname"))
    vm.fail(agent("tower-ssh-admin on"))
    identities[name] = vm.succeed("tower-ssh-admin id").strip()
    assert identities[name].split()[0] == name
    assert vm.succeed("tower-ssh-admin id").strip() == identities[name]
    vm.fail("tower-ssh-admin pair " + identities[name])

try:
    torrent.succeed("touch /run/wrong-tag")
    torrent.fail("tower-ssh-admin pair " + identities["homelab"])
    torrent.succeed("rm /run/wrong-tag")
    torrent.fail("tower-ssh-admin pair homelab " + identities["torrent"].split(" ", 1)[1])
    rc, msg = torrent.execute("tower-ssh-admin pair homelab invalid test 2>&1")
    assert rc == 2 and "distinct public keys" in msg
    torrent.fail("tower-ssh-admin on")
    for name, vm in fleet.items():
        for peer, identity in identities.items():
            if peer == name:
                continue
            assert vm.execute(agent("tower-ssh " + peer + " hostname"))[0] == 255
            vm.succeed("tower-ssh-admin pair " + identity)
            vm.fail("tower-ssh-admin pair " + identity)
        vm.succeed("tower-ssh-admin on")
        vm.wait_for_unit("tower-ssh-in.socket")
    for name, vm in fleet.items():
        for peer in fleet:
            if name != peer:
                output = vm.succeed(agent(f"tower-ssh {peer} hostname"), timeout=20)
                assert output.strip() == peer, repr(output)
                print(f"Verified {name} to {peer}")

    with subtest("resume listening when the interface returns"):
        homelab.succeed("ip link delete tailscale0")
        homelab.wait_until_fails("systemctl is-active tower-ssh-in.socket", timeout=10)
        network(homelab, "homelab")
        homelab.wait_for_unit("tower-ssh-in.socket", timeout=15)
        torrent.succeed(agent("tower-ssh homelab hostname"))

    with subtest("a command through Homelab survives a routine configuration switch"):
        wait = "touch ready; until test -f resume; do sleep 1; done; hostname"
        command = "tower-ssh homelab tower-ssh thinkpad sh -ec " + shlex.quote(wait)
        torrent.succeed(agent(command) + " </dev/null >/tmp/switch.out 2>/tmp/switch.err &")
        thinkpad.wait_until_succeeds("test -f /home/agent/work/ready", timeout=15)
        print(homelab.succeed("/run/current-system/specialisation/update/bin/switch-to-configuration test 2>&1"))
        thinkpad.succeed("touch /home/agent/work/resume")
        torrent.wait_until_succeeds("grep -Fx thinkpad /tmp/switch.out", timeout=12)
        torrent.succeed(agent("tower-ssh homelab hostname"))

    with subtest("both directions authenticate only the enrolled peer"):
        # Substitute a different public key in a test fixture, change
        # nothing in the other direction, then restore the correct pin.
        for node, other, victim, kind in [
            (torrent, "homelab", "thinkpad", "known"),
            (homelab, "torrent", "thinkpad", "authorized"),
        ]:
            directory = "/nix/var/tower-ssh/"
            file = f"{directory}{other}/{kind}"
            original = identities[other].split()[2 if kind == "known" else 1]
            different = identities[victim].split()[2 if kind == "known" else 1]
            node.succeed(f"sed -i 's|{original}|{different}|' {file}")
            torrent.fail(agent("tower-ssh homelab touch bad-peer"))
            homelab.fail("test -e /home/agent/work/bad-peer")
            node.succeed(f"sed -i 's|{different}|{original}|' {file}")
        torrent.succeed(agent("tower-ssh homelab hostname"))
        # A client ignoring the convenience wrapper still cannot log in
        # as root, open a forwarded connection, or change trusted keys.
        raw = ("ssh -F /dev/null -T -o BatchMode=yes -o ConnectTimeout=5 "
               "-i /nix/var/tower-ssh/keys/client -o StrictHostKeyChecking=yes "
               "-o UserKnownHostsFile=/nix/var/tower-ssh/homelab/known "
               "-o 'ProxyCommand=socat STDIO UNIX-CONNECT:/run/tower-ssh-to-homelab.sock' ")
        torrent.fail(agent(raw + "root@homelab id"))
        torrent.fail(agent(raw + "-W 127.0.0.1:22 agent@homelab"))
        homelab.fail(agent("test -w /nix/var/tower-ssh/torrent/authorized"))
        torrent.fail(agent("test -w /nix/var/tower-ssh/keys/client"))

    # The real client must work from an agent service, including in the
    # secondary sandbox, without granting its UID an IP route.
    for source, destination in [(torrent, "homelab"), (homelab, "thinkpad"), (thinkpad, "torrent")]:
        checks = r"""
            test "$(id -un)" = agent
            test "$PWD" = /home/agent/work
            grep -Eq '^NoNewPrivs:[[:space:]]+1$' /proc/self/status
            grep -q /agent.slice/ /proc/self/cgroup
            test ! -r /home/owner/marker
            test ! -w /etc
            test ! -w /nix/var/tower-ssh
            test ! -r /nix/var/tower-ssh/keys/host
            test ! -e /run/tailscale/tailscaled.sock
            test ! -w /tower/Projects
            test -w /tower/Projects/fleet-status
            test "$ENABLE_CLAUDEAI_MCP_SERVERS" = false
            command -v agent-task tower-ssh agent-vm
            if test "$(hostname)" != torrent; then
                test ! -e /dev/kvm
                if id -nG | grep -w kvm; then exit 1; fi
            fi
            hostname
        """
        remote = "tower-ssh " + destination + " bash -eu -c " + shlex.quote(checks)
        source.succeed(agent("agent-task start reach -- " + remote))
        job_log = "/home/agent/.local/state/agent-task/reach/log"
        source.wait_until_succeeds("grep -q 'exited ' " + job_log, timeout=22)
        print(source.succeed("cat " + job_log))
        source.succeed(f"grep -Fx {destination} {job_log} && grep -F 'exited 0 (success)' {job_log}")
        source.fail(agent(f"nc -zw 2 {ips[destination]} 922"))

    # Arguments, stdin and program exit status must survive the hop.
    assert torrent.execute(agent("tower-ssh homelab false"))[0] == 1
    text = "two words ' $HOME; *"
    assert torrent.succeed(agent("tower-ssh homelab printf %s " + shlex.quote(text))) == text
    assert torrent.succeed(agent("printf sample | tower-ssh thinkpad cat")) == "sample"
    rc, msg = torrent.execute(agent("tower-ssh homelab sh -c 'echo problem >&2; exit 17'") + " 2>&1")
    assert rc == 17 and 'problem' in msg, (rc, msg)
    torrent.fail("su nobody -s /bin/sh -c 'socat STDIO UNIX-CONNECT:/run/tower-ssh-to-homelab.sock </dev/null'")
    torrent.succeed("touch /run/wrong-tag")
    torrent.fail(agent("tower-ssh homelab hostname"))
    torrent.succeed("rm /run/wrong-tag")
    # A temporary command can hand off work to the destination's broker.
    torrent.succeed(agent("tower-ssh homelab agent-task start handoff -- hostname"))
    job_log = "/home/agent/.local/state/agent-task/handoff/log"
    homelab.wait_until_succeeds(f"grep 'exited 0' {job_log}", timeout=15)
    output = thinkpad.succeed(agent("tower-ssh homelab agent-task log handoff"))
    assert "homelab" in output.splitlines() and "exited 0" in output

    with subtest("stop new and existing SSH connections without stopping local work"):
        # Lose the acknowledgment after the destination accepted a job.
        # It should be identifiable from another session without resubmission.
        script = ("tower-ssh homelab sh -ec 'agent-task start independent -- sleep 120 >/dev/null; "
                  "echo $$ > work-pid; exec sleep 250'")
        torrent.succeed(agent(script) + " </dev/null >/tmp/ssh.out 2>&1 &")
        homelab.wait_until_succeeds("test -s /home/agent/work/work-pid", timeout=10)
        homelab.succeed("tower-ssh-admin off")
        homelab.wait_until_fails("kill -0 $(cat /home/agent/work/work-pid)", timeout=10)
        torrent.fail(agent("tower-ssh homelab hostname"))
        homelab.fail(agent("tower-ssh torrent hostname"))
        homelab.succeed("systemctl is-active agent-task@independent.service")
        # Simulate new socket activation while the access marker is absent.
        homelab.succeed("systemctl start tower-ssh-in.socket tower-ssh-to-torrent.socket")
        homelab.fail("systemctl is-active tower-ssh-in.socket tower-ssh-to-torrent.socket")
        homelab.succeed("tower-ssh-admin on")
        torrent.succeed(agent("tower-ssh homelab hostname"))
        recovered = thinkpad.succeed(agent("tower-ssh homelab agent-task log independent"))
        assert recovered.count("started: sleep 120") == 1, recovered
        thinkpad.succeed(agent("tower-ssh homelab agent-task stop independent"))
        # Now revoke the calling end of a live connection.
        script = "tower-ssh homelab sh -c 'echo $$ > work-pid; exec sleep 250'"
        homelab.succeed("rm /home/agent/work/work-pid")
        torrent.succeed(agent(script) + " </dev/null >/tmp/ssh.out 2>&1 &")
        homelab.wait_until_succeeds("test -s /home/agent/work/work-pid", timeout=12)
        torrent.succeed("tower-ssh-admin off")
        homelab.wait_until_fails("kill -0 $(cat /home/agent/work/work-pid)", timeout=12)
        torrent.succeed("tower-ssh-admin on")
        homelab.succeed(agent("tower-ssh torrent hostname"))

    # Check that a remote command can actually talk to its local Paseo
    # daemon with authentication enabled, without signing into a provider.
    homelab.succeed("printf 'test-pass\\ntest-pass\\n' | agent-paseo-password")
    homelab.wait_for_open_port(6767, timeout=80)
    response = torrent.succeed(agent(
        "tower-ssh homelab paseo run --no-notify --provider mock --title vm-commission "
        "--wait-timeout 30s --json -- 'hold a running shell tool call for 250ms'"
    ), timeout=45)
    receipt = json.loads(response)
    assert receipt["status"] == "completed" and receipt["provider"] == "mock", receipt
    remote_id = shlex.quote(receipt["agentId"])
    log_cmd = f"tower-ssh homelab paseo logs {remote_id} --filter text --tail 6 --json"
    replies = json.loads(torrent.succeed(agent(log_cmd)))["items"]
    messages = [event["text"] for event in replies if event["type"] == "assistant_message"]
    print("Returned from Homelab:", str(messages)[:300])
    assert messages and "Held command completed." in messages[-1], replies
    torrent.succeed(agent(f"tower-ssh homelab paseo archive {remote_id} --json"))
    homelab.succeed("tower-ssh-admin unpair torrent && tower-ssh-admin on")
    torrent.fail(agent("tower-ssh homelab hostname"))
    homelab.fail(agent("tower-ssh torrent hostname"))
    thinkpad.succeed(agent("tower-ssh homelab hostname"))

    with subtest("the owner's on and off choices survive a reboot"):
        # Only this disposable VM retains its generated fixture across
        # boots. Production key generation remains restricted to local Nix.
        thinkpad.succeed("mkdir /run/under && mount --bind /nix/var /run/under && "
                         "cp -a /nix/var/tower-ssh/. /run/under/tower-ssh/ && umount /run/under")
        for enabled in (True, False):
            if not enabled:
                thinkpad.succeed("tower-ssh-admin off")
            thinkpad.shutdown()
            thinkpad.start()
            thinkpad.wait_for_unit("multi-user.target")
            network(thinkpad, "thinkpad")
            thinkpad.succeed("test -s /nix/var/tower-ssh/keys/host")
            if enabled:
                thinkpad.wait_for_unit("tower-ssh-in.socket", timeout=15)
                torrent.succeed(agent("tower-ssh thinkpad hostname"))
                thinkpad.succeed(agent("tower-ssh torrent hostname"))
            else:
                thinkpad.fail("systemctl is-active tower-ssh-in.socket tower-ssh-to-torrent.socket")
                torrent.fail(agent("tower-ssh thinkpad hostname"))
                thinkpad.fail(agent("tower-ssh torrent hostname"))
except Exception:
    diagnostics()
    raise
