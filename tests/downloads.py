start_all()
home.wait_for_unit("multi-user.target")
home.wait_for_unit("test-pool.service")
peer.wait_for_unit("multi-user.target")
home.fail("test -S /run/downloads-web.sock")
home.succeed("mountpoint /storage-bulk")
home.wait_for_unit("sshd.service")
home.succeed("umask 077; wg genkey > /run/home.key")
peer.succeed("umask 077; wg genkey > /run/peer.key")
home_pub = home.succeed("wg pubkey < /run/home.key").strip()
peer_pub = peer.succeed("wg pubkey < /run/peer.key").strip()
peer.succeed(
    "ip link add relay type wireguard",
    f"wg set relay private-key /run/peer.key listen-port 51820 peer {home_pub} allowed-ips 10.64.0.2/32",
    "ip address add 10.64.0.1/24 dev relay",
    "ip address add 198.51.100.1/32 dev relay",
    "ip link set relay up",
)
peer.succeed(
    "openssl req -x509 -newkey ed25519 -nodes -days 1 -subj /CN=files.test "
    "-addext subjectAltName=DNS:files.test -keyout /run/test.key -out /run/test.crt"
)
certificate = peer.succeed("base64 -w0 /run/test.crt")
home.succeed(f"echo {certificate} | base64 -d > /root/test-ca.crt")
home.succeed(
    f"""cat > /run/profile <<EOF
[Interface]
PrivateKey = $(cat /run/home.key)
Address = 10.64.0.2/32, fc00::2/128
DNS = 10.64.0.1
PostUp = touch /bad
[Peer]
PublicKey = {peer_pub}
Endpoint = 192.168.1.2:51820
AllowedIPs = 0.0.0.0/0, ::/0
EOF""",
)


def install(profile, password):
    home.succeed(
        f"""set -eo pipefail
        umask 077
        recipient=$(ssh-to-age < /etc/ssh/ssh_host_ed25519_key.pub)
        digest=$(printf %s {password} | sha256sum | cut -d' ' -f1)
        jq -n --rawfile wg {profile} --arg hash "$digest" '{{homelab_downloads_wireguard:$wg,homelab_downloads_password_sha256:$hash}}' |
          sops encrypt --age "$recipient" --filename-override downloads.yaml --input-type json --output-type yaml > /root/downloads.yaml
        systemctl restart sops-install-secrets""",
    )


with subtest("invalid SOPS profile fails closed"):
    install("/dev/null", "test-only")
    home.fail("systemctl start downloads-net")
    home.succeed("test ! -e /run/netns/downloads", "test ! -S /run/downloads-web.sock")
install("/run/profile", "test-only")
home.succeed("systemctl start downloads")
home.fail(
    "runuser -u agent -- test -r /run/secrets/homelab_downloads_password_sha256",
    "runuser -u downloads -- test -r /run/secrets/homelab_downloads_wireguard",
)
home.wait_for_unit("downloads.service", timeout=30)
home.succeed("test $(zfs get -Hp -o value userquota@1923 zdata/storage/storage-bulk) = 1099511627776")
home.succeed("test ! -e /bad", "ip netns exec downloads ping -c1 -W3 198.51.100.1")
peer.succeed("systemctl start origin")
peer.wait_for_open_port(8080, addr="198.51.100.1", timeout=20)
home.wait_until_succeeds("runuser -u agent -- downloads list", timeout=15)
web = """curl --max-time 10 -sf --unix-socket /run/downloads-web.sock -u downloads:test-only"""
agent = "runuser -u agent -- downloads"
home.fail("runuser -u agent -- curl --unix-socket /run/downloads-web.sock http://localhost/api")
home.fail("curl -sf --unix-socket /run/downloads-web.sock http://localhost/api")
home.succeed(f"{web} http://localhost/api | jq -e '.jobs == []'")
with subtest("rotating the web password reloads credentials without touching WireGuard"):
    net = "systemctl show downloads-net -p InvocationID --value"
    original = home.succeed(net)
    install("/run/profile", "test-rotated")
    old = web
    web = web.replace("test-only", "test-rotated")
    home.wait_until_succeeds(f"{web} http://localhost/api", timeout=20)
    home.fail(f"{old} http://localhost/api")
    assert home.succeed(net) == original
with subtest("rotating the profile recreates the tunnel and worker"):
    home.succeed("sed -i 's/51820/51821/' /run/profile")
    peer.succeed("wg set relay listen-port 51821")
    install("/run/profile", "test-rotated")
    home.wait_until_succeeds(
        "ip netns exec downloads wg show dl-mullvad endpoints | grep ':51821$'", timeout=20
    )
    home.wait_until_succeeds(f"{web} http://localhost/api", timeout=20)
    assert home.succeed(net) != original
job = home.succeed(f"echo https://files.test:8443/a.bin | {agent} add | jq -r .id").strip()
home.wait_until_succeeds(f"{agent} status {job} | jq -e '.state == \"ready\"'", timeout=25)
digest = peer.succeed("cat /tmp/digest")
home.succeed(
    f"{agent} get {job} | sha256sum | grep {digest}",
    f"runuser -u reader -- sha256sum /storage-bulk/Downloads/*/a.bin | grep {digest}",
)
home.fail("runuser -u agent -- ls /storage-bulk/Downloads")
with subtest("read identical bytes over the existing NFS and Android SMB share layout"):
    home.wait_for_unit("samba-smbd.service")
    home.wait_for_unit("nfs-server.service")
    home.succeed("printf 'test-only\\ntest-only\\n' | smbpasswd -sa android-smb")
    peer.succeed(
        "mkdir -p /mnt", "timeout 15 mount -t nfs4 -o nosuid,nodev,noexec,soft 192.168.1.1:/storage-bulk /mnt"
    )
    peer.succeed(
        f"runuser -u reader -- sh -c 'sha256sum /mnt/Downloads/*/a.bin' | grep {digest}", "umount /mnt"
    )
    peer.succeed(
        f"""timeout 15 smbclient //192.168.1.1/storage-bulk -U android-smb%test-only -c 'get "Downloads/a.bin [{job}]/a.bin" /tmp/android'""",
        f"sha256sum /tmp/android | grep {digest}",
    )

with subtest("ZFS quota stops writes but leaves queue controls usable"):
    home.succeed(
        "zpool sync zdata", "zfs set userquota@1923=1K zdata/storage/storage-bulk", "zpool sync zdata"
    )
    print(home.succeed("zfs get -p userquota@1923,userused@1923,compression zdata/storage/storage-bulk"))
    home.succeed("test $(zfs get -Hp -o value userused@1923 zdata/storage/storage-bulk) -gt 1024")
    blocked = home.succeed(f"echo http://files.test:8080/over-quota | {agent} add | jq -r .id").strip()
    home.wait_until_succeeds(
        f"""{agent} status {blocked} | jq -e '.state == "failed" or .state == "ready"'""", timeout=15
    )
    print(home.succeed(f"{agent} status {blocked}"))
    home.succeed(
        f"""{agent} status {blocked} | jq -e '.state == "failed" and (.message | contains("quota"))'"""
    )
    home.succeed("zfs set userquota@1923=1T zdata/storage/storage-bulk", f"{agent} resume {blocked}")
    home.wait_until_succeeds(f"""{agent} status {blocked} | jq -e '.state == "ready"'""", timeout=15)

sample = peer.succeed("base64 -w0 /tmp/sample.torrent")
home.succeed(f"echo {sample} | base64 -d > /tmp/sample.torrent")
item = home.succeed(f"{agent} torrent < /tmp/sample.torrent | jq -r .id").strip()
home.wait_until_succeeds(f"{agent} status {item} | jq -e '.state == \"seeding\"'", timeout=45)

with subtest("pause and resume over a real reboot, including a seed"):
    slow = home.succeed(f"echo http://files.test:8080/slow | {agent} add | jq -r .id").strip()
    home.wait_until_succeeds(f"{agent} status {slow} | jq -e '.done > 0'", timeout=10)
    home.succeed(f"{agent} pause {slow}", "test ! -e /storage-bulk/Downloads/slow*")
    home.succeed("systemd-tmpfiles --create --prefix=/storage-bulk")
    home.fail(
        "runuser -u reader -- ls /storage-bulk/Downloads/.homelab-parts",
        "runuser -u reader -- ls /nix/var/downloads",
        "runuser -u agent -- ls /nix/var/downloads",
    )
    home.succeed(f"runuser -u reader -- sha256sum /storage-bulk/Downloads/*/a.bin | grep {digest}")
    home.succeed(f"{agent} resume {slow}")
    home.wait_until_succeeds(f"{agent} status {slow} | jq -e '.state == \"downloading\"'", timeout=10)
    peer.succeed("rm -f /tmp/resumed")
    home.succeed("nft list table inet probe | grep 'counter packets 0 bytes 0'")
    home.shutdown()
    home.start()
    home.wait_for_unit("downloads.service", timeout=60)
    home.wait_until_succeeds(f"{agent} status {slow} | jq -e '.state == \"ready\"'", timeout=40)
    home.succeed("runuser -u reader -- test -r /storage-bulk/Downloads/slow*/slow")
    home.fail("runuser -u reader -- ls /storage-bulk/Downloads/.homelab-parts")
    peer.succeed("test $(cat /tmp/resumed) -gt 0")
    home.wait_until_succeeds(f"{agent} status {item} | jq -e '.state == \"seeding\"'", timeout=25)

flaky = home.succeed(f"echo http://files.test:8080/flaky | {agent} add | jq -r .id").strip()
with subtest("a new client gets real bytes from the restarted seed"):
    home.succeed("ip netns exec downloads curl --max-time 10 -sf http://198.51.100.1:8080/leech")
    # Announce to the peer which has just joined the swarm.
    home.succeed(f"{agent} stop {item}", f"{agent} seed {item}")
    peer.wait_until_succeeds(f"sha256sum /tmp/fetch0/sample.bin | grep {digest}", timeout=50)
    home.wait_until_succeeds(f"{agent} status {item} | jq -e '.uploaded > 0'", timeout=20)
    home.succeed(f"{agent} stop {item}", f"{agent} get {item} | sha256sum | grep {digest}")

with subtest("a direct download survives seven interrupted connections"):
    home.wait_until_succeeds(f"{agent} status {flaky} | jq -e '.state == \"ready\"'", timeout=35)
    home.succeed(f"{agent} get {flaky} | sha256sum | grep {digest}")

with subtest("moving the file never restarts a download"):
    home.succeed(f"{agent} seed {item}")
    home.wait_until_succeeds(f"{agent} status {item} | jq -e '.state == \"seeding\"'", timeout=20)
    home.succeed("runuser -u reader -- sh -c 'cd /storage-bulk/Downloads/sample* && mv sample.bin moved.bin'")
    home.wait_until_succeeds(f"{agent} status {item} | jq -e '.state == \"failed\"'", timeout=15)
    home.fail(f"{agent} get {item}")
    home.succeed("test ! -e /storage-bulk/Downloads/sample*/sample.bin")

with subtest("owner-only jobs, share, revoke, a signed URL and a missed acknowledgement"):
    web_post = web + " -H 'X-Downloads: 1' -H 'Content-Type: application/json' http://localhost/api"
    home.fail(f"""{web} --json '{{"action":"add","source":"http://files.test/"}}' http://localhost/api""")
    request = (
        web_post
        + """ -d '{"action":"add","key":"phone1","source":"http://files.test:8080/a.bin?sig=private-string"}'"""
    )
    phone = home.succeed(f"{request} | jq -r .id").strip()
    assert len(phone) == 12
    assert home.succeed(f"{request} | jq -r .id").strip() == phone
    home.wait_until_succeeds(f"{web} http://localhost/api/{phone} | jq -e '.state == \"ready\"'", timeout=15)
    home.fail(f"{agent} status {phone}", f"{agent} get {phone}", f"{agent} list | grep -F {phone}")
    home.succeed(f"""{web_post} -d '{{"action":"share","id":"{phone}"}}'""")
    home.succeed(f"{agent} get {phone} --offset 512 | wc -c | grep -w 1048064")
    home.fail(
        f"{agent} forget {phone}",
        f"{agent} list | grep -F private-string",
        "journalctl -u downloads.service | grep -F private-string",
    )
    home.succeed(f"""{web_post} -d '{{"action":"unshare","id":"{phone}"}}'""")
    home.fail(f"{agent} get {phone}")
    home.succeed(f"{agent} get {job} | sha256sum | grep {digest}")
    # A bulk user can organize files. A result path must never turn into
    # access to a different job, even if it has the same name and size.
    home.succeed(
        f"""runuser -u reader -- sh -c 'cd "/storage-bulk/Downloads/a.bin [{job}]" &&
        mv a.bin aside && ln -s "../a.bin [{phone}]/a.bin" a.bin'"""
    )
    home.fail(f"{agent} get {job}")
    home.succeed(
        f"""runuser -u reader -- sh -c 'cd "/storage-bulk/Downloads/a.bin [{job}]" &&
        rm a.bin && mv aside a.bin'""",
        f"{agent} get {job} | sha256sum | grep {digest}",
    )

with subtest("oversize, bad hash, invalid certificate and private redirect all fail closed"):
    wrong = home.succeed(f"echo https://198.51.100.1:8443/wrong | {agent} add | jq -r .id").strip()
    home.wait_until_succeeds(f"{agent} status {wrong} | jq -e '.message | startswith(\"TLS\")'", timeout=10)
    home.succeed(f"{agent} cancel {wrong}")
    for path, option in [("huge", ""), ("bad", "--sha256 " + "0" * 64)]:
        bad = home.succeed(f"echo http://files.test:8080/{path} | {agent} add {option} | jq -r .id").strip()
        home.wait_until_succeeds(f"{agent} status {bad} | jq -e '.state == \"failed\"'", timeout=15)
        home.fail(f"{agent} get {bad}")
        home.succeed(f"{agent} cancel {bad}")
    home.succeed(f"echo http://files.test:8080/redirect | {agent} add")
    home.wait_until_succeeds(
        "ip netns exec downloads nft list ruleset | grep -E 'counter packets [1-9]'", timeout=12
    )

with subtest("v2 magnet metadata, then selected files only"):
    import shlex

    magnet = shlex.quote(peer.succeed("cat /tmp/magnet"))
    selected = home.succeed(f"echo {magnet} | {agent} add --pick | jq -r .id").strip()
    home.wait_until_succeeds(f"{agent} status {selected} | jq -e '.state == \"choose\"'", timeout=30)
    home.fail(f"{agent} select {selected} 99")
    home.succeed(f"{agent} select {selected} 2")
    home.wait_until_succeeds(f"{agent} status {selected} | jq -e '.state == \"seeding\"'", timeout=35)
    home.fail(f"{agent} get {selected} 1")
    home.succeed(f"{agent} get {selected} 2 | sha256sum | grep {digest}")

with subtest("an owner can queue the same torrent without revealing it to the agent"):
    bundle = peer.succeed("base64 -w0 /tmp/bundle.torrent")
    duplicate = home.succeed(
        f"""{web_post} -d '{{"action":"add","torrent":"{bundle}"}}' | jq -r .id"""
    ).strip()
    home.wait_until_succeeds(
        f"{web} http://localhost/api/{duplicate} | jq -e '.state == \"seeding\"'", timeout=45
    )
    home.fail(f"{agent} status {duplicate}")
    home.succeed(f"""{web_post} -d '{{"action":"stop","id":"{duplicate}"}}'""")

with subtest("a failed queue write at publication leaves a recoverable result"):
    final = home.succeed(f"echo http://files.test:8080/finishing | {agent} add | jq -r .id").strip()
    home.wait_until_succeeds(f"{agent} status {final} | jq -e '.done > 0'", timeout=10)
    home.succeed(f"mkdir /nix/var/downloads/{final}.json.new")
    home.wait_until_succeeds(
        f'{agent} status {final} | jq -e \'.state == "failed" and (has("published") | not)\'', timeout=25
    )
    home.fail(f"{agent} forget {final}")
    home.succeed(f"rmdir /nix/var/downloads/{final}.json.new", f"{agent} resume {final}")
    home.wait_until_succeeds(f"{agent} status {final} | jq -e '.state == \"ready\"'", timeout=5)
    home.succeed(f"test ! -e /storage-bulk/Downloads/.homelab-parts/{final}")

with subtest("no host fallback, even when a direct route works and WireGuard disappears"):
    home.succeed("ip route add 198.51.100.1 via 192.168.1.2", "ping -c1 -W2 198.51.100.1")
    home.succeed("nft list table inet probe | grep 'counter packets 0 bytes 0'")
    peer.succeed("ip link set relay down")
    stalled = home.succeed(f"echo http://198.51.100.1:8080/offline | {agent} add | jq -r .id").strip()
    home.succeed(
        "sleep 3",
        f"{agent} status {stalled} | jq -e '.done == 0'",
        f"{web} http://localhost/api | jq -e '.jobs | length > 0'",
    )
    home.succeed(
        "ip -n downloads link del dl-mullvad",
        f"echo http://leak.test:8080/name | {agent} add",
        "sleep 4",
        "nft list table inet probe | grep 'counter packets 0 bytes 0'",
    )
    home.fail(
        "ip netns exec downloads curl --max-time 3 -sf http://198.51.100.1:8080/test",
        "ip -n downloads -6 route get 2001:db8::1",
    )
    peer.succeed("ip link set relay up", "ip route get 10.64.0.2 | grep 'dev relay'")
    home.succeed("systemctl restart downloads-net.service downloads.service")
    home.wait_until_succeeds(f"{agent} status {stalled} | jq -e '.state == \"ready\"'", timeout=25)
    home.wait_until_succeeds(f"{agent} status {selected} | jq -e '.state == \"seeding\"'", timeout=30)
    home.succeed("nft list table inet probe | grep 'counter packets 0 bytes 0'")
