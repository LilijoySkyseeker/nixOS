"""Keep the Qwen4 child within the measured desktop operating envelope."""
import signal
import subprocess
import sys
import time
from pathlib import Path

GIB = 2**30
VRAM_BUSY = "desktop VRAM headroom exhausted"
GPU = Path("/sys/bus/pci/devices/0000:03:00.0")
GAMING = Path("/run/local-ai/gaming")


def resources():
    vram = int((GPU / "mem_info_vram_used").read_text())
    ram = next(int(line.split()[1]) * 1024 for line in
               Path("/proc/meminfo").read_text().splitlines()
               if line.startswith("MemAvailable:"))
    return vram, ram


def reason(starting=False):
    if GAMING.exists():
        return "gaming active"
    vram, ram = resources()
    if ram < (24 if starting else 6) * GIB:
        return "host RAM headroom exhausted"
    if vram > (8 if starting else 22) * GIB:
        return VRAM_BUSY
    return None


def main(command):
    child = None
    stop_requested = False

    def request_stop(*_):
        nonlocal stop_requested
        stop_requested = True

    def stop():
        if child is not None and child.poll() is None:
            child.terminate()
            try:
                child.wait(timeout=15)
            except subprocess.TimeoutExpired:
                child.kill()
                child.wait()

    # Remember cancellation even while Popen has not returned the child yet.
    signal.signal(signal.SIGTERM, request_stop)
    signal.signal(signal.SIGINT, request_stop)
    # Router unload can return before the old VRAM readings settle.
    deadline = time.monotonic() + 3
    while not stop_requested and (why := reason(starting=True)):
        if why != VRAM_BUSY or time.monotonic() >= deadline:
            print(f"Qwen4 load declined: {why}", file=sys.stderr, flush=True)
            return 1
        time.sleep(0.1)
    if stop_requested:
        return 0
    failure = None
    try:
        child = subprocess.Popen(command)
        while child.poll() is None and not stop_requested:
            try:
                why = reason()
            except (OSError, ValueError, StopIteration) as error:
                why = f"resource readings unavailable: {error}"
            if why:
                failure = why
                break
            time.sleep(1)
        result = 1 if failure else (0 if stop_requested else child.returncode)
    finally:
        stop()
    # A blocked log sink must not postpone releasing the owner's GPU.
    if failure:
        print(f"Qwen4 stopping: {failure}", file=sys.stderr, flush=True)
    return result


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
