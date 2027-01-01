"""Exercise language routing, timing and GPU handoff without a model or GPU."""
import importlib.util
import os
from pathlib import Path
import sys
import tempfile
from unittest.mock import patch

sys.dont_write_bytecode = True
spec = importlib.util.spec_from_file_location("tr", sys.argv[1])
tr = importlib.util.module_from_spec(spec)
with tempfile.TemporaryDirectory() as root:
    work = Path(root)
    marker = work / "gaming"
    os.environ.update(LOCAL_AI_AUDIO=root, VRAM_DEV=root, GAMING_MARKER=str(marker))
    spec.loader.exec_module(tr)
    log = work / "log"
    (work / "mem_info_vram_total").write_text(str(24 << 30))
    (work / "mem_info_vram_used").write_text(str(18 << 30))
    assert tr.device(8) == "cpu" and tr.device() == "vulkan"

    with patch.object(tr, "recognize", return_value=([], "de")) as whisper, \
            patch.object(tr, "cohere", return_value=[]) as cohere:
        assert tr.transcribe(root, log, "en") == ([], "en")
        whisper.assert_not_called()
        assert tr.transcribe(root, log, "auto") == ([], "de")
        cohere.assert_called_with(root, log, "de")
        cohere.reset_mock()
        whisper.return_value = ([], "sv")
        assert tr.transcribe(root, log, "auto") == ([], "sv")
        cohere.assert_not_called()
        cohere.return_value = None
        whisper.return_value = ([], "en")
        assert tr.transcribe(root, log, "en") == ([], "en")
        assert whisper.call_args.args[-1] == "en"

    for text, words, expected in [
        ("Hi, Alex!", ["Hi,", "Alex!"], ["Hi,", " Alex!"]),
        ("你好。再见！", ["你好", "再见"], ["你好。", "再见！"]),
        ("مرحبا؟ نعم", ["مرحبا", "نعم"], ["مرحبا؟", " نعم"]),
        ("lost words", ["words"], None),
        ("lost words", ["lost"], None),
    ]:
        times = [dict(word=w, start_sample=i*16000, end_sample=(i+1)*16000)
                 for i, w in enumerate(words)]
        segs = tr.aligned(text, times)
        if expected is None:
            assert segs is None
        else:
            assert segs == [(i, i+1, t) for i, t in enumerate(expected)]

    # A new game interrupts an already running GPU child. Its partial
    # output must not get mixed into the successful CPU retry.
    cli = work / "audiocpp_cli"
    cli.write_text(f"""#!{sys.executable}
import os, sys, time
if sys.argv[2] == 'vulkan':
    print('partial', flush=True)
    open(os.environ['GAMING_MARKER'], 'w').close()
    time.sleep(30)
    sys.exit(1)
print(sys.argv[2])
""")
    cli.chmod(0o755)
    os.environ["PATH"] = root
    assert tr.audiocpp("vulkan", log, "--task", "asr")
    assert log.read_text().strip() == "cpu"
    assert tr.device() == "cpu"
