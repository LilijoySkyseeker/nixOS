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
    if vram > (8 if starting else 22) * GIB:
        return VRAM_BUSY
    if ram < (8 if starting else 6) * GIB:
        return "host RAM headroom exhausted"
    return None


def main(command):
    # Router unload can return before the old VRAM readings settle.
    deadline = time.monotonic() + 3
    while why := reason(starting=True):
        if why != VRAM_BUSY or time.monotonic() >= deadline:
            print(f"Qwen4 load declined: {why}", file=sys.stderr, flush=True)
            return 1
        time.sleep(0.1)
    child = subprocess.Popen(command)

    def stop(*_):
        if child.poll() is None:
            child.terminate()
            try:
                child.wait(timeout=15)
            except subprocess.TimeoutExpired:
                child.kill()
                child.wait()

    signal.signal(signal.SIGTERM, stop)
    signal.signal(signal.SIGINT, stop)
    try:
        while child.poll() is None:
            try:
                why = reason()
            except (OSError, ValueError, StopIteration) as error:
                why = f"resource readings unavailable: {error}"
            if why:
                print(f"Qwen4 stopping: {why}", file=sys.stderr, flush=True)
                stop()
                return 1
            time.sleep(1)
        return child.returncode
    finally:
        stop()


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
