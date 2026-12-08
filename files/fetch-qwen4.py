#!/usr/bin/env python3
"""Reconstruct the selected model from the pinned publisher files and hashes."""
import fcntl
import hashlib
import json
import sys
import urllib.request
from pathlib import Path


def verified(path, entry):
    if not path.is_file() or path.stat().st_size != entry["bytes"]:
        return False
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest() == entry["sha256"]


def main(destination):
    manifest = json.loads(Path(__file__).with_name("qwen4-model.json").read_text())
    destination.mkdir(parents=True, exist_ok=True)
    # Keep the verified file immutable to other instances until publication ends.
    with (destination / ".fetch.lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        destination.chmod(0o755)
        for entry in manifest["files"]:
            target = destination / entry["name"]
            if target.exists():
                if not verified(target, entry):
                    raise SystemExit(f"Existing file fails verification; left untouched: {target}")
                target.chmod(0o644)
                print(f"Verified {target}", flush=True)
                continue
            partial = target.with_suffix(target.suffix + ".part")
            offset = partial.stat().st_size if partial.exists() else 0
            if offset > entry["bytes"]:
                raise SystemExit(f"Oversized partial file; left untouched: {partial}")
            if offset < entry["bytes"]:
                url = (f"https://huggingface.co/{manifest['repository']}/resolve/"
                       f"{manifest['revision']}/{entry['path']}")
                request = urllib.request.Request(url, headers={"Range": f"bytes={offset}-"} if offset else {})
                with urllib.request.urlopen(request, timeout=120) as response:
                    if offset and (response.status != 206 or not response.headers.get("Content-Range", "").startswith(f"bytes {offset}-")):
                        raise SystemExit("Server did not honor resume offset; partial left untouched")
                    with partial.open("ab" if offset else "wb") as stream:
                        while data := response.read(8 * 1024 * 1024):
                            stream.write(data)
            if not verified(partial, entry):
                raise SystemExit(f"Download fails verification; partial retained: {partial}")
            partial.chmod(0o644)
            partial.rename(target)
            print(f"Verified {target}", flush=True)
        receipt = destination / "provenance.json"
        pending_receipt = destination / ".provenance.json.tmp"
        pending_receipt.write_text(json.dumps(manifest, indent=2) + "\n")
        pending_receipt.chmod(0o644)
        pending_receipt.replace(receipt)


if __name__ == "__main__":
    if len(sys.argv) != 2:
        raise SystemExit("Usage: python3 -I files/fetch-qwen4.py DESTINATION")
    main(Path(sys.argv[1]))
