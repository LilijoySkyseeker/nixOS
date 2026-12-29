import shlex

start_all()
folder = "/tower/Projects/fleet-status"
state = "/nix/var/tower"
target = "zbackup/backup/homelab/zdata/tower-projects"


def desktop(cmd, vm=pc):
    return vm.succeed(f"su -s /bin/sh {owner} -c " + shlex.quote(f"set -e; cd {folder}; {cmd}"))


def agent(vm, name, cmd, blocked=False):
    check = (
        f"set -e; cd {folder}; test ! -w ..; test ! -r ..; test ! -w /tower; "
        "test ! -r /tower/.backup-canary/canary.txt; test ! -r ../.stignore; test ! -r ../other; "
        f"test ! -w {state}; test ! -r {state}/peer; "
        f"test ! -r {state}/sync/key.pem; test ! -w {state}/sync/api.sock; "
        "test ! -r /storage/neighbor; test ! -r /home/owner-private/marker; "
    )
    if blocked:
        check = f"test ! -x {state}; test ! -x {state}/files; test ! -x /tower; test ! -r {folder}/report.md; "
    job = f"cd ~/work; agent-task start {name} -- /bin/sh -ec " + shlex.quote(check + cmd)
    log = f"/home/agent/.local/state/agent-task/{name}/log"
    vm.succeed("su agent -s /bin/sh -c " + shlex.quote(job))
    vm.wait_until_succeeds(f"grep -q 'exited ' {log}", timeout=20)
    print(vm.succeed(f"cat {log}"))
    vm.succeed(f"grep -F 'exited 0 (success)' {log}")


def wait(vm, cmd):
    vm.wait_until_succeeds(f"cd {folder} && ({cmd})", timeout=65)


def failed_status(vm, reason):
    try:
        vm.wait_until_succeeds(
            f"! tower-project status >/run/pending && grep -F '{reason}' /run/pending",
            timeout=35,
        )
    finally:
        print(vm.succeed("cat /run/pending"))


def report(vm):
    print(vm.succeed("journalctl -b -u tower-storage -u tower-identity -u tower-sync --no-pager | tail -50"))


for vm in (archive, pc, torrent):
    vm.wait_for_unit("multi-user.target")
    vm.wait_for_unit("pools.service")
    vm.succeed("mkdir -p /storage /home/owner-private; touch /storage/neighbor /home/owner-private/marker")
# The desktop agent already has different access to the vault and storage.
torrent.succeed("chmod 700 /home/owner-private /storage")
torrent.wait_until_succeeds("test -f /home/agent/work/probe-ok", timeout=25)
archive.succeed("/run/current-system/specialisation/activate/bin/switch-to-configuration test 2>&1")
for vm in (archive, pc, torrent):
    report(vm)
    vm.wait_for_unit("tower-identity.service", timeout=25)
    vm.fail("systemctl is-active tower-sync")
    vm.fail(f"su nobody -s /bin/sh -c 'ls {folder}'")
    vm.fail("su agent -s /bin/sh -c 'tower-project id'")
    vm.succeed("test $(zfs get -Hp -o value quota $(findmnt -n -M /tower -o SOURCE)) = 1073741824")
    vm.succeed("test $(zfs get -H -o value sync $(findmnt -n -M /tower -o SOURCE)) = standard")
    vm.fail("tower-project pair invalid")
    vm.fail("tower-project pair $(tower-project id)")

first = archive.succeed("tower-project id").strip()
second = pc.succeed("tower-project id").strip()
third = torrent.succeed("tower-project id").strip()
assert first and second and third and len({first, second, third}) == 3
pc.succeed("touch /run/wrong-tag")
pc.fail(f"tower-project pair {first}")
pc.succeed("rm /run/wrong-tag")
archive.succeed("install -m 0640 -o tower-sync -g tower-sync /etc/hostname /tower/Projects/other")
agent(archive, "publish", "echo dated-report > report.md; echo start > note.md")
desktop(f"test ! -e report.md; test ! -r {state}/sync/config.xml")
# Start with just the desktop. Neither a missing laptop nor an unapproved
# name, tag or address may weaken the peer selection.
archive.fail(f"tower-project pair other {third}")
archive.fail(f"tower-project pair torrent {first}")
for problem in ("wrong-tag", "wrong-pin"):
    archive.succeed(f"touch /run/{problem}")
    archive.fail(f"tower-project pair torrent {third}")
    archive.succeed(f"rm /run/{problem}")
    torrent.succeed(f"touch /run/{problem}")
    torrent.fail(f"tower-project pair {first}")
    torrent.succeed(f"rm /run/{problem}")
archive.succeed(f"tower-project pair torrent {third}")
torrent.succeed(f"tower-project pair {first}")
wait(torrent, "grep -qx dated-report report.md")
archive.wait_until_succeeds("tower-project status torrent", timeout=40)
archive.fail("tower-project status thinkpad")
archive.fail(f"tower-project pair thinkpad {third}")
archive.fail(f"tower-project pair torrent {second}")
torrent.fail("ss -lnt |grep ':22000 '")
torrent.succeed("systemctl stop tower-sync")
agent(torrent, "pickup", f"grep -qx dated-report report.md; command -v nc; "
      f"if nc -w 2 -z {archive_ip} 22000; then exit 1; fi; echo ready > worker.md")
desktop("grep -qx dated-report report.md; echo owner >> worker.md", torrent)
archive.succeed(f"test ! -e {folder}/worker.md")
torrent.succeed("systemctl start tower-sync")
wait(archive, "grep -qx ready worker.md && grep -qx owner worker.md")
desktop("test ! -e worker.md")
torrent.succeed("tower-project deny-agent")
agent(torrent, "denied", "! tower-project status", blocked=True)
desktop("echo still-here > desk.md", torrent)
wait(archive, "grep -qx still-here desk.md")
torrent.succeed("tower-project allow-agent")
agent(torrent, "returned", "grep -qx still-here desk.md")
# Exercise the old single-row pairing before adding the desktop again.
archive.succeed("tower-project unpair torrent")
torrent.succeed("tower-project unpair")
archive.fail("systemctl is-active tower-sync")
print("PASS Torrent first, offline desktop and agent edits, pins, revocation and no laptop dependency")

archive.succeed(f"ip addr del {archive_ip}/10 dev tailscale0")
archive.succeed(f"tower-project pair {second}")
archive.wait_until_succeeds("journalctl -u tower-sync | grep -F 'Waiting for the paired'", timeout=20)
archive.succeed(f"ip addr add {archive_ip}/10 dev tailscale0")
pc.succeed(f"tower-project pair {first}")
pc.fail(f"tower-project pair {first}")
try:
    wait(pc, "grep -qx dated-report report.md && grep -qx start note.md")
finally:
    for vm in (archive, pc):
        report(vm)
for vm in (archive, pc):
    vm.wait_until_succeeds("tower-project status", timeout=25)
    print(vm.succeed("tower-project status"))
agent(pc, "status", "tower-project status | grep -F 'caught up'")
archive.succeed("echo homelab | tower-project edit tee from-owner.md")
archive.succeed("tower-project edit id -u | grep -v '^0$'")
wait(pc, "grep -qx homelab from-owner.md")
print("PASS explicit pairing, agent status and unprivileged owner editing")

archive.succeed(f"head -1 {state}/peer > /run/original-peer")
archive.succeed(f"tower-project pair torrent {third}")
archive.succeed(f"head -1 {state}/peer | cmp - /run/original-peer")
torrent.succeed(f"tower-project pair {first}")
for vm in (archive, torrent, pc):
    vm.wait_until_succeeds("tower-project status", timeout=95)
    print(vm.succeed("tower-project status"))
archive.succeed("tower-project status | jq -e '.peers | keys == [\"thinkpad\",\"torrent\"]'")
for vm in (torrent, pc):
    vm.succeed("tower-project status | jq -e '.peers | keys == [\"homelab\"]'")
archive.fail("tower-project unpair other")
torrent.fail("tower-project unpair thinkpad")
archive.fail("tower-project status other")
agent(archive, "target", "tower-project status torrent; ! tower-project status unknown")
desktop("echo forwarded > via-homelab.md", torrent)
wait(pc, "grep -qx forwarded via-homelab.md")
print("PASS previous ThinkPad pairing preserved and Torrent forwarded through Homelab")

# The archive fixture boots its base system, just as in the first switch.
peers = archive.succeed(f"cat {state}/peer")
torrent.succeed("rm /home/agent/work/probe-ok")
for vm in (torrent, archive):
    vm.shutdown()
    vm.start()
for vm in (torrent, archive):
    vm.wait_for_unit("multi-user.target")
    vm.wait_for_unit("pools.service")
archive.succeed("/run/current-system/specialisation/activate/bin/switch-to-configuration test 2>&1")
for vm in (torrent, archive):
    vm.wait_for_unit("tower-identity.service", timeout=35)
assert first == archive.succeed("tower-project id").strip()
assert third == torrent.succeed("tower-project id").strip()
assert peers == archive.succeed(f"cat {state}/peer")
torrent.wait_until_succeeds("test -f /home/agent/work/probe-ok", timeout=25)
archive.wait_until_succeeds("tower-project status", timeout=95)
agent(torrent, "rebooted", "echo survived > reboot.md")
wait(pc, "grep -qx survived reboot.md")
print("PASS archive and desktop reboot, both pairings, identities and desktop agent access")

# Only the listener on the archive's tailnet IP; no GUI TCP port, public
# discovery, relay or QUIC. A tailnet-capable service doesn't give agents a route.
for vm in (archive, pc, torrent):
    vm.succeed("iptables -C OUTPUT ! -o tailscale0 -m owner --uid-owner tower-sync -j REJECT")
    vm.fail("ss -lnut |grep -E ':(8384|21027) '")
    vm.fail(
        "journalctl -u tower-sync --no-pager | "
        "grep -E 'relays[.]syncthing[.]net|discovery(-[a-z0-9]+)?[.]syncthing[.]net'"
    )
    vm.succeed(f"test -S {state}/sync/api.sock")
archive.succeed(f"ss -lnt |grep -F '{archive_ip}:22000 '")
pc.fail("ss -lnt |grep ':22000 '")
agent(pc, "local", f"command -v nc; if nc -w 2 -z {archive_ip} 22000; then exit 1; fi; echo laptop >> note.md")
wait(archive, "grep -qx laptop note.md")
desktop("mkdir nested; echo portable > nested/edit; mv nested/edit nested/report.md")
wait(archive, "grep -qx portable nested/report.md")
agent(archive, "nested", "echo appended >> nested/report.md")
wait(pc, "grep -qx appended nested/report.md")
print("PASS ordinary agents and desktop can edit received files in either direction")
pc.succeed("tower-project deny-agent")
agent(pc, "blocked", "! tower-project status", blocked=True)
desktop("echo available > owner.md")
wait(archive, "grep -qx available owner.md")
pc.succeed("tower-project allow-agent")
agent(pc, "again", "grep -qx available owner.md")
print("PASS agent withdrawal while owner editing and sync continued")

# A local copy must work with no peer. Keep competing edits, including
# when a restart re-reads the pairing instead of asking for it again.
pc.succeed("test ! -e /tower/Projects/other")
pc.succeed("systemctl stop tower-sync.service")
failed_status(archive, "disconnected")
wait(torrent, "grep -qx available owner.md")
desktop("echo while-asleep > desk-only.md", torrent)
wait(archive, "grep -qx while-asleep desk-only.md")
archive.wait_until_succeeds("tower-project status torrent", timeout=30)
archive.fail("tower-project status thinkpad")
archive.fail("tower-project status")
archive.succeed("tower-project unpair thinkpad")
archive.wait_until_succeeds("tower-project status torrent", timeout=90)
archive.fail("tower-project status thinkpad")
archive.succeed(f"tower-project pair thinkpad {second}")
archive.wait_until_succeeds("tower-project status torrent", timeout=90)
archive.fail("tower-project status thinkpad")
print("PASS delivery to Torrent with sleeping, removed and re-added ThinkPad")
# A lost API and clients closing early must not leave failed units for
# the fleet health checker or disable future queries.
pc.succeed(
    f"cd {state}/sync && rm -f api.sock && "
    """python3 -c 'import socket; socket.socket(socket.AF_UNIX).bind("api.sock")'"""
)
failed_status(pc, "unknown")
burst = """import socket
for _ in range(240):
    with socket.socket(socket.AF_UNIX) as sock:
        sock.connect("/nix/var/tower/status.sock")
"""
agent(pc, "queries", "python3 -c " + shlex.quote(burst))
pc.wait_until_succeeds(
    "! systemctl list-units --all --no-legend 'tower-status@*' | grep tower-status@", timeout=25
)
pc.succeed("systemctl is-active tower-status.socket")
failed_status(pc, "unknown")
pc.fail("systemctl --failed --no-legend | grep tower-status@")
pc.succeed(f"rm {state}/sync/api.sock")
pc.succeed("systemctl start tower-sync")
pc.wait_until_succeeds("tower-project status", timeout=45)
pc.succeed("systemctl stop tower-sync")
print("PASS stale API and aborted clients left status and failed-unit alerts usable")
desktop("grep -qx dated-report report.md; echo owner > note.md; echo returning > field.md")
agent(archive, "remote", "echo other > note.md; echo elsewhere > remote.md")
wait(pc, "test ! -e remote.md")
pc.shutdown()
pc.start()
pc.wait_for_unit("multi-user.target")
pc.wait_for_unit("tower-identity.service", timeout=35)
assert second == pc.succeed("tower-project id").strip()
# More than one replica may preserve a conflict. Require both contents
# on all three machines, independent of the number of conflict copies.
for vm in (archive, pc, torrent):
    wait(
        vm,
        "grep -qx returning field.md && grep -qx elsewhere remote.md && "
        "grep -qxE 'owner|other' note.sync-conflict-*.md && grep -qx owner note*.md && grep -qx other note*.md",
    )
agent(archive, "resume", "grep -qx returning field.md")
wait(pc, "grep -qx while-asleep desk-only.md")
# A pin change on one row must not disable or remove the other.
archive.succeed(f"sed -i 's/ [0-9.]* torrent$/ 100.64.1.22 torrent/' {state}/peer")
archive.succeed("systemctl restart tower-sync")
archive.wait_until_succeeds("tower-project status thinkpad", timeout=90)
failed_status(archive, "address changed")
archive.fail("tower-project status torrent")
failed_status(torrent, "disconnected")
desktop("echo working > pin.md")
wait(archive, "grep -qx working pin.md")
archive.succeed("systemctl stop tower-sync")
archive.succeed("tower-project unpair torrent")
archive.fail("systemctl is-active tower-sync")
assert archive.succeed(f"cat {state}/peer") == peers.splitlines(keepends=True)[0]
archive.succeed("systemctl start tower-sync")
archive.wait_until_succeeds("tower-project status thinkpad", timeout=90)
print("PASS stale pin isolated, withdrawal by name preserved the pause and original pairing")
archive.fail("tower-project status torrent")
failed_status(torrent, "disconnected")
desktop("echo unpaired > unpaired.md", torrent)
desktop("echo stays > stays.md")
wait(archive, "grep -qx stays stays.md")
wait(torrent, "test ! -e stays.md")
wait(archive, "test ! -e unpaired.md")
torrent.succeed("tower-project unpair")
print("PASS removal of Torrent left the laptop working and desktop files intact")
print("PASS laptop reboot, both offline edits, conflict and fresh agent pickup")

# An application can save a private inode into the folder. Report the error
# without automatically making that file accessible to anyone else.
desktop("echo restricted > private.tmp; chmod 600 private.tmp; mv private.tmp unsent.md")
failed_status(pc, "unsent.md")
agent(pc, "failed", "if tower-project status; then exit 1; fi")
archive.succeed(f"test ! -e {folder}/unsent.md")
desktop("test $(stat -c %a unsent.md) = 600; chmod 660 unsent.md; echo fixed >> unsent.md")
wait(archive, "grep -qx fixed unsent.md")
print("PASS a private save was visible as unsent and delivered after user correction")

# A large fixture stands in for a self-contained walkthrough. Back up the
# exact bytes independently, then delete from a peer and recover both ways.
desktop("head -c 66991786 /dev/urandom > walkthrough.html")
digest = desktop("sha256sum walkthrough.html").split()[0]
wait(archive, f"sha256sum walkthrough.html | grep -q ^{digest}")
archive.wait_for_unit("zrepl.service")
latest = "zfs list -H -t snapshot -s creation -o name -d 1 zdata/tower-projects | grep @zrepl_ | tail -1"
previous = archive.succeed(latest).strip()
archive.wait_until_succeeds(f'next=$({latest}); test -n "$next" && test "$next" != "{previous}"', timeout=40)
snap = archive.succeed(latest).strip()
archive.succeed("zrepl signal wakeup local-pull")
backup = target + "@" + snap.split("@")[1]
archive.wait_until_succeeds(f"zfs list -Ht snapshot {backup}", timeout=85)
archive.succeed("systemctl start backup-restore-test-zbackup")


# Run the operator's real recovery path, replacing only the SSH transport.
def drill(kind, options):
    archive.succeed(f"""
        set -eu
        ssh() {{
            while [[ $1 == -o ]]; do shift 2; done
            [[ $1 == root@homelab ]] || return 1
            shift
            bash -c "$*"
        }}
        export -f ssh
        bash /etc/restore-drill {kind} --src {target} --snap {snap.split("@")[1]} {options}
    """)


def recover(dest):
    archive.succeed(f"install -d -m 0700 {dest}")
    drill("file", f"--glob '*/Projects/fleet-status/walkthrough.html' --dest {dest}")
    archive.succeed(f"sha256sum {dest}/Projects/fleet-status/walkthrough.html | grep -q ^{digest}")


recover("/rescue/first")

# Use the actual weekly staging command with a local Restic repository.
# A newer child must not displace its parent's snapshot or leak into it.
archive.succeed("""
    set -eu
    for ds in zroot/local/state zdata/storage/storage; do
        zfs create -p -o mountpoint=/staging/$ds "$ds"
        echo "$ds" > "/staging/$ds/sentinel"
        zfs snapshot "$ds"@parent
    done
    sleep 1
    zfs create -o mountpoint=/sibling zdata/storage/storage/unrelated
    echo excluded > /sibling/sentinel
    zfs snapshot zdata/storage/storage/unrelated@newer
    export RUNTIME_DIRECTORY=/tmp/weekly
    export RESTIC_REPOSITORY=/var/lib/backup-restore-test/fixture-repo RESTIC_PASSWORD=fixture
    mkdir "$RUNTIME_DIRECTORY"
    bash -e /etc/prepare-test
    grep -qx zdata/storage/storage /tmp/weekly/zdata/storage/storage@parent/sentinel
    grep -qx zroot/local/state /tmp/weekly/zroot/local/state@parent/sentinel
    test $(find /tmp/weekly -name sentinel | wc -l) = 2
    restic init
    restic backup --quiet /tmp/weekly
    systemctl start backup-restore-test-restic
    test -f /var/lib/backup-restore-test/restic-last-success
""", timeout=100)
desktop("rm walkthrough.html")
wait(archive, "test ! -e walkthrough.html")
archive.succeed("""
    export RESTIC_REPOSITORY=/var/lib/backup-restore-test/fixture-repo RESTIC_PASSWORD=fixture
    restic restore latest --verify --target /tmp/restored
""", timeout=100)
restored = "/tmp/restored/tmp/weekly/zdata/tower-projects@*/Projects/fleet-status/walkthrough.html"
archive.succeed(f"sha256sum {restored} | grep -q ^{digest}")
recover("/rescue/recovery")
agent(archive, "norescue", "test ! -r /rescue/recovery/Projects/fleet-status/walkthrough.html")
archive.succeed(
    "cat /rescue/recovery/Projects/fleet-status/walkthrough.html | "
    "tower-project edit sh -c 'set -C; cat > recovered.html'"
)
wait(pc, f"sha256sum recovered.html | grep -q ^{digest}")
print("PASS canary, parent selection, propagated delete, independent ZFS and Restic recovery")

# A rapid replacement changes the index even when systemd never
# observes the device disappear. No manual restart on either peer.
for vm, ip, note in ((pc, pc_ip, "away"), (archive, archive_ip, "home")):
    vm.succeed("ip link del tailscale0")
    vm.succeed("ip link add link eth1 name tailscale0 type vlan id 78 && ip link set tailscale0 up")
    desktop(f"echo {note} > {note}.md")
    vm.succeed(f"ip addr add {ip}/10 dev tailscale0")
    archive.wait_until_succeeds(f"grep -qx {note} {folder}/{note}.md", timeout=140)
print("PASS automatic reconnection after both interfaces and addresses returned")

# Exercise the actual on-disk allowance without sending filler to the PC
# or pinning it in snapshots. Restarting must not truncate the canary.
archive.succeed("systemctl stop zrepl && sha256sum /tower/.backup-canary/canary.txt >/run/canary")
pc.succeed("tower-project unpair")
agent(archive, "fill", "if dd if=/dev/urandom of=fill bs=1M count=800 conv=fsync status=none; then exit 1; fi")
failed_status(archive, "low space")
archive.succeed("tower-project deny-agent")
agent(archive, "fullblock", "! tower-project status", blocked=True)
archive.succeed("tower-project unpair")
archive.succeed("systemctl restart tower-storage tower-status.socket")
failed_status(archive, "low space")
archive.succeed("sha256sum -c /run/canary && tower-project edit rm -f fill")
archive.succeed("tower-project allow-agent")
print("PASS status, revocation and backup canary at quota")


pc.succeed("systemctl start tower-sync.service")
pc.fail("systemctl is-active tower-sync")
pc.succeed(f"test ! -e {state}/peer")
desktop("test -s recovered.html; echo unsent > offline.md")
archive.succeed(f"test ! -e {folder}/offline.md")
print("PASS unpair stopped transfers without deleting local work")

# A missing source must never produce an empty replacement or disclose the
# underlying directory. Restoring the original must retain the operator ACL.
pc.succeed("tower-project deny-agent")
pc.succeed("systemctl stop tower-identity tower-storage; zfs unmount zroot/tower-projects")
pc.succeed(f"systemd-tmpfiles --create --prefix={state}")
pc.succeed("zfs rename zroot/tower-projects zroot/held")
pc.fail("systemctl start tower-storage")
pc.fail("zfs list zroot/tower-projects")
pc.fail(f"test -d {folder}")
pc.succeed("zfs rename zroot/held zroot/tower-projects")
pc.succeed("systemctl start tower-identity")
assert second == pc.succeed("tower-project id").strip()
desktop("grep -qx unsent offline.md")
agent(pc, "stillblocked", "id", blocked=True)
pc.succeed("tower-project allow-agent")
agent(pc, "reopened", "grep -qx unsent offline.md")
print("PASS loss, remount, data, identity and revocation persistence")

# Retire all three indexes and identities before introducing an older
# Homelab volume. Both PCs have edits missing from the backup.
drill("dataset", "--to zdata/recovered")
for vm in (archive, pc, torrent):
    vm.succeed("systemctl stop tower-identity tower-status.socket tower-storage")
    vm.succeed(f"""
        set -eu
        cd {state}
        install -d -m 0700 retired
        mv -T sync retired/sync
        systemd-tmpfiles --create --prefix={state}/sync
    """)
archive.succeed("""
    set -eu
    umount /tmp/weekly/zdata/tower-projects@*
    zfs unmount zdata/tower-projects
    zfs rename zdata/tower-projects zdata/held
    zfs set readonly=off canmount=noauto mountpoint=/nix/var/tower/files org.tower:pilot=1 \
        quota=1G refquota=768M acltype=posixacl xattr=sa snapdir=disabled \
        sync=standard exec=off devices=off setuid=off zdata/recovered
    zfs rename zdata/recovered zdata/tower-projects
""")
for vm in (archive, pc, torrent):
    vm.succeed("systemctl start tower-identity tower-status.socket")
    vm.fail("systemctl is-active tower-sync")
new_first = archive.succeed("tower-project id").strip()
new_second = pc.succeed("tower-project id").strip()
new_third = torrent.succeed("tower-project id").strip()
assert new_first != first and new_second != second and new_third != third
archive.succeed(f"tower-project edit sha256sum walkthrough.html | grep -q ^{digest}")
archive.succeed(f"tower-project pair {new_second}")
pc.succeed(f"tower-project pair {new_first}")
wait(archive, "grep -qx unsent offline.md")
wait(pc, f"sha256sum walkthrough.html | grep -q ^{digest}")
archive.succeed(f"tower-project pair torrent {new_third}")
torrent.succeed(f"tower-project pair {new_first}")
wait(archive, "grep -qx unpaired unpaired.md")
wait(pc, "grep -qx unpaired unpaired.md")
wait(torrent, "grep -qx unsent offline.md")
print("PASS separate whole-volume recovery and clean re-pair preserved newer offline work")
