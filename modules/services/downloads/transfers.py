"""No host paths, credentials or HTTP control endpoints in the transfer engines."""

import asyncio
import hashlib
import os
import re
import shutil
import stat
import time
import unicodedata
from pathlib import Path
from urllib.parse import unquote, urlsplit

import aiohttp
import libtorrent as lt

MIB = 1024 * 1024
MAX_META = 4 * MIB


class Problem(Exception):
    """Safe to show to the caller. Never pass through a library exception or URL."""


def name(value):
    clean = "".join(
        c if c not in '/\\:*?"<>|' and not unicodedata.category(c).startswith("C") else "_" for c in value
    )
    return clean.encode()[:160].decode(errors="ignore").strip(" .") or "Download"


def url_name(url):
    parts = urlsplit(url)
    if parts.scheme not in ("http", "https") or not parts.hostname or parts.username is not None:
        raise Problem("Use an HTTP(S) link without embedded credentials, or a magnet.")
    return name(unquote(parts.path.rsplit("/", 1)[-1]))


def signature(path):
    info = path.lstat()
    if not stat.S_ISREG(info.st_mode) or info.st_uid != os.geteuid():
        raise Problem("Unexpected file type or owner.")
    return [info.st_ino, info.st_size, info.st_mtime_ns]


def open_result(root, entry):
    # A file may have been replaced through the share. Open every component
    # relative to a pinned parent, then check the opened object, not its name.
    directory = os.open(root, os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        *parents, leaf = Path(entry["path"]).parts
        for part in parents:
            new = os.open(part, os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=directory)
            os.close(directory)
            directory = new
        fd = os.open(leaf, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=directory)
    finally:
        os.close(directory)
    info = os.fstat(fd)
    if (
        not stat.S_ISREG(info.st_mode)
        or info.st_uid != os.geteuid()
        or info.st_dev != root.stat().st_dev
        or [info.st_ino, info.st_size, info.st_mtime_ns] != entry["signature"]
    ):
        os.close(fd)
        raise Problem("File moved or changed. Restore the original before retrying.")
    return os.fdopen(fd, "rb")


def space(path, reserve, remaining=0):
    if shutil.disk_usage(path).free < reserve + remaining:
        raise Problem("Not enough space. Check the 1 TiB download quota and bulk free space, then retry.")


async def check_hash(path, expected):
    if not expected:
        return
    with path.open("rb") as stream:
        h = hashlib.sha256()
        while chunk := stream.read(MIB):
            h.update(chunk)
            await asyncio.sleep(0)
    if h.hexdigest() != expected:
        raise Problem("SHA-256 mismatch. Check the source and restart from zero.")


async def http(queue, job, folder):
    path = folder / job["name"]
    offset = path.stat().st_size if path.exists() else 0
    job.update(done=offset, state="connecting", speed=0)
    headers = {"Accept-Encoding": "identity"}
    if offset and job.get("length") == offset:
        await check_hash(path, job.get("sha256"))
        return
    if offset:
        if not job.get("validator") and not job.get("sha256"):
            raise Problem("Source has no resume validator. Restart from zero to avoid mixing versions.")
        headers["Range"] = f"bytes={offset}-"
        if job.get("validator"):
            headers["If-Range"] = job["validator"]
    timeout = aiohttp.ClientTimeout(total=None, sock_connect=20, sock_read=60)
    async with queue.client.get(job["source"], headers=headers, timeout=timeout) as response:
        if response.status == 429 or response.status >= 500:
            raise aiohttp.ClientConnectionError
        if response.status not in (200, 206):
            raise Problem(f"HTTP {response.status}. Check the link or its expiry.")
        if response.headers.get("Content-Encoding", "identity") != "identity":
            raise Problem("The server encoded this file despite the request for raw bytes.")
        if not offset and response.content_disposition and response.content_disposition.filename:
            if path.exists():
                path.unlink()
            job["name"] = name(response.content_disposition.filename)
            path = folder / job["name"]
        etag = response.headers.get("ETag", "")
        validator = etag if etag.startswith('"') else response.headers.get("Last-Modified")
        total = response.content_length
        if offset or response.status == 206:
            match = re.fullmatch(r"bytes (\d+)-(\d+)/(\d+)", response.headers.get("Content-Range", ""))
            if response.status != 206 or not match:
                raise Problem("Source changed or cannot resume. Restart from zero.")
            first, last, total = map(int, match.groups())
            if (
                first != offset
                or last != total - 1
                or job.get("length") not in (None, total)
                or job.get("validator") not in (None, validator)
            ):
                raise Problem("Source changed. Restart from zero.")
        space(folder, queue.reserve, (total or offset) - offset)
        job.update(length=total, validator=validator, state="downloading")
        queue.save(job)
        checkpoint = offset
        start = time.monotonic()
        with path.open("ab" if offset else "wb") as stream:
            async for chunk in response.content.iter_chunked(256 * 1024):
                space(folder, queue.reserve, len(chunk))
                stream.write(chunk)
                job["done"] += len(chunk)
                count = job["done"] - checkpoint
                cap = queue.limits["download"] * 1024
                elapsed = time.monotonic() - start
                if cap:
                    await asyncio.sleep(max(0, count / cap - elapsed))
                elapsed = time.monotonic() - start
                if elapsed >= 0.5:
                    job["speed"] = int(count / elapsed)
                    checkpoint, start = job["done"], time.monotonic()
            stream.flush()
            os.fsync(stream.fileno())
        if total is not None and job["done"] != total:
            raise aiohttp.ClientPayloadError
        job["length"] = job["done"]
    job["state"] = "verifying"
    await check_hash(path, job.get("sha256"))


def describe(data):
    if not 0 < len(data) <= MAX_META:
        raise Problem("Torrent metadata must fit in 4 MiB.")
    params = lt.load_torrent_buffer(data)
    files = params.ti.files()
    if not 0 < files.num_files() <= 8192:
        raise Problem("Expected 1 to 8192 torrent entries.")
    entries = []
    for i in range(files.num_files()):
        flags = files.file_flags(i)
        if flags & files.flag_pad_file:
            continue
        path = Path(files.file_path(i))
        if (
            flags & files.flag_symlink
            or path.is_absolute()
            or ".." in path.parts
            or not path.parts
            or len(path.parts) > 48
            or any(unicodedata.category(c) == "Cc" for c in str(path))
        ):
            raise Problem("This torrent has an unsafe path or link.")
        entries.append({"index": i + 1, "path": str(path), "size": files.file_size(i)})
    if not entries or len(set(x["path"] for x in entries)) != len(entries):
        raise Problem("Torrent has no regular files or conflicting paths.")
    return name(params.ti.name()), entries


def session(limits):
    return lt.session(
        {
            "listen_interfaces": "0.0.0.0:0",
            "enable_upnp": False,
            "enable_natpmp": False,
            "enable_lsd": False,
            "anonymous_mode": True,
            "ssrf_mitigation": True,
            "validate_https_trackers": True,
            "connections_limit": 160,
            "upload_rate_limit": limits["upload"] * 1024,
            "max_metadata_size": MAX_META,
            "alert_mask": lt.alert.category_t.status_notification | lt.alert.category_t.error_notification,
        }
    )


async def torrent(queue, job, folder):
    seed = "published" in job
    magnet = not job.get("files")
    if seed:
        if time.time() >= job["until"] or job["uploaded"] >= job["target"]:
            job["state"] = "ready"
            return
        queue.intact(job)
    if magnet:
        p = lt.parse_magnet_uri(job["source"])
    else:
        p = lt.load_torrent_buffer(queue.metadata(job).read_bytes())
        selected = set(job["selected"])
        p.file_priorities = [4 if i + 1 in selected else 0 for i in range(p.ti.num_files())]
    # No automatic transition from upload-only back to downloading. Even a
    # missing piece after a reboot must not start a new public transfer.
    flags = lt.torrent_flags
    p.flags = (flags.default_flags | flags.duplicate_is_error) & ~(flags.paused | flags.auto_managed)
    if seed or magnet:
        p.flags |= flags.upload_mode
    if magnet:
        p.flags |= flags.default_dont_download
    p.save_path = str(folder)
    p.download_limit = queue.limits["download"] * 1024
    # A shared libtorrent session would reveal a private job through
    # duplicate errors and block an independent download of the same hash.
    if job["owner"] not in queue.bt:
        queue.bt[job["owner"]] = session(queue.limits)
    bt = queue.bt[job["owner"]]
    if bt.find_torrent(p.info_hashes.get_best()).is_valid():
        raise Problem("This torrent is already active in your queue.")
    handle = bt.add_torrent(p)
    base = job["uploaded"]
    start = saved = checked = progress = time.monotonic()
    done = job["done"]
    try:
        queue.rate_limits()
        while True:
            status = handle.status()
            now = time.monotonic()
            if status.errc.value():
                raise Problem("Torrent error. Check the 1 TiB quota, bulk space and metadata, then retry.")
            job.update(
                speed=status.download_payload_rate,
                peers=status.num_peers,
                up_speed=status.upload_payload_rate,
                uploaded=base + status.total_payload_upload,
            )
            if magnet:
                job["state"] = "finding metadata"
                if status.has_metadata:
                    p.ti = handle.torrent_file()
                    data = lt.write_torrent_file(p, lt.write_flags.allow_missing_piece_layer)
                    queue.attach(job, lt.bencode(data))
                    return
            elif status.state in (lt.torrent_status.checking_files, lt.torrent_status.checking_resume_data):
                job["state"] = "verifying"
            elif seed:
                if not status.is_finished:
                    raise Problem("Seed failed verification. Restore the original files and retry.")
                job["state"] = "seeding"
                if now - checked >= 5:
                    queue.intact(job)
                    checked = now
                if time.time() >= job["until"] or job["uploaded"] >= job["target"]:
                    job["state"] = "ready"
                    return
            else:
                job["done"] = status.total_wanted_done
                if status.is_finished and status.total_wanted == job["length"]:
                    # Close all writers before making the result visible.
                    handle.pause()
                    await queue.flushed(handle)
                    return
                space(folder, queue.reserve)
                job["state"] = "downloading" if status.num_peers else "waiting for peers"
            if now - saved >= 30:
                queue.save(job)
                saved = now
            if magnet and now - start > 600:
                raise Problem("No metadata after ten minutes. Check the magnet or retry later.")
            if not seed:
                if job["done"] != done or job["state"] == "verifying":
                    done, progress = job["done"], now
                elif now - progress >= 180 and any(
                    j["state"] == "queued" and "published" not in j for j in queue.jobs.values()
                ):
                    job.update(
                        state="retrying",
                        retry_at=time.time() + 60,
                        message="No progress for three minutes. Letting waiting jobs run first.",
                    )
                    return
            await asyncio.sleep(1)
    finally:
        bt.remove_torrent(handle)
        queue.rate_limits()
