#!/usr/bin/env python3
"""Reconstruct the selected model from the pinned publisher files and hashes."""
import argparse
import fcntl
import hashlib
import json
import urllib.request
from pathlib import Path


def verified(path, entry):
    if not path.is_file() or path.stat().st_size != entry["bytes"]:
        return False
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest() == entry["sha256"]


def identity(manifest):
    return (manifest["repository"], sorted(
        (entry["name"], entry["bytes"], entry["sha256"]) for entry in manifest["files"]
    ))


def main(destination, manifest_path=None):
    manifest_path = manifest_path or Path(__file__).with_name("qwen4-model.json")
    manifest = json.loads(manifest_path.read_text())
    destination.mkdir(parents=True, exist_ok=True)
    # Keep the verified file immutable to other instances until publication ends.
    with (destination / ".fetch.lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        receipt = destination / "provenance.json"
        if receipt.exists():
            try:
                previous = json.loads(receipt.read_text())
                matches = identity(previous) == identity(manifest)
            except (ValueError, KeyError, TypeError):
                raise SystemExit(f"Unrecognized provenance; left untouched: {receipt}") from None
            if not matches:
                raise SystemExit(f"Conflicting model provenance; use its manifest or a new directory: {receipt}")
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
                repository = entry.get("repository", manifest["repository"])
                revision = entry.get("revision", manifest["revision"])
                url = f"https://huggingface.co/{repository}/resolve/{revision}/{entry['path']}"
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
        pending_receipt = destination / ".provenance.json.tmp"
        pending_receipt.write_text(json.dumps(manifest, indent=2) + "\n")
        pending_receipt.chmod(0o644)
        pending_receipt.replace(receipt)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--manifest", type=Path, default=Path(__file__).with_name("qwen4-model.json"))
    parser.add_argument("destination", type=Path)
    args = parser.parse_args()
    main(args.destination, args.manifest)
