from datetime import timedelta
import hashlib
import json
import shlex


def as_user(user, cmd):
    return "su -s /bin/sh " + user + " -c " + shlex.quote(cmd)


def agent(cmd):
    return as_user("agent", cmd)


def status():
    return json.loads(machine.succeed("works status", timeout=timedelta(seconds=10)))


def image(name):
    return "/tmp/" + name + "/works.img"


def digest(name):
    return hashlib.sha256(name.encode()).hexdigest()


def publish(name):
    return agent("works publish " + image(name))


def roots(*names):
    root = "/nix/var/works/"
    pins = machine.succeed(f"ls {root}*.pin").splitlines()
    assert set(pins) == {root + digest(n) + ".pin" for n in names}, pins
    for pin in pins:
        machine.succeed(f'nix-store --query --roots "$(readlink {pin})" | grep -F {pin}')


def occupy_proxy():
    machine.succeed(agent("(printf hold; sleep 30) | socat - UNIX-CONNECT:/run/works.sock")
                    + " >/tmp/reader 2>&1 </dev/null &")
    machine.wait_until_succeeds("grep held /tmp/reader", timeout=timedelta(seconds=5))
    machine.fail(get)


def boot(mode):
    machine.start()
    machine.wait_for_unit("multi-user.target")
    machine.wait_for_unit("works.service")
    machine.wait_until_succeeds("timeout 4 works status", timeout=timedelta(seconds=30))
    assert status()["mode"] == mode


get = "curl -fsS --max-time 3 --unix-socket /run/works.sock http://localhost/"
switch = "/run/current-system/specialisation/update/bin/switch-to-configuration test 2>&1"
boot("open")
with subtest("empty grant, fixed host rights and isolated owner controls"):
    assert not status()["current"]
    machine.fail(get)
    machine.succeed(agent("works status"))
    machine.fail(as_user("nobody", "works status"))
    machine.fail(agent("works stop"))
    machine.fail(agent("works emergency-stop"))
    machine.fail(agent("ls /nix/var/works"))
    for socket in ["admin", "a", "b", "drain"]:
        machine.fail(agent(f"echo stop | socat - UNIX-CONNECT:/run/works-{socket}.sock"))
    for line in ["stop", "publish /tmp/test", "publish " + status()["generation"] + " " + "0" * 64]:
        response = machine.succeed(agent(f"echo {line} | socat - UNIX-CONNECT:/run/works-submit.sock"))
        assert "error" in json.loads(response)
    assert status()["mode"] == "open"
    for name in ["one", "two", "three", "broken", "partial", "slow"]:
        machine.succeed(f"mkdir /tmp/{name} && printf %s {name} > {image(name)}")

with subtest("ordinary author publishes once and exits"):
    before = status()["generation"]
    machine.succeed(publish("one"), timeout=timedelta(seconds=40))
    assert machine.succeed(agent(get)) == "one"
    assert machine.succeed(as_user("lilijoy", get)) == "one"
    machine.fail(as_user("nobody", get))
    machine.fail("works publish " + image("two"))
    machine.fail(agent(f"works publish --expect \"\" {image('two')}"))
    machine.fail(agent(f"works publish --expect {before} {image('two')}"))
    assert status()["current"] == digest("one")
    roots("one")


with subtest("an unexpected guest exit restarts the selection independently"):
    occupy_proxy()
    machine.succeed("pgrep -u works-a; pkill -KILL -u works-a")
    machine.wait_until_succeeds(get, timeout=timedelta(seconds=15))
    assert machine.succeed(get) == "one"
    assert status()["current"] == digest("one")


def slow_trial():
    machine.succeed("rm -f /tmp/slow-result; (if " + publish("slow")
                    + "; then echo success; else echo failed; fi >/tmp/slow-result) >/tmp/trial 2>&1 </dev/null &")
    machine.wait_until_succeeds("test -S /run/works-a/http && test -S /run/works-b/http", timeout=timedelta(seconds=20))
    assert status()["pending"] == digest("slow")


def cancelled():
    machine.wait_until_succeeds("test -s /tmp/slow-result", timeout=timedelta(seconds=15))
    machine.succeed("grep -x failed /tmp/slow-result")
    assert status()["pending"] is None


with subtest("freeze during a trial, reopen, refuse stale and concurrent submissions"):
    token = status()["generation"]
    slow_trial()
    assert machine.succeed(get) == "one"
    machine.fail(publish("two"), timeout=timedelta(seconds=10))
    machine.succeed("works freeze && works resume", timeout=timedelta(seconds=10))
    cancelled()
    line = f"publish {token} {digest('slow')}"
    response = machine.succeed(agent(f"echo {line} | socat - UNIX-CONNECT:/run/works-submit.sock"))
    assert "error" in json.loads(response)
    roots("one")
    assert machine.succeed(get) == "one"

with subtest("failed boot and failed check through the reader restore the old route"):
    for bad in ["broken", "partial"]:
        machine.fail(publish(bad), timeout=timedelta(seconds=25))
        assert machine.succeed(get) == "one"
        roots("one")
    machine.succeed(publish("two"), timeout=timedelta(seconds=20))
    machine.succeed(publish("two"), timeout=timedelta(seconds=10))
    assert machine.succeed(get) == "two"
    roots("one", "two")

with subtest("an interrupted trial cannot replace the selected image or keep its pin"):
    slow_trial()
    roots("one", "two", "slow")
    machine.succeed("systemctl restart works.service")
    machine.wait_until_succeeds(get, timeout=timedelta(seconds=25))
    cancelled()
    assert machine.succeed(get) == "two"
    roots("one", "two")

with subtest("a failed state write after readiness does not commit the trial"):
    # Inject a write failure at the keeper's atomic save step.
    machine.succeed("mkdir /nix/var/works/next")
    machine.fail(publish("three"), timeout=timedelta(seconds=20))
    machine.succeed("rmdir /nix/var/works/next")
    assert machine.succeed(get) == "two"
    roots("one", "two")

with subtest("cleanup failures leave the committed digest visible and are retried"):
    machine.succeed("mkdir /nix/var/works/obsolete.pin")
    old = machine.succeed("basename $(dirname $(readlink /run/works/current))").strip()
    machine.succeed(f"pkill -STOP -u {old}")
    result = json.loads(machine.succeed(publish("three"), timeout=timedelta(seconds=25)))
    assert result["current"] == digest("three") and result["previous"] == digest("two")
    assert set(result["cleanup"]) == {"VM exit", "pin removal"}, result
    assert machine.succeed(get) == "three"
    machine.succeed(f"rmdir /nix/var/works/obsolete.pin; pkill -CONT -u {old}")
    machine.wait_until_succeeds("works status | jq -e '.cleanup == []'", timeout=timedelta(seconds=10))
    roots("two", "three")

with subtest("owner override survives switch"):
    machine.succeed("works freeze")
    before = status()
    assert before["mode"] == "frozen" and before["current"] == digest("three")
    machine.succeed(switch, timeout=timedelta(seconds=90))
    machine.wait_until_succeeds(get, timeout=timedelta(seconds=30))
    assert status()["mode"] == "frozen" and status()["generation"] != before["generation"]
    machine.fail(publish("one"), timeout=timedelta(seconds=10))
    assert machine.succeed(get) == "three"

with subtest("fresh boot without sources, rollback while frozen and all proxy slots busy"):
    machine.shutdown()
    boot("frozen")
    machine.wait_until_succeeds(get, timeout=timedelta(seconds=25))
    assert machine.succeed(get) == "three"
    roots("two", "three")
    occupy_proxy()
    # Disconnect before receiving the receipt. The host must evict the
    # old reader even when the owner CLI is no longer there.
    machine.succeed("echo rollback | socat -u - UNIX-CONNECT:/run/works-admin.sock")
    machine.wait_until_succeeds(get, timeout=timedelta(seconds=8))
    assert machine.succeed(get) == "two"
    assert status()["mode"] == "frozen"

with subtest("rollback preempts a stalled automatic restoration"):
    machine.succeed("touch /run/stall-two; systemctl restart works.service")
    machine.wait_until_succeeds("test -S /run/works-a/http", timeout=timedelta(seconds=10))
    assert status()["pending"] == digest("two")
    machine.succeed("works rollback", timeout=timedelta(seconds=12))
    assert machine.succeed(get) == "three"
    machine.succeed("rm /run/stall-two; works rollback", timeout=timedelta(seconds=12))
    assert machine.succeed(get) == "two"

with subtest("stop during a trial takes down both guests and survives reboot"):
    machine.succeed("works resume; mkdir -p /tmp/slow; printf slow >/tmp/slow/works.img")
    slow_trial()
    machine.succeed("works stop", timeout=timedelta(seconds=12))
    cancelled()
    machine.wait_until_fails("pgrep -u works-a,works-b", timeout=timedelta(seconds=8))
    machine.fail(get)
    machine.fail("works resume")
    machine.shutdown()
    boot("stopped")
    machine.fail("pgrep -u works-a,works-b")
    machine.fail(get)
    machine.succeed("works start", timeout=timedelta(seconds=20))
    assert machine.succeed(get) == "two"
    assert status()["mode"] == "frozen"
    machine.succeed("works resume")
    assert status()["mode"] == "open"

with subtest("stop waits for an already retiring guest"):
    machine.succeed("mkdir -p /tmp/linger /tmp/two; printf linger >/tmp/linger/works.img; printf two >/tmp/two/works.img")
    machine.succeed(publish("linger"), timeout=timedelta(seconds=25))
    machine.succeed(publish("two") + " >/tmp/retirement 2>&1 </dev/null &")
    machine.wait_until_succeeds("test -f /run/works-?/retiring", timeout=timedelta(seconds=12))
    machine.succeed("works stop", timeout=timedelta(seconds=10))
    machine.fail("pgrep -u works-a,works-b")
    machine.succeed("works start && works resume", timeout=timedelta(seconds=20))

with subtest("emergency stop bypasses a failed keeper and survives reboot"):
    machine.succeed("systemctl stop works.service; chmod 666 /run/works-submit.sock")
    machine.fail("systemctl start works.service", timeout=timedelta(seconds=20))
    machine.succeed("works emergency-stop", timeout=timedelta(seconds=20))
    machine.fail(agent("unlink /nix/var/works.inhibit"), timeout=timedelta(seconds=5))
    machine.shutdown()
    machine.start()
    machine.wait_for_unit("multi-user.target")
    machine.fail("systemctl is-active works.service")
    machine.fail("pgrep -u works-a,works-b")
    machine.fail(get)
    machine.fail("test -S /run/works-submit.sock")
    machine.succeed("rm /nix/var/works.inhibit; systemctl start works.target")
    machine.wait_until_succeeds(get, timeout=timedelta(seconds=25))
    assert machine.succeed(get) == "two"
    machine.succeed("systemctl stop works.target", timeout=timedelta(seconds=15))


with subtest("loss of the entire selection directory cannot renew a grant"):
    machine.succeed("mount -t tmpfs -o size=1M,mode=0700,uid=$(id -u works-keeper) tmpfs /nix/var/works")
    machine.fail("systemctl start works.service", timeout=timedelta(seconds=20))
    machine.fail("test -f /nix/var/works/selection.json")
    machine.succeed("systemctl stop works.target")

with subtest("invalid listener permissions fail closed before a first grant"):
    machine.succeed("rm /var/lib/works/initialized; systemctl reset-failed works")
    machine.succeed("systemctl start works-submit.socket; chmod 666 /run/works-submit.sock")
    machine.fail("systemctl start works.service", timeout=timedelta(seconds=20))
    machine.fail("test -f /nix/var/works/selection.json")
    machine.succeed("chmod 660 /run/works-submit.sock; systemctl reset-failed works; systemctl start works.target")
    machine.wait_for_unit("works.service", timeout=timedelta(seconds=35))
    assert status()["mode"] == "open"

with subtest("a full disk cannot prevent an immediate stop or fake a saved override"):
    machine.succeed("mkdir -p /tmp/one; printf one >/tmp/one/works.img")
    machine.succeed(publish("one"), timeout=timedelta(seconds=25))
    machine.fail("dd if=/dev/zero of=/nix/var/works/full bs=4096 count=260 status=none")
    machine.fail("works stop", timeout=timedelta(seconds=12))
    machine.wait_until_fails("pgrep -u works-a,works-b", timeout=timedelta(seconds=8))
    machine.fail(get)
    assert status()["mode"] == "stopped" and not status()["durable"]
    machine.succeed("rm /nix/var/works/full; works stop")
    assert status()["durable"]

with subtest("missing selection on an initialized machine never means open"):
    machine.succeed("systemctl stop works.service; rm /nix/var/works/selection.json")
    machine.fail("systemctl start works.service", timeout=timedelta(seconds=20))
    machine.fail("test -e /nix/var/works/selection.json")
    machine.succeed("systemctl stop works.target")
