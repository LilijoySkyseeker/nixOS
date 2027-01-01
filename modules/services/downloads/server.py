"""Two inherited sockets. The tailnet browser and ordinary agents have different rights."""

import asyncio
import hashlib
import hmac
import html
import logging
import os
import shutil
import socket
import ssl
import sys
from pathlib import Path

import aiohttp
from aiohttp import web

HERE = Path(__file__).resolve().parent
# -I excludes cwd and user packages. Import only from this immutable store path.
sys.path.insert(0, str(HERE))
from queueing import Queue, entries  # noqa: E402
from transfers import MIB, Problem, open_result  # noqa: E402

FIELDS = (
    "id",
    "name",
    "state",
    "kind",
    "owner",
    "shared",
    "done",
    "length",
    "speed",
    "peers",
    "uploaded",
    "up_speed",
    "message",
    "published",
    "target",
    "until",
    "created",
)
ASSETS = {"app.js", "style.css", "app.webmanifest", "icon.svg"}


def view(job, detail=False):
    shown = {k: job[k] for k in FIELDS if k in job}
    if "destination" in job:
        shown["finishing"] = True
    if detail:
        files = entries(job) if job["selected"] else job["files"]
        shown["files"] = [{k: f[k] for k in ("index", "path", "size")} for f in files]
    return shown


def visible(job, owner):
    return owner or not job["owner"] or job["shared"]


async def result(request, job):
    if "published" not in job:
        raise Problem("File not ready.")
    entry = next((f for f in entries(job) if f["index"] == int(request.match_info["number"])), None)
    if not entry:
        raise Problem("Unknown file.")
    offset = int(request.query.get("offset", "0"))
    if not 0 <= offset <= entry["size"]:
        raise Problem("Invalid offset.")
    # Stream the checked descriptor. FileResponse would reopen a mutable path.
    with open_result(request.app[QUEUE].result(job), entry) as stream:
        stream.seek(offset)
        reply = web.StreamResponse(
            headers={
                "Content-Disposition": "attachment",
                "Content-Type": "application/octet-stream",
                "Content-Length": str(entry["size"] - offset),
                "Cache-Control": "no-store",
                "X-Content-Type-Options": "nosniff",
            }
        )
        await reply.prepare(request)
        remaining = entry["size"] - offset
        while remaining:
            chunk = stream.read(min(MIB, remaining))
            if not chunk:
                reply.force_close()
                break
            await reply.write(chunk)
            remaining -= len(chunk)
        return reply


QUEUE = web.AppKey("queue", Queue)


def controller(queue, password=None):
    owner = password is not None

    @web.middleware
    async def security(request, handler):
        if owner:
            try:
                auth = aiohttp.BasicAuth.decode(request.headers.get("Authorization", ""))
                digest = hashlib.sha256(auth.password.encode()).hexdigest()
                ok = auth.login == "downloads" and hmac.compare_digest(digest, password)
            except ValueError:
                ok = False
            if not ok:
                raise web.HTTPUnauthorized(headers={"WWW-Authenticate": 'Basic realm="Downloads"'})
        try:
            response = await handler(request)
        except Problem as err:
            return web.json_response({"error": str(err)}, status=400)
        except (ValueError, TypeError, AttributeError, KeyError, RuntimeError, OverflowError):
            return web.json_response({"error": "Invalid link, torrent or request."}, status=400)
        except OSError:
            return web.json_response(
                {"error": "Check free space and the original file location."}, status=409
            )
        response.headers.update(
            {
                "Cache-Control": "no-store",
                "X-Content-Type-Options": "nosniff",
                "Referrer-Policy": "no-referrer",
                "Content-Security-Policy": "default-src 'self'; frame-ancestors 'none'; base-uri 'none'; form-action 'self'; object-src 'none'",
            }
        )
        return response

    async def index(request):
        value = ""
        # Android share target. A cross-origin form can only prefill a draft.
        if request.method == "POST":
            fields = await request.post()
            value = str(fields.get("url") or fields.get("text") or "")[:16384]
        page = (HERE / "index.html").read_text().replace("{{draft}}", html.escape(value))
        return web.Response(text=page, content_type="text/html")

    async def asset(request):
        key = request.match_info["asset"]
        if key not in ASSETS:
            raise web.HTTPNotFound()
        return web.FileResponse(HERE / key)

    async def api(request):
        if request.method == "POST":
            # A browser cannot set this header cross-origin without a successful
            # CORS preflight. No handler allows cross-origin access.
            if request.headers.get("X-Downloads") != "1" or request.content_type != "application/json":
                raise web.HTTPForbidden()
            job = await queue.command(await request.json(), owner)
            return web.json_response(view(job) if job else {"ok": True})
        if "id" in request.match_info:
            job = queue.jobs.get(request.match_info["id"])
            if not job or not visible(job, owner):
                raise web.HTTPNotFound()
            if "number" in request.match_info:
                return await result(request, job)
            return web.json_response(view(job, detail=True))
        jobs = sorted(queue.jobs.values(), key=lambda j: -j["created"])
        return web.json_response(
            {
                "jobs": [view(j) for j in jobs if visible(j, owner)],
                "free": shutil.disk_usage(queue.root).free,
                "reserve": queue.reserve,
                "limits": queue.limits,
                "vpn": queue.vpn,
            }
        )

    app = web.Application(middlewares=[security], client_max_size=6 * MIB)
    app[QUEUE] = queue
    app.add_routes(
        [
            web.get("/api", api),
            web.post("/api", api),
            web.get("/api/{id}", api),
            web.get("/api/{id}/{number}", api),
        ]
    )
    if owner:
        app.add_routes([web.get("/", index), web.post("/share", index), web.get("/{asset}", asset)])
    return app


async def health(queue):
    # Diagnostic only. The kernel enforces the boundary even during a failed probe.
    while True:
        try:
            async with queue.client.get(
                "https://am.i.mullvad.net/json", allow_redirects=False, timeout=aiohttp.ClientTimeout(total=8)
            ) as r:
                confirmed = (await r.json()).get("mullvad_exit_ip") is True
                queue.vpn = "verified" if confirmed else "unconfirmed"
        except (aiohttp.ClientError, ValueError, TimeoutError, OSError, AttributeError):
            queue.vpn = "unconfirmed"
        await asyncio.sleep(45)


async def main():
    logging.getLogger("aiohttp").setLevel(logging.CRITICAL)
    if int(os.environ["LISTEN_PID"]) != os.getpid() or os.environ["LISTEN_FDS"] != "2":
        raise SystemExit("Expected both downloads sockets from systemd")
    password = Path(os.environ["CREDENTIALS_DIRECTORY"], "password").read_text().strip()
    if (
        len(password) != 64
        or any(c not in "0123456789abcdef" for c in password)
        or password == hashlib.sha256(b"").hexdigest()
    ):
        raise SystemExit("Expected a SHA-256 digest of a nonempty web password")
    context = ssl.create_default_context(cafile=os.environ["SSL_CERT_FILE"])
    connector = aiohttp.TCPConnector(ssl=context, family=socket.AF_INET)
    async with aiohttp.ClientSession(
        connector=connector,
        cookie_jar=aiohttp.DummyCookieJar(),
        auto_decompress=False,
        headers={"Accept-Encoding": "identity"},
    ) as client:
        root = Path("/var/downloads")
        if root.stat().st_uid != os.geteuid():
            raise SystemExit("Unexpected Downloads directory owner")
        queue = Queue(root, Path("/var/queue"), client, int(os.environ.get("SPACE_RESERVE", 20 * 1024 * MIB)))
        runners = []
        for fd, role in enumerate(os.environ["LISTEN_FDNAMES"].split(":"), 3):
            sock = socket.socket(fileno=fd)
            if role not in ("web", "agent") or sock.getsockname() != f"/run/downloads-{role}.sock":
                raise SystemExit("Incorrect socket assignment")
            runner = web.AppRunner(
                controller(queue, password if role == "web" else None),
                access_log=None,
                handle_signals=True,
                shutdown_timeout=5,
            )
            await runner.setup()
            runners.append(runner)
            await web.SockSite(runner, sock).start()
        try:
            await asyncio.gather(queue.loop(), health(queue))
        finally:
            for runner in runners:
                await runner.cleanup()
            for task in queue.active.values():
                task.cancel()
            await asyncio.gather(*queue.active.values(), return_exceptions=True)


if __name__ == "__main__":
    try:
        asyncio.run(main())
    except (KeyboardInterrupt, web.GracefulExit):
        pass
