"""Keep selection, publication authority and the guest processes outside agent sessions."""
import asyncio
import grp
import json
import os
from pathlib import Path
import re
import secrets
import socket
import stat
import sys

STATE = Path("/nix/var/works")
RECORD = STATE / "selection.json"
INITIALIZED = Path("/var/lib/works/initialized")
ROUTE = Path("/run/works/current")
FALLBACK = ROUTE.with_name("fallback")
FRONT = "/run/works.sock"
DRAIN = "/run/works-drain.sock"
ADMIN = "/run/works-admin.sock"
SUBMIT = "/run/works-submit.sock"
DIGEST = re.compile("[0-9a-f]{64}")


class Refused(Exception):
    pass


def sync_directory(directory):
    fd = os.open(directory, os.O_DIRECTORY)
    try:
        os.fsync(fd)
    finally:
        os.close(fd)


def save(record):
    # Never select half a release. Pins for both versions precede this rename.
    with (STATE / "next").open("w") as f:
        json.dump(record, f)
        f.flush()
        os.fsync(f.fileno())
    os.replace(STATE / "next", RECORD)
    # After rename an uncertain write requires re-reading the selection.
    try:
        sync_directory(STATE)
    except OSError:
        os._exit(1)


def load():
    if not RECORD.exists() and not INITIALIZED.exists() and not any(STATE.iterdir()):
        save(dict(mode="open", current=None, previous=None))
    record = json.loads(RECORD.read_text())
    if (record["mode"] not in ("open", "frozen", "stopped")
            or any(d is not None and not DIGEST.fullmatch(d)
                   for d in [record["current"], record["previous"]])):
        raise Refused("Invalid selection")
    # Remember the first grant outside the directory containing the images' pins.
    if not INITIALIZED.exists():
        INITIALIZED.touch()
        sync_directory(INITIALIZED.parent)
    return record


async def nix(*args):
    proc = await asyncio.create_subprocess_exec("nix-store", *args, stdout=asyncio.subprocess.PIPE)
    try:
        output, _ = await asyncio.wait_for(proc.communicate(), 15)
    finally:
        if proc.returncode is None:
            proc.kill()
            await proc.wait()
    if proc.returncode:
        raise Refused("Store operation failed. Check the image and keeper journal.")
    return output.decode().strip()


async def pin(digest):
    # Never resolve an author-supplied file or evaluate a guest expression here.
    if not DIGEST.fullmatch(digest):
        raise Refused("Invalid digest")
    path = await nix("--print-fixed-path", "sha256", digest, "works.img")
    await nix("--check-validity", path)
    info = os.lstat(path)
    if not stat.S_ISREG(info.st_mode) or not 0 < info.st_size <= 5 * 1024**3:
        raise Refused("Expected a regular image up to 5 GiB")
    root = STATE / (digest + ".pin")
    if not root.is_symlink():
        await nix("--realise", path, "--add-root", str(root), "--option", "substitute", "false")
    if os.readlink(root) != path:
        raise Refused("Unexpected store root")
    return path


def route(slot, old):
    # Allocate the way back before exposing the trial. There may be
    # no room for another symlink if the second probe fails.
    if old:
        FALLBACK.unlink(missing_ok=True)
        os.link(ROUTE, FALLBACK, follow_symlinks=False)
    new = ROUTE.with_name("next")
    new.unlink(missing_ok=True)
    new.symlink_to(f"/run/works-{slot}/http")
    os.replace(new, ROUTE)


def restore_route(old):
    try:
        if old:
            os.replace(FALLBACK, ROUTE)
        else:
            ROUTE.unlink(missing_ok=True)
    except OSError as exc:
        # Never reuse a possibly routed slot. Restart with a fresh
        # RuntimeDirectory and load only the committed selection.
        print("route recovery failed", repr(exc), flush=True)
        os._exit(1)


async def healthy(address):
    try:
        async with asyncio.timeout(2):
            reader, writer = await asyncio.open_unix_connection(address, limit=256)
            try:
                writer.write(b"GET /healthz HTTP/1.0\r\nHost: localhost\r\n\r\n")
                return bool(re.fullmatch(rb"HTTP/1[.][01] 200 [^\r\n]*\r\n", await reader.readline()))
            finally:
                writer.close()
    except (OSError, ValueError):
        return False


async def runner(slot, request):
    # A recently closed instance can still be leaving its systemd socket.
    async with asyncio.timeout(10):
        while True:
            reader, writer = await asyncio.open_unix_connection(f"/run/works-{slot}.sock", limit=64)
            try:
                writer.write((request + "\n").encode())
                if await reader.readline() == b"ok\n":
                    return reader, writer
            except ConnectionError:
                pass
            except BaseException:
                writer.close()
                raise
            writer.close()
            await asyncio.sleep(.2)


class Guest:
    def __init__(self, slot, reader, writer):
        self.slot, self.reader, self.writer = slot, reader, writer

    async def close(self):
        # The launcher kills QEMU before acknowledging EOF.
        try:
            self.writer.write_eof()
            await asyncio.wait_for(self.reader.read(1), 6)
        except ConnectionError:
            pass
        finally:
            self.writer.close()

    async def check(self):
        async with asyncio.timeout(90):
            while not self.reader.at_eof():
                if await healthy(f"/run/works-{self.slot}/http"):
                    return
                await asyncio.sleep(.25)
        raise Refused("Guest exited before becoming ready")


class Keeper:
    def __init__(self):
        self.record = load()
        self.generation = secrets.token_hex(16)
        self.durable = True
        self.live = self.waiter = self.pending = None
        self.idle = asyncio.Event()
        self.idle.set()
        self.changing = False
        self.retries = 0
        self.clients = 0
        self.retiring = None
        self.cleanup = set()
        self.prune()

    def prune(self):
        try:
            for p in STATE.iterdir():
                if p.suffix == ".pin" and p.stem not in (self.record["current"], self.record["previous"]):
                    p.unlink()
            self.cleanup.discard("pin removal")
        except OSError as exc:
            if "pin removal" not in self.cleanup:
                print("pin removal pending", repr(exc), flush=True)
            self.cleanup.add("pin removal")

    async def drain(self):
        # A dropped owner connection must not strand the new selection
        # behind a proxy full of half-open readers.
        try:
            async with asyncio.timeout(10):
                reader, writer = await asyncio.open_unix_connection(DRAIN)
                try:
                    if await reader.read() != b"ok\n":
                        raise OSError("No proxy reset acknowledgement")
                finally:
                    writer.close()
            self.cleanup.discard("proxy reset")
        except OSError as exc:
            if "proxy reset" not in self.cleanup:
                print("proxy reset pending", repr(exc), flush=True)
            self.cleanup.add("proxy reset")

    def update(self, **changes):
        record = self.record | changes
        save(record)
        self.record = record
        self.durable = True
        self.generation = secrets.token_hex(16)
        print("selection", record, flush=True)

    def status(self):
        return dict(self.record, generation=self.generation, durable=self.durable, pending=self.pending,
                    cleanup=sorted(self.cleanup),
                    running=bool(self.live and not self.live.reader.at_eof()))

    async def interruptible(self, operation):
        # Cancel only store work or a probe. Never abandon a launch
        # handshake or interrupt the wait for a retiring VM to exit.
        self.waiter = asyncio.create_task(operation)
        try:
            return await self.waiter
        except asyncio.CancelledError:
            raise Refused("Cancelled by owner")
        finally:
            self.waiter = None

    async def activate(self, digest, restore, rollback):
        generation = self.generation

        def check_grant():
            if self.cancelled or (not restore and generation != self.generation):
                raise Refused("Cancelled by owner")

        old = self.live
        occupied = old.slot if old else self.retiring
        slot = "b" if occupied == "a" else "a"
        if slot == self.retiring:
            raise Refused("Waiting for the previous VM to exit")
        path = await self.interruptible(pin(digest))
        check_grant()
        guest = Guest(slot, *await runner(slot, path))
        switched = False
        try:
            check_grant()
            await self.interruptible(guest.check())
            check_grant()
            route(slot, old)
            switched = True
            # Owner recovery must work even with every reader connection
            # occupied. Follow the same route without sharing the proxy.
            probe = str(ROUTE) if rollback or restore else FRONT
            if not await self.interruptible(healthy(probe)) or guest.reader.at_eof():
                raise Refused("Failed check after switching the route")
            check_grant()
            if not restore:
                self.update(current=digest, previous=self.record["current"])
            self.live = guest
        finally:
            if self.live is not guest:
                if switched:
                    restore_route(old)
                await guest.close()
        # The selection has committed. Report cleanup separately so an
        # owner does not accidentally reverse a successful rollback.
        if old:
            try:
                await old.close()
            except OSError as exc:
                print("VM exit unconfirmed", old.slot, repr(exc), flush=True)
                self.retiring = old.slot
                self.cleanup.add("VM exit")
        if rollback or restore:
            await self.drain()

    async def run(self, digest, restore=False, rollback=False):
        if self.pending:
            raise Refused("Busy. Check 'works status'.")
        self.pending = digest
        self.cancelled = False
        self.idle.clear()
        try:
            await self.activate(digest, restore, rollback)
            if not restore:
                self.retries = 0
        finally:
            self.pending = None
            self.idle.set()
            self.prune()

    async def stop(self):
        restore_route(None)
        try:
            if self.live:
                await self.live.close()
                self.live = None
            # Both RuntimeDirectories disappear only after systemd has
            # torn down the corresponding instance, including its QEMU.
            async with asyncio.timeout(8):
                while any(Path(f"/run/works-{s}").exists() for s in ("a", "b")):
                    await asyncio.sleep(.05)
        except OSError as exc:
            raise Refused("Shutdown unconfirmed. Use sudo works emergency-stop.") from exc
        self.retiring = None
        self.cleanup.discard("VM exit")
        await self.drain()

    async def control(self, action):
        if self.changing:
            raise Refused("Owner action in progress")
        mode = self.record["mode"]
        if action == "resume" and mode == "stopped":
            raise Refused("Start the group before resuming publication")
        if action == "rollback" and (mode == "stopped" or not self.record["previous"]):
            raise Refused("No running group with a previous release")
        if action == "start" and mode != "stopped":
            raise Refused("Group already enabled")
        self.changing = True
        try:
            if action == "stop":
                mode = "stopped"
            elif action == "resume":
                mode = "open"
            elif action == "start" or mode != "stopped":
                mode = "frozen"
            try:
                self.update(mode=mode)
            except OSError:
                # Even ENOSPC must not keep a guest running against an owner stop.
                if action not in ("freeze", "stop"):
                    raise
                self.record["mode"] = mode
                self.generation = secrets.token_hex(16)
                self.durable = False
            if self.pending and (action in ("stop", "rollback") or self.pending != self.record["current"]):
                self.cancelled = True
                if self.waiter:
                    self.waiter.cancel()
                await self.idle.wait()
            if action == "stop":
                await self.stop()
            if not self.durable:
                raise Refused(f"{mode} only until keeper restart. Repair storage and repeat sudo works {action}.")
        finally:
            self.changing = False
        if action == "rollback":
            await self.run(self.record["previous"], rollback=True)
        if action == "start" and self.record["current"]:
            self.retries = 0
            await self.run(self.record["current"], restore=True)

    async def request(self, line, admin):
        if line == "status":
            return self.status()
        if admin and line in ("freeze", "resume", "stop", "start", "rollback"):
            await self.control(line)
        elif not admin and (match := re.fullmatch("publish ([0-9a-f]{32}) ([0-9a-f]{64})", line)):
            generation, digest = match.groups()
            if self.changing or self.record["mode"] != "open" or generation != self.generation:
                raise Refused("Closed or stale publication")
            if digest != self.record["current"]:
                await self.run(digest)
            elif self.pending or not self.status()["running"]:
                raise Refused("Selected image busy or unavailable. Check 'works status'.")
        else:
            raise Refused("Unknown command")
        return self.status()

    async def client(self, reader, writer):
        admin = writer.get_extra_info("sockname") == ADMIN
        if not admin and self.clients >= 8:
            writer.close()
            return
        self.clients += 1
        try:
            try:
                line = await asyncio.wait_for(reader.readline(), 3)
                response = await self.request(line.decode("ascii").rstrip(), admin)
            except (OSError, ValueError, Refused) as exc:
                print("refused", repr(exc), flush=True)
                response = {"error": str(exc) or "Timed out"}
            writer.write(json.dumps(response).encode() + b"\n")
        finally:
            self.clients -= 1
            writer.close()

    async def supervise(self):
        while True:
            if not self.pending and not self.changing:
                if self.live and self.live.reader.at_eof():
                    self.live.writer.close()
                    self.live = None
                    restore_route(None)
                if self.retiring and not Path(f"/run/works-{self.retiring}").exists():
                    self.retiring = None
                    self.cleanup.discard("VM exit")
                if "pin removal" in self.cleanup:
                    self.prune()
                if (not self.live and self.record["current"] and self.record["mode"] != "stopped"
                        and self.retries < 3):
                    self.retries += 1
                    try:
                        await self.run(self.record["current"], restore=True)
                    except (OSError, Refused) as exc:
                        print("restore failed", repr(exc), flush=True)
                    await asyncio.sleep(3)
                elif "proxy reset" in self.cleanup:
                    await self.drain()
                    await asyncio.sleep(3)
            await asyncio.sleep(.25)


async def main():
    # Don't grant on first activation until both control paths and the
    # independent launchers exist with the expected permissions.
    listeners = {s.getsockname(): s for s in (socket.socket(fileno=3), socket.socket(fileno=4))}
    if set(listeners) != {ADMIN, SUBMIT}:
        raise Refused("Missing control sockets")
    group = grp.getgrnam("agent").gr_gid
    launcher = grp.getgrnam("works-keeper").gr_gid
    for path, mode, uid, gid in [
        (ADMIN, 0o600, 0, 0),
        (SUBMIT, 0o660, 0, group),
        (FRONT, 0o660, os.getuid(), group),
        (DRAIN, 0o660, 0, launcher),
        ("/run/works-a.sock", 0o660, 0, launcher),
        ("/run/works-b.sock", 0o660, 0, launcher),
    ]:
        s = os.stat(path)
        if not stat.S_ISSOCK(s.st_mode) or (s.st_uid, s.st_gid, stat.S_IMODE(s.st_mode)) != (uid, gid, mode):
            raise Refused("Incorrect socket permissions")
    await nix("--check-validity", str(Path(sys.executable).resolve().parents[1]))
    for slot in ("a", "b"):
        _, writer = await runner(slot, "check")
        writer.close()
    keeper = Keeper()
    servers = [await asyncio.start_unix_server(keeper.client, sock=s, limit=160)
               for s in listeners.values()]
    with socket.socket(socket.AF_UNIX, socket.SOCK_DGRAM) as notify:
        notify.sendto(b"READY=1", os.environ["NOTIFY_SOCKET"])
    await asyncio.gather(keeper.supervise(), *(s.serve_forever() for s in servers))


if __name__ == "__main__":
    asyncio.run(main())
