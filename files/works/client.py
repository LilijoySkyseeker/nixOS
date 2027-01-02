"""The host CLI. Never send a path, launch arguments or host code to the keeper."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import socket
import subprocess
import sys

INHIBIT = Path("/nix/var/works.inhibit")


def emergency_stop():
    # No socket, keeper, KVM, Nix daemon or access to keeper-owned files.
    if os.geteuid():
        sys.exit("Use sudo works emergency-stop.")
    try:
        with INHIBIT.open("ab") as marker:
            os.fsync(marker.fileno())
        directory = os.open(INHIBIT.parent, os.O_DIRECTORY)
        try:
            os.fsync(directory)
        finally:
            os.close(directory)
    except OSError as exc:
        sys.exit(f"Could not save emergency stop ({exc}). Repair storage and repeat.")
    finally:
        subprocess.run(["systemctl", "stop", "works.target"], check=True)
    print("Works disabled until the owner removes /nix/var/works.inhibit.")


def call(request, admin=False):
    with socket.socket(socket.AF_UNIX) as sock:
        deadlines = {"status": 5, "freeze": 45, "resume": 45, "stop": 60}
        sock.settimeout(deadlines.get(request, 180))
        sock.connect("/run/works-admin.sock" if admin else "/run/works-submit.sock")
        sock.sendall((request + "\n").encode("ascii"))
        response = sock.makefile("rb").readline(4096)
    if not response:
        sys.exit("No receipt. Check 'works status' before retrying.")
    result = json.loads(response)
    if "error" in result:
        sys.exit(result["error"])
    return result


def publish(path, expected):
    status = call("status")
    if status["mode"] != "open":
        sys.exit("Publication is " + status["mode"])
    generation = status["generation"] if expected is None else expected
    if generation != status["generation"]:
        sys.exit("Stale selection. Check 'works status' and reconcile.")
    path = path.resolve(strict=True)
    if path.name != "works.img" or not path.is_file() or not 0 < path.stat().st_size <= 5 * 1024**3:
        sys.exit("Expected a raw disk named works.img (max 5 GiB).")
    with path.open("rb") as image:
        digest = hashlib.file_digest(image, "sha256").hexdigest()
    actual = subprocess.check_output(["nix-store", "--add-fixed", "sha256", str(path)])
    expected_path = subprocess.check_output(["nix-store", "--print-fixed-path", "sha256", digest, "works.img"])
    if actual != expected_path:
        sys.exit("Image changed during import. Rebuild and try again.")
    return call(f"publish {generation} {digest}")


def main():
    parser = argparse.ArgumentParser(prog="works", description="Manage the local Works service group.")
    commands = parser.add_subparsers(dest="action", required=True)
    commands.add_parser("status", help="show grant, releases, running VM and pending work")
    commands.add_parser("emergency-stop", help="owner only · disable the group even if the keeper is down")
    offer = commands.add_parser("publish", help="replace the whole group after a health check")
    offer.add_argument("image", type=Path, metavar="works.img")
    offer.add_argument("--expect", help="generation from 'works status' before starting the build")
    for action, help_text in {
        "freeze": "cancel publication, keep serving",
        "resume": "allow fresh publications",
        "rollback": "freeze and switch the whole group to the previous image",
        "stop": "freeze, disconnect clients and stop both VMs",
        "start": "restart the selected image, still frozen",
    }.items():
        commands.add_parser(action, help="owner only · " + help_text)
    args = parser.parse_args()
    if args.action == "emergency-stop":
        return emergency_stop()
    if INHIBIT.exists():
        sys.exit("Emergency stop in effect. See /nix/var/works.inhibit and the Works recovery instructions.")
    if args.action == "publish":
        if not os.geteuid():
            sys.exit("Publish from the ordinary account without sudo.")
        result = publish(args.image, args.expect)
    else:
        result = call(args.action, admin=args.action != "status" or os.geteuid() == 0)
    if sys.stdout.isatty():
        state = "running" if result["running"] else "idle"
        print(f"Works · publication {result['mode']} · VM {state}")
        if not result["durable"]:
            print("Unsaved owner override. Repair storage and repeat before restarting the keeper.")
        if result["cleanup"]:
            print("Cleanup pending · " + ", ".join(result["cleanup"]))
        for name in ("current", "previous", "pending", "generation"):
            if result[name]:
                print(f"{name:12} {result[name]}")
    else:
        print(json.dumps(result, indent=2))


if __name__ == "__main__":
    try:
        main()
    except PermissionError:
        sys.exit("Permission denied. Owner controls require sudo.")
    except (OSError, subprocess.SubprocessError) as exc:
        sys.exit(f"{exc}. Check 'works status' before retrying.")
