"""Ordinary agent client. Input links and torrent bytes stay out of argv."""

import argparse
import base64
import http.client
import json
import re
import socket
import sys


class Local(http.client.HTTPConnection):
    def connect(self):
        self.sock = socket.socket(socket.AF_UNIX)
        self.sock.settimeout(60)
        self.sock.connect("/run/downloads-agent.sock")


def main():
    parser = argparse.ArgumentParser(prog="downloads")
    commands = parser.add_subparsers(dest="op", required=True)
    commands.add_parser("list")
    for op in ("add", "torrent"):
        sub = commands.add_parser(
            op, help="read a URL or magnet" if op == "add" else "read .torrent bytes from stdin"
        )
        sub.add_argument(
            "--pick", action="store_true", help="wait for file selection for a multi-file torrent"
        )
        sub.add_argument("--key", default="", help="unique submission ID for safe retries")
        if op == "add":
            sub.add_argument("--sha256", default="")
    for op in ("status", "get", "pause", "resume", "cancel", "restart", "seed", "stop", "select", "forget"):
        sub = commands.add_parser(op)
        sub.add_argument("id")
        if op == "select":
            sub.add_argument("files", help="all or comma-separated file numbers")
        elif op == "get":
            sub.add_argument("number", type=int, nargs="?", default=1)
            sub.add_argument("--offset", type=int, default=0)
    args = parser.parse_args()
    body = vars(args)
    op = body.pop("op")
    if "id" in body and not re.fullmatch("[0-9a-f]{12}", args.id):
        parser.error("invalid ID")
    connection = Local("localhost")
    if op == "list":
        connection.request("GET", "/api")
    elif op == "status":
        connection.request("GET", f"/api/{args.id}")
    elif op == "get":
        if sys.stdout.isatty():
            parser.error("redirect the file to a local path")
        connection.request("GET", f"/api/{args.id}/{args.number}?offset={args.offset}")
    else:
        if op in ("add", "torrent"):
            if op == "add":
                body["source"] = sys.stdin.read(16385)
            else:
                body["torrent"] = base64.b64encode(sys.stdin.buffer.read(4194305)).decode()
            op = "add"
        if op == "select" and args.files != "all":
            body["files"] = [int(i) for i in args.files.split(",")]
        connection.request(
            "POST",
            "/api",
            json.dumps(dict(action=op, **body)),
            {"Content-Type": "application/json", "X-Downloads": "1"},
        )
    with connection.getresponse() as response:
        if response.status != 200:
            sys.exit(response.read(2048).decode(errors="replace"))
        if op != "get":
            print(json.dumps(json.load(response), indent=2))
            return
        left = int(response.getheader("Content-Length"))
        while left:
            chunk = response.read(min(1024 * 1024, left))
            if not chunk:
                sys.exit("Short file transfer. Resume from the local byte count.")
            sys.stdout.buffer.write(chunk)
            left -= len(chunk)


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, http.client.HTTPException) as exc:
        sys.exit(f"downloads: {exc}")
