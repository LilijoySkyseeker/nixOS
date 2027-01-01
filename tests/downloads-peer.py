"""Disposable HTTP origin, tracker and torrent peers. No external network needed."""

import hashlib
import socket
import ssl
import struct
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

import libtorrent as lt

ip = "198.51.100.1"
data = bytes(range(256)) * 4096
root = Path("/tmp/seed")
root.mkdir(exist_ok=True)
payload = root / "sample.bin"
payload.write_bytes(data)
fs = lt.file_storage()
fs.add_file(payload.name, len(data))
t = lt.create_torrent(fs, 16384, flags=lt.create_torrent.v1_only)
t.add_tracker(f"http://{ip}:8080/announce")
t.set_priv(True)
lt.set_piece_hashes(t, str(root))
torrent = lt.bencode(t.generate())
Path("/tmp/sample.torrent").write_bytes(torrent)
Path("/tmp/digest").write_text(hashlib.sha256(data).hexdigest())


multi = root / "bundle"
multi.mkdir(exist_ok=True)
(multi / "one.bin").write_bytes(data)
(multi / "two.bin").write_bytes(data)
multiple = lt.file_storage()
for f in ("one.bin", "two.bin"):
    multiple.add_file(f"bundle/{f}", len(data))
group = lt.create_torrent(multiple, 16384, flags=lt.create_torrent.v2_only)
group.add_tracker(f"http://{ip}:8080/multi")
lt.set_piece_hashes(group, str(root))
bundle = lt.bencode(group.generate())
Path("/tmp/magnet").write_text(lt.make_magnet_uri(lt.torrent_info(bundle)))
Path("/tmp/bundle.torrent").write_bytes(bundle)


def session(port, folder, meta=torrent):
    bt = lt.session(
        {
            "listen_interfaces": f"{ip}:{port}",
            "enable_dht": False,
            "enable_natpmp": False,
            "enable_upnp": False,
            "enable_lsd": False,
            "allow_multiple_connections_per_ip": True,
        }
    )
    info = lt.load_torrent_buffer(meta)
    info.save_path = folder
    info.flags |= lt.torrent_flags.override_trackers
    info.trackers = []
    handle = bt.add_torrent(info)
    return bt, handle


seed, source = session(33001, str(root))
multi_peer, multi_handle = session(33003, str(root), bundle)
leechers = []


class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        assert self.client_address[0] == "10.64.0.2", self.client_address
        if self.path.startswith("/announce"):
            ports = [33002] if leechers else [33001]
            peers = b"".join(socket.inet_aton(ip) + struct.pack(">H", p) for p in ports)
            body = lt.bencode({b"interval": 5, b"peers": peers})
        elif self.path.startswith("/multi"):
            body = lt.bencode({b"interval": 5, b"peers": socket.inet_aton(ip) + struct.pack(">H", 33003)})
        elif self.path == "/huge":
            self.send_response(200)
            self.send_header("Content-Length", str(2**48))
            self.end_headers()
            return
        elif self.path == "/leech":
            i = len(leechers)
            leechers.append(session(33002 + i, f"/tmp/fetch{i}"))
            body = b"ok"
        elif self.path == "/redirect":
            self.send_response(302)
            self.send_header("Location", "http://192.168.1.2:8080/private")
            self.end_headers()
            return
        elif self.path in ("/slow", "/finishing"):
            body = data * 8
        else:
            body = data
        length = len(body)
        if "Range" in self.headers:
            offset = int(self.headers["Range"].split("=")[1].rstrip("-"))
            Path("/tmp/resumed").write_text(str(offset))
            self.send_response(206)
            self.send_header("Content-Range", f"bytes {offset}-{length - 1}/{length}")
            body = body[offset:]
        else:
            self.send_response(200)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("ETag", '"1"')
        self.end_headers()
        if self.path == "/flaky" and len(body) > 2 * 65536:
            self.wfile.write(body[: 2 * 65536])
            self.wfile.flush()
            time.sleep(0.1)
            return
        for i in range(0, len(body), 65536):
            try:
                self.wfile.write(body[i : i + 65536])
            except ConnectionError:
                return
            if self.path in ("/slow", "/finishing"):
                time.sleep(0.08)


tls = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
tls.load_cert_chain("/run/test.crt", "/run/test.key")
secure = ThreadingHTTPServer((ip, 8443), Handler)
secure.socket = tls.wrap_socket(secure.socket, server_side=True)
threading.Thread(target=secure.serve_forever, daemon=True).start()
ThreadingHTTPServer((ip, 8080), Handler).serve_forever()
