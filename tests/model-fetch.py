"""Reproduce concurrent resume/publication with tiny files and no network."""
import fcntl
import hashlib
import importlib.util
import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import time
import unittest
from unittest.mock import patch

SOURCE = Path(sys.argv.pop(1)).resolve()
HELPER = r'''
import importlib.util, pathlib, sys, time
sys.dont_write_bytecode = True
root, phase = pathlib.Path(sys.argv[1]), sys.argv[2]
spec = importlib.util.spec_from_file_location('fetch', root/'fetch.py')
fetch = importlib.util.module_from_spec(spec)
spec.loader.exec_module(fetch)
class Response:
    status = 206
    headers = {'Content-Range': 'bytes 1-2/3'}
    sent = False
    def __enter__(self): return self
    def __exit__(self, *_): pass
    def read(self, _):
        if self.sent: return b''
        self.sent = True
        (root/(phase+'.reading')).touch()
        deadline = time.monotonic()+10
        while not (root/(phase+'.release')).exists():
            if time.monotonic()>deadline: raise TimeoutError('test barrier timed out')
            time.sleep(.01)
        return b'BC'
def open_response(*args, **kwargs):
    (root/(phase+'.http')).touch()
    return Response()
fetch.urllib.request.urlopen = open_response
(root/(phase+'.ready')).touch()
fetch.main(root/'models')
'''


class ModelFetch(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.root = Path(self.temporary.name)
        shutil.copyfile(SOURCE, self.root / 'fetch.py')
        self.manifest = {'repository': 'test/model', 'revision': 'test', 'files': [
            {'name': 'weights.gguf', 'path': 'weights.gguf', 'bytes': 3,
             'sha256': hashlib.sha256(b'ABC').hexdigest()}]}
        (self.root / 'qwen4-model.json').write_text(json.dumps(self.manifest))
        (self.root / 'models').mkdir()
        self.children = []

    def tearDown(self):
        for child in self.children:
            if child.poll() is None:
                child.kill()
            child.wait()
            child.stderr.close()
        self.temporary.cleanup()

    def start(self, phase):
        child = subprocess.Popen([sys.executable, '-I', '-c', HELPER, str(self.root), phase],
                                 stdout=subprocess.DEVNULL, stderr=subprocess.PIPE)
        self.children.append(child)
        return child

    def wait_file(self, name):
        deadline = time.monotonic() + 5
        while not (self.root / name).exists():
            if time.monotonic() > deadline:
                self.fail(f'test barrier missing: {name}')
            time.sleep(.01)

    def test_concurrent_resume_cannot_write_after_verified_publication(self):
        (self.root / 'models/weights.gguf.part').write_bytes(b'A')
        first = self.start('first')
        self.wait_file('first.reading')  # first already has its append descriptor
        with (self.root / 'models/.fetch.lock').open('a') as competing_lock:
            with self.assertRaises(BlockingIOError):
                fcntl.flock(competing_lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        second = self.start('second')
        self.wait_file('second.ready')
        time.sleep(.1)
        self.assertIsNone(second.poll(), 'second fetch did not wait for publication')
        (self.root / 'first.release').touch()
        self.assertEqual(first.wait(timeout=5), 0)
        # Without serialization a second append descriptor could now mutate the target.
        (self.root / 'second.release').touch()
        self.assertEqual(second.wait(timeout=5), 0)
        self.assertFalse((self.root / 'second.http').exists(), 'verified file was downloaded again')
        self.assertEqual((self.root / 'models/weights.gguf').read_bytes(), b'ABC')
        self.assertEqual(json.loads((self.root / 'models/provenance.json').read_text()), self.manifest)

    def test_existing_mismatch_is_preserved_and_releases_lock(self):
        target = self.root / 'models/weights.gguf'
        target.write_bytes(b'BAD')
        child = self.start('mismatch')
        self.assertNotEqual(child.wait(timeout=5), 0)
        self.assertEqual(target.read_bytes(), b'BAD')
        self.assertFalse((self.root / 'mismatch.http').exists())
        with (self.root / 'models/.fetch.lock').open('a') as lock:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)

    def test_interruption_before_receipt_replace_preserves_previous_receipt(self):
        destination = self.root / 'models'
        (destination / 'weights.gguf').write_bytes(b'ABC')
        receipt = destination / 'provenance.json'
        previous = json.dumps(self.manifest, separators=(',', ':'))
        receipt.write_text(previous)
        spec = importlib.util.spec_from_file_location('fetch', self.root / 'fetch.py')
        fetch = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(fetch)
        with patch.object(Path, 'replace', side_effect=InterruptedError('before publication')):
            with self.assertRaises(InterruptedError):
                fetch.main(destination)
        self.assertEqual(receipt.read_text(), previous)
        self.assertEqual(json.loads((destination / '.provenance.json.tmp').read_text()), self.manifest)

    def test_mixed_publisher_override_and_explicit_manifest(self):
        manifest = json.loads(json.dumps(self.manifest))
        manifest['files'][0].update(repository='other/publisher', revision='pinned-other')
        manifest_path = self.root / 'optional.json'
        manifest_path.write_text(json.dumps(manifest))
        spec = importlib.util.spec_from_file_location('fetch', self.root / 'fetch.py')
        fetch = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(fetch)
        import io
        response = io.BytesIO(b'ABC')
        response.status = 200
        response.headers = {'Content-Length': '3'}
        with patch.object(fetch.urllib.request, 'urlopen', return_value=response) as opened:
            fetch.main(self.root / 'models', manifest_path)
        self.assertEqual(opened.call_args.args[0].full_url,
                         'https://huggingface.co/other/publisher/resolve/pinned-other/weights.gguf')
        self.assertEqual(json.loads((self.root / 'models/provenance.json').read_text()), manifest)
        # Both the old positional CLI and the explicit optional CLI recheck existing files.
        for extra, expected in [([], self.manifest), (['--manifest', str(manifest_path)], manifest)]:
            subprocess.run([sys.executable, '-I', str(self.root / 'fetch.py'), *extra,
                            str(self.root / 'models')], check=True, capture_output=True)
            self.assertEqual(json.loads((self.root / 'models/provenance.json').read_text()), expected)

    def test_wrong_normal_manifest_preserves_optional_identity_before_writes(self):
        optional = json.loads(json.dumps(self.manifest))
        optional['repository'] = 'optional/model'
        optional['files'][0]['name'] = 'optional-weights.gguf'
        destination = self.root / 'models'
        (destination / 'optional-weights.gguf').write_bytes(b'ABC')
        receipt = destination / 'provenance.json'
        previous = json.dumps(optional, separators=(',', ':'))
        receipt.write_text(previous)
        spec = importlib.util.spec_from_file_location('fetch', self.root / 'fetch.py')
        fetch = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(fetch)
        with patch.object(fetch.urllib.request, 'urlopen') as opened:
            with self.assertRaisesRegex(SystemExit, 'Conflicting model provenance'):
                fetch.main(destination)
        opened.assert_not_called()
        self.assertEqual(receipt.read_text(), previous)
        self.assertEqual((destination / 'optional-weights.gguf').read_bytes(), b'ABC')
        self.assertFalse((destination / 'weights.gguf').exists())
        self.assertFalse((destination / '.provenance.json.tmp').exists())


unittest.main()
