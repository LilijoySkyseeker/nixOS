"""Durable queue. Job IDs and paths are always chosen here, never by API callers."""

import asyncio
import base64
import errno
import hashlib
import json
import os
import re
import secrets
import shutil
import time

import aiohttp
import libtorrent as lt
from transfers import (
    Problem,
    describe,
    http,
    open_result,
    signature,
    space,
    torrent,
    url_name,
)

DEFAULTS = {"ratio": 1, "hours": 24, "upload": 1024, "download": 0, "slots": 3}
BOUNDS = {
    "ratio": (0.1, 100),
    "hours": (1, 8760),
    "upload": (1, 1048576),
    "download": (0, 1048576),
    "slots": (1, 8),
}


def write(path, data):
    tmp = path.with_suffix(path.suffix + ".new")
    with tmp.open("wb") as stream:
        stream.write(data)
        stream.flush()
        os.fsync(stream.fileno())
    tmp.replace(path)
    sync_dir(path.parent)


def sync_dir(path):
    fd = os.open(path, os.O_DIRECTORY)
    try:
        os.fsync(fd)
    finally:
        os.close(fd)


def entries(job):
    selected = set(job["selected"])
    return [f for f in job["files"] if f["index"] in selected]


class Queue:
    def __init__(self, root, private, client, reserve):
        self.root = root
        self.client = client
        self.reserve = reserve
        self.private = private
        self.parts = root / ".homelab-parts"
        self.parts.mkdir(exist_ok=True, mode=0o700)
        for path in (self.private, self.parts):
            fd = os.open(path, os.O_NOFOLLOW | os.O_DIRECTORY)
            try:
                if os.fstat(fd).st_uid != os.geteuid():
                    raise SystemExit("Unexpected download queue owner")
                os.fchmod(fd, 0o700)
            finally:
                os.close(fd)
        self.settings = self.private / "limits"
        self.limits = json.loads(self.settings.read_text()) if self.settings.exists() else DEFAULTS.copy()
        self.jobs = {}
        self.active = {}
        self.bt = {}
        self.closing = {}
        self.vpn = "checking"
        self.lock = asyncio.Lock()
        for path in self.private.glob("*.json"):
            job = json.loads(path.read_text())
            self.jobs[job["id"]] = job
            self.idle(job)
            if job["state"] == "publishing":
                try:
                    self.publish(job)
                except (Problem, OSError):
                    job.update(state="failed", message="Interrupted publication. Check the original files.")
            if job["state"] not in ("ready", "choose", "paused", "failed"):
                job["state"] = "queued"

    def idle(self, job):
        job.update(peers=0, speed=0, up_speed=0)

    def save(self, job):
        write(self.private / (job["id"] + ".json"), json.dumps(job).encode())

    def metadata(self, job):
        return self.private / (job["id"] + ".torrent")

    def stage(self, job):
        return self.parts / job["id"]

    def result(self, job):
        return self.root / job["published"]

    def intact(self, job):
        try:
            for f in entries(job):
                open_result(self.result(job), f).close()
        except OSError:
            raise Problem("File moved or missing. Restore it at the original location to recheck.") from None

    def publish(self, job):
        stage = self.stage(job)
        if "destination" not in job:
            if job["kind"] == "http":
                job["files"] = [{"index": 1, "path": job["name"], "size": job["length"]}]
                job["selected"] = [1]
            for entry in entries(job):
                path = stage / entry["path"]
                entry["signature"] = signature(path)
                if entry["signature"][1] != entry["size"]:
                    raise Problem("Incomplete data. Retry verification.")
                path.chmod(0o660)
                for directory in path.parents:
                    if directory == stage:
                        break
                    directory.chmod(0o770)
            stage.chmod(0o770)
            job.update(destination=f"{job['name']} [{job['id']}]", done=job["length"])
        job.update(state="publishing")
        self.save(job)
        # A crash on either side of this rename must never requeue a download.
        target = self.root / job["destination"]
        if stage.exists():
            if target.exists():
                raise Problem("Destination already exists. Nothing overwritten.")
            stage.rename(target)
        sync_dir(self.root)
        sync_dir(self.parts)
        job["published"] = job.pop("destination")
        job.pop("source", None)
        self.intact(job)
        job["state"] = "ready"
        if job["kind"] == "torrent":
            self.seed(job, automatic=True)
        self.save(job)

    def seed(self, job, automatic=False):
        job.update(
            state="queued",
            until=time.time() + self.limits["hours"] * 3600,
            target=(0 if automatic else job["uploaded"]) + job["length"] * self.limits["ratio"],
        )

    def choose(self, job, selected):
        allowed = {f["index"] for f in job["files"]}
        if selected == "all":
            selected = sorted(allowed)
        if not (
            isinstance(selected, list)
            and selected
            and len(selected) <= len(allowed)
            and all(type(i) is int and i in allowed for i in selected)
        ):
            raise Problem("Choose one or more files from this torrent.")
        job["selected"] = sorted(set(selected))
        job["length"] = sum(f["size"] for f in entries(job))
        job["state"] = "queued"

    def attach(self, job, data):
        label, files = describe(data)
        write(self.metadata(job), data)
        job.update(name=label, files=files, state="choose", length=sum(x["size"] for x in files))
        job.pop("source", None)
        if not job["pick"] or len(files) == 1:
            self.choose(job, "all")
        self.save(job)

    def add(self, body, owner):
        source = body.get("source", "").strip()
        data = base64.b64decode(body.get("torrent", ""), validate=True)
        if bool(source) == bool(data) or len(source) > 16384:
            raise Problem("Supply one link or one .torrent file.")
        digest = body.get("sha256", "").lower().strip()
        if digest and not re.fullmatch(r"[a-f0-9]{64}", digest):
            raise Problem("Expected a 64-character SHA-256 checksum.")
        kind = "torrent" if data or source.lower().startswith("magnet:") else "http"
        if digest and kind != "http":
            raise Problem("Torrents already verify each piece. Remove the HTTP checksum.")
        key = body.get("key", "")
        if not isinstance(key, str) or len(key) > 100:
            raise Problem("Invalid request ID.")
        token = hashlib.sha256(data or source.encode()).hexdigest()
        request_id = hashlib.sha256(key.encode()).hexdigest() if key else None
        for old in self.jobs.values():
            if old["owner"] != owner:
                continue
            if request_id and old["request"] == request_id and old["token"] != token:
                raise Problem("This request ID was already used for a different source.")
            if old["token"] == token:
                if old["sha256"] != digest:
                    raise Problem("This source is in the queue with a different checksum.")
                return old
        if sum(j["owner"] == owner for j in self.jobs.values()) >= 128:
            raise Problem("Queue history full. Remove some completed entries first.")
        label = "Magnet"
        if kind == "http":
            label = url_name(source)
        elif source:
            lt.parse_magnet_uri(source)
        job = dict(
            id=secrets.token_hex(6),
            owner=owner,
            shared=False,
            kind=kind,
            name=label,
            state="queued",
            source=source,
            token=token,
            request=request_id,
            created=time.time(),
            pick=bool(body.get("pick")),
            uploaded=0,
            done=0,
            length=None,
            sha256=digest,
            selected=[],
            files=[],
        )
        self.idle(job)
        if data:
            self.attach(job, data)
        else:
            self.save(job)
        self.jobs[job["id"]] = job
        return job

    async def flushed(self, handle):
        event = self.closing[handle] = asyncio.Event()
        try:
            await asyncio.wait_for(event.wait(), 180)
        finally:
            del self.closing[handle]

    async def run(self, job):
        try:
            job.pop("message", None)
            if "destination" in job:
                self.publish(job)
                return
            if "published" in job:
                await torrent(self, job, self.result(job))
                return
            path = self.stage(job)
            path.mkdir(mode=0o700, exist_ok=True)
            space(path, self.reserve)
            if job["kind"] == "http":
                before = job["done"]
                try:
                    await http(self, job, path)
                except aiohttp.ClientSSLError:
                    raise Problem("TLS verification failed. Check the hostname and certificate.") from None
                except (aiohttp.ClientConnectionError, aiohttp.ClientPayloadError, TimeoutError):
                    delay = 2 if job["done"] > before else min(300, job.get("backoff", 1) * 2)
                    job.update(
                        state="retrying",
                        backoff=delay,
                        retry_at=time.time() + delay,
                        message="Connection interrupted. Retrying automatically.",
                    )
                    return
                except aiohttp.ClientError:
                    raise Problem("Invalid HTTP response or redirect. Check the link.") from None
            else:
                metadata_only = not job["files"]
                await torrent(self, job, path)
                if metadata_only or job["state"] == "retrying":
                    return
            self.publish(job)
        except Problem as e:
            job.update(state="failed", message=str(e))
        except (RuntimeError, OSError, ValueError, TimeoutError) as e:
            print("Transfer", job["id"], type(e).__name__, flush=True)
            message = "Check storage or torrent metadata, then retry."
            if isinstance(e, OSError) and e.errno in (errno.EDQUOT, errno.ENOSPC):
                message = "Storage full. Check the 1 TiB download quota and bulk free space, then retry."
            job.update(state="failed", message=message)
        finally:
            self.idle(job)
            self.save(job)

    async def loop(self):
        while True:
            for engine in self.bt.values():
                for alert in engine.pop_alerts():
                    if isinstance(alert, lt.torrent_paused_alert) and alert.handle in self.closing:
                        self.closing[alert.handle].set()
            async with self.lock:
                for key, task in list(self.active.items()):
                    if task.done():
                        del self.active[key]
                        if not task.cancelled() and task.exception():
                            self.jobs[key].update(
                                state="failed", message="Could not save progress. Check storage and retry."
                            )
                            print("Transfer", key, type(task.exception()).__name__, flush=True)
                running = sum("published" not in self.jobs[k] for k in self.active)
                for job in sorted(self.jobs.values(), key=lambda j: (not j["owner"], j["created"])):
                    if job["state"] == "retrying" and time.time() >= job["retry_at"]:
                        job["state"] = "queued"
                    if job["state"] != "queued" or job["id"] in self.active:
                        continue
                    if "published" not in job:
                        if running >= self.limits["slots"]:
                            continue
                        running += 1
                    elif len(self.active) - running >= 12:
                        continue
                    self.active[job["id"]] = asyncio.create_task(self.run(job))
            await asyncio.sleep(0.25)

    def settings_update(self, values):
        for key, (minimum, maximum) in BOUNDS.items():
            value = values.get(key)
            if (
                type(value) not in ((float, int) if key == "ratio" else (int,))
                or not minimum <= value <= maximum
            ):
                raise Problem(f"Invalid {key}. Use {minimum} to {maximum}.")
        limits = {k: values[k] for k in BOUNDS}
        write(self.settings, json.dumps(limits).encode())
        self.limits = limits
        self.rate_limits()

    def rate_limits(self):
        active = [engine for engine in self.bt.values() if engine.get_torrents()]
        for engine in active:
            engine.apply_settings({"upload_rate_limit": self.limits["upload"] * 1024 // len(active)})
            for handle in engine.get_torrents():
                handle.set_download_limit(self.limits["download"] * 1024)

    async def command(self, body, owner):
        async with self.lock:
            op = body["action"]
            if op == "add":
                return self.add(body, owner)
            if op == "limits" and owner:
                self.settings_update(body)
                return None
            key = body["id"]
            job = self.jobs.get(key)
            if not job or (not owner and job["owner"]):
                raise Problem("Unknown job.")
            finished = "published" in job
            if op in ("share", "unshare") and owner and job["owner"] and finished:
                job["shared"] = op == "share"
            elif op == "select" and job["state"] == "choose":
                self.choose(job, body["files"])
            elif (
                (op == "pause" and not finished and job["state"] != "choose")
                or (op == "cancel" and not finished)
                or (op == "stop" and finished and job["kind"] == "torrent")
            ):
                task = self.active.pop(key, None)
                if task:
                    task.cancel()
                    await asyncio.gather(task, return_exceptions=True)
                if op == "cancel":
                    if self.stage(job).exists():
                        shutil.rmtree(self.stage(job))
                    self.forget(job)
                    return None
                job["state"] = "ready" if finished else "paused"
            elif op == "forget" and finished and job["state"] in ("ready", "failed"):
                self.forget(job)
                return None
            elif (
                op == "seed" and finished and job["kind"] == "torrent" and job["state"] in ("ready", "failed")
            ):
                self.intact(job)
                self.seed(job)
            elif op in ("resume", "restart") and not finished and job["state"] in ("paused", "failed"):
                if op == "restart":
                    if "destination" in job:
                        raise Problem("The transfer finished. Retry to make the files visible.")
                    if job["kind"] != "http":
                        raise Problem("Restart is only for HTTP downloads.")
                    (self.stage(job) / job["name"]).unlink(missing_ok=True)
                    job.update(done=0, length=None, validator=None)
                job["state"] = "queued"
            else:
                raise Problem("This action is unavailable for this job.")
            job.pop("message", None)
            self.save(job)
            return job

    def forget(self, job):
        if "published" in job:
            # The top of Downloads is service-owned. Remove only an empty
            # wrapper left after moving the payload through the file manager.
            try:
                self.result(job).rmdir()
            except OSError:
                pass
        (self.private / (job["id"] + ".json")).unlink()
        self.metadata(job).unlink(missing_ok=True)
        del self.jobs[job["id"]]
