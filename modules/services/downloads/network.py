"""Privileged side of Homelab downloads. Never run profile hooks or resolve endpoints."""

import base64
import configparser
import grp
import ipaddress
import os
import pwd
import subprocess
import sys
from pathlib import Path

NS = "downloads"
IFACE = "dl-mullvad"


def profile(data):
    config = configparser.ConfigParser(interpolation=None)
    config.read_string(data)
    local, peer = config["Interface"], config["Peer"]
    address = next(ipaddress.IPv4Interface(x.strip()) for x in local["Address"].split(",") if ":" not in x)
    host, port = peer["Endpoint"].rsplit(":", 1)
    endpoint = f"{ipaddress.IPv4Address(host)}:{int(port)}"
    if not 0 < int(port) <= 65535 or address.network.prefixlen != 32:
        raise ValueError
    for key in (local["PrivateKey"], peer["PublicKey"]):
        if len(base64.b64decode(key, validate=True)) != 32:
            raise ValueError
    return address, endpoint, peer["PublicKey"], local["PrivateKey"]


def run(*args, data=None):
    subprocess.run(args, input=data, text=True, check=True)


def prepare():
    # The share's parent is writable over SMB/NFS. Drop all privileges
    # before touching it, and never take over an existing user directory.
    root = Path("/storage-bulk/Downloads")
    uid = pwd.getpwnam("downloads").pw_uid
    os.setgroups([])
    os.setgid(grp.getgrnam("multimedia").gr_gid)
    os.setuid(uid)
    root.mkdir(mode=0o700, exist_ok=True)
    fd = os.open(root, os.O_NOFOLLOW | os.O_DIRECTORY)
    try:
        if os.fstat(fd).st_uid != uid:
            sys.exit("Existing /storage-bulk/Downloads needs owner inspection. Move it aside first.")
        os.fchmod(fd, 0o750)
    finally:
        os.close(fd)


def start(address, endpoint, public, private):
    run("ip", "netns", "add", NS)
    # WireGuard's UDP socket stays in its birth namespace. The worker gets
    # only this interface. No veth or default route back to the host.
    run("ip", "link", "add", IFACE, "type", "wireguard")
    try:
        run("ip", "link", "set", IFACE, "netns", NS)
    except Exception:
        run("ip", "link", "del", IFACE)
        raise
    ns = ["ip", "netns", "exec", NS]
    run(
        *ns,
        "nft",
        "-f",
        "-",
        data=f"""
table inet downloads {{
  chain output {{
    type filter hook output priority 0; policy drop;
    oifname "{IFACE}" ip daddr 10.64.0.1 meta l4proto {{ udp, tcp }} th dport 53 accept
    ip daddr {{ 0.0.0.0/8, 10.0.0.0/8, 100.64.0.0/10, 127.0.0.0/8,
               169.254.0.0/16, 172.16.0.0/12, 192.168.0.0/16, 224.0.0.0/3 }} counter reject
    oifname "{IFACE}" meta nfproto ipv4 accept
  }}
}}""",
    )
    run(
        *ns,
        "wg",
        "set",
        IFACE,
        "private-key",
        "/dev/stdin",
        "peer",
        public,
        "endpoint",
        endpoint,
        "allowed-ips",
        "0.0.0.0/0",
        "persistent-keepalive",
        "25",
        data=private + "\n",
    )
    run("ip", "-n", NS, "address", "add", str(address), "dev", IFACE)
    run("ip", "-n", NS, "link", "set", IFACE, "mtu", "1280", "up")
    run("ip", "-n", NS, "route", "add", "default", "dev", IFACE)
    prepare()


if __name__ == "__main__":
    try:
        settings = profile(sys.stdin.read())
    except Exception:
        # Config parser errors can contain whole lines, including the key.
        sys.exit("Expected a Mullvad WireGuard profile with IPv4 address and numeric IPv4 endpoint")
    if sys.argv[1:] == ["up"]:
        start(*settings)
