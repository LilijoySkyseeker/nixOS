"""Exercise resource refusal and real child termination without a GPU."""
import importlib.util
import os
from pathlib import Path
import signal
import subprocess
import time
import sys
import tempfile
import threading
import unittest
from unittest.mock import patch

sys.dont_write_bytecode = True
spec = importlib.util.spec_from_file_location("guard", sys.argv.pop(1))
guard = importlib.util.module_from_spec(spec)
spec.loader.exec_module(guard)


class DesktopGuard(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.root = Path(self.temporary.name)
        guard.GPU = self.root
        guard.GAMING = self.root / "gaming"
        self.original_resources = guard.resources
        self.original_handlers = {s: signal.getsignal(s) for s in (signal.SIGTERM, signal.SIGINT)}
        (self.root / "mem_info_vram_used").write_text("0")
        guard.resources = lambda: (int((self.root / "mem_info_vram_used").read_text()), 32 * guard.GIB)
        self.command = [sys.executable, "-c", "from pathlib import Path; import time; "
                        f"import os; Path({str(self.root / 'started')!r}).write_text(str(os.getpid())); time.sleep(30)"]

    def tearDown(self):
        guard.resources = self.original_resources
        for s, handler in self.original_handlers.items():
            signal.signal(s, handler)
        self.temporary.cleanup()

    def assert_child_reaped(self):
        pid = int((self.root / "started").read_text())
        with self.assertRaises(ProcessLookupError):
            os.kill(pid, 0)
        with self.assertRaises(ChildProcessError):
            os.waitpid(pid, os.WNOHANG)

    def test_gaming_declines_without_starting_child(self):
        guard.GAMING.touch()
        self.assertEqual(guard.main(self.command), 1)
        self.assertFalse((self.root / "started").exists())

    def test_low_ram_declines_without_starting_child(self):
        guard.resources = lambda: (0, 5 * guard.GIB)
        with patch.object(guard.time, "sleep", side_effect=AssertionError("low RAM must not wait")):
            self.assertEqual(guard.main(self.command), 1)
        self.assertFalse((self.root / "started").exists())

    def test_start_accepts_six_gib_without_an_extra_cache_reservation(self):
        guard.resources = lambda: (0, 6 * guard.GIB)
        self.assertEqual(guard.main([sys.executable, "-c", "raise SystemExit(7)"]), 7)

    def test_running_child_stops_on_low_ram(self):
        ram = self.root / "available-ram"
        ram.write_text(str(32 * guard.GIB))
        guard.resources = lambda: (0, int(ram.read_text()))
        timer = threading.Timer(0.3, lambda: ram.write_text(str(5 * guard.GIB)))
        timer.start()
        try:
            self.assertEqual(guard.main(self.command), 1)
            self.assertTrue((self.root / "started").exists())
            self.assert_child_reaped()
        finally:
            timer.join()

    def test_busy_desktop_declines_without_starting_child(self):
        (self.root / "mem_info_vram_used").write_text(str(9 * guard.GIB))
        self.assertEqual(guard.main(self.command), 1)
        self.assertFalse((self.root / "started").exists())

    def test_start_waits_briefly_for_previous_vram_release(self):
        counter = self.root / "mem_info_vram_used"
        counter.write_text(str(9 * guard.GIB))
        def release():
            pending = counter.with_suffix(".tmp")
            pending.write_text("0")
            pending.replace(counter)
        timer = threading.Timer(0.3, release)
        timer.start()
        try:
            self.assertEqual(guard.main([sys.executable, "-c", "raise SystemExit(7)"]), 7)
        finally:
            timer.join()

    def test_running_child_stops_on_gaming(self):
        timer = threading.Timer(0.3, guard.GAMING.touch)
        timer.start()
        try:
            self.assertEqual(guard.main(self.command), 1)
            self.assertTrue((self.root / "started").exists())
            self.assert_child_reaped()
        finally:
            timer.join()

    def test_running_child_stops_when_readings_disappear(self):
        timer = threading.Timer(0.3, (self.root / "mem_info_vram_used").unlink)
        timer.start()
        try:
            self.assertEqual(guard.main(self.command), 1)
            self.assertTrue((self.root / "started").exists())
            self.assert_child_reaped()
        finally:
            timer.join()

    def test_sigterm_escalates_for_uncooperative_child(self):
        child = [sys.executable, "-c", "import os, signal, time; from pathlib import Path; "
                 "signal.signal(signal.SIGTERM, signal.SIG_IGN); "
                 f"Path({str(self.root / 'started')!r}).write_text(str(os.getpid())); time.sleep(60)"]
        helper = ("import importlib.util, pathlib, sys; sys.dont_write_bytecode=True; "
                  f"s=importlib.util.spec_from_file_location('guard',{str(Path(guard.__file__).resolve())!r}); "
                  "g=importlib.util.module_from_spec(s); s.loader.exec_module(g); "
                  f"g.GPU=pathlib.Path({str(self.root)!r}); g.GAMING=g.GPU/'gaming'; "
                  "g.resources=lambda: (int((g.GPU/'mem_info_vram_used').read_text()),32*g.GIB); "
                  f"sys.exit(g.main({child!r}))")
        parent = subprocess.Popen([sys.executable, "-I", "-c", helper])
        pid = None
        try:
            for _ in range(100):
                if (self.root / "started").exists():
                    pid = int((self.root / "started").read_text())
                    break
                time.sleep(0.02)
            self.assertIsNotNone(pid, "child never started")
            parent.terminate()
            parent.wait(timeout=18)
            with self.assertRaises(ProcessLookupError):
                os.kill(pid, 0)
        finally:
            if parent.poll() is None:
                parent.kill()
                parent.wait()
            if pid is not None:
                try:
                    os.kill(pid, signal.SIGKILL)
                except ProcessLookupError:
                    pass

    def test_sigterm_before_popen_returns_cannot_orphan_child(self):
        helper = f"""
import importlib.util, os, pathlib, signal, sys, time
sys.dont_write_bytecode = True
spec = importlib.util.spec_from_file_location('guard', {str(Path(guard.__file__).resolve())!r})
g = importlib.util.module_from_spec(spec)
spec.loader.exec_module(g)
g.GPU = pathlib.Path({str(self.root)!r})
g.GAMING = g.GPU / 'gaming'
g.resources = lambda: (int((g.GPU/'mem_info_vram_used').read_text()), 32*g.GIB)
original = g.subprocess.Popen
def spawn(*args, **kwargs):
    child = original(*args, **kwargs)
    (g.GPU/'spawned-pid').write_text(str(child.pid))
    os.kill(os.getpid(), signal.SIGTERM)
    return child
g.subprocess.Popen = spawn
sys.exit(g.main({self.command!r}))
"""
        parent = subprocess.Popen([sys.executable, "-I", "-c", helper])
        try:
            self.assertEqual(parent.wait(timeout=5), 0)
            pid = int((self.root / "spawned-pid").read_text())
            with self.assertRaises(ProcessLookupError):
                os.kill(pid, 0)
        finally:
            if parent.poll() is None:
                parent.kill()
                parent.wait()
            if (self.root / "spawned-pid").exists():
                try:
                    os.kill(int((self.root / "spawned-pid").read_text()), signal.SIGKILL)
                except ProcessLookupError:
                    pass

    def test_resource_stop_reaps_child_before_touching_log_sink(self):
        parent_test = self
        class Sink:
            seen = False
            def write(self, text):
                self.seen = True
                pid = int((parent_test.root / "started").read_text())
                with parent_test.assertRaises(ProcessLookupError):
                    os.kill(pid, 0)
            def flush(self):
                pass
        sink = Sink()
        timer = threading.Timer(0.3, guard.GAMING.touch)
        timer.start()
        try:
            with patch.object(guard.sys, "stderr", sink):
                self.assertEqual(guard.main(self.command), 1)
            self.assertTrue(sink.seen)
            self.assert_child_reaped()
        finally:
            timer.join()

    def test_child_exit_status_propagates(self):
        self.assertEqual(guard.main([sys.executable, "-c", "raise SystemExit(7)"]), 7)


unittest.main()
