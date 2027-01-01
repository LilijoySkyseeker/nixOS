"""transcribe: speech-to-text on torrent, with who said what.

Cohere Transcribe 2 supplies words and times. Whisper large-v3-turbo detects
the language on request and handles languages outside Cohere's training set.
Speaker labels come from Nemotron diarization, which works on any language.
"""

import argparse
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path
import wave

AUDIO = os.environ["LOCAL_AI_AUDIO"]
VRAM_DEV = os.environ["VRAM_DEV"]
GAMING_MARKER = os.environ["GAMING_MARKER"]
COHERE_LANGS = set("ar de el en es fr it ja ko nl pl pt vi zh".split())
RATE = 16000
# seconds of silence after a sentence end that start a new line
PAUSE = 0.5


def device(gib=3):
    # desktop and games first: the GPU only when no game runs and VRAM is free
    if os.path.exists(GAMING_MARKER):
        return "cpu"
    read = lambda f: int(open(f"{VRAM_DEV}/{f}").read())
    free = read("mem_info_vram_total") - read("mem_info_vram_used")
    return "vulkan" if free >= gib << 30 else "cpu"


def run(cmd, log):
    with open(log, "a") as f:
        return subprocess.run(cmd, stdout=f, stderr=f).returncode == 0


def audiocpp(backend, log, *args):
    # Do not hold a game's VRAM for the rest of a long recording.
    def cmd(target):
        threads = min(4, os.cpu_count()) if os.path.exists(GAMING_MARKER) else os.cpu_count()
        return ["audiocpp_cli", "--backend", target, "--threads", str(threads), *args]

    if backend == "vulkan":
        reason = "Vulkan failed"
        with open(log, "a") as f, subprocess.Popen(cmd("vulkan"), stdout=f, stderr=f) as child:
            try:
                while True:
                    try:
                        if child.wait(timeout=1) == 0:
                            return True
                        break
                    except subprocess.TimeoutExpired:
                        if os.path.exists(GAMING_MARKER):
                            reason = "game started"
                            break
            finally:
                if child.poll() is None:
                    child.kill()
        print(f"transcribe: {reason}, retrying {args[1]} on CPU", file=sys.stderr)
        # The sounds parser consumes this log as data. Drop partial GPU results.
        Path(log).write_text("")
    return run(cmd("cpu"), log)


def stamp(seconds):
    s = int(seconds)
    return f"[{s // 3600:02d}:{s % 3600 // 60:02d}:{s % 60:02d}]"


def diarize(work, backend, log):
    args = ["--task", "diar", "--family", "nemotron_3_diar", "--mode", "streaming",
            "--model", f"{AUDIO}/nemotron-3-diarization-bf16.gguf", "--audio", f"{work}/in.wav",
            "--turns-out", f"{work}/diar.json", "--out-dir", f"{work}/diar"]
    return audiocpp(backend, log, *args)


# AudioSet labels that only say someone is talking: the speech lines already carry that
SPEECHY = {"Speech", "Male speech, man speaking", "Female speech, woman speaking", "Child speech, kid speaking",
           "Conversation", "Narration, monologue", "Speech synthesizer", "Inside, small room", "Inside, large room or hall"}
SOUND_WIN, SOUND_HOP, SOUND_MIN = 3.0, 1.5, 0.25


def sounds(work, backend, log):
    """Non-speech sounds (laughter, rain, music, effects) as labelled stretches: an AudioSet
    classifier on overlapping windows. Guesses, less certain than the speech lines."""
    src = wave.open(f"{work}/in.wav")
    data, n = src.readframes(src.getnframes()), src.getnframes()
    os.makedirs(f"{work}/win")
    win, hop = int(SOUND_WIN * RATE), int(SOUND_HOP * RATE)
    for k, start in enumerate(range(0, max(1, n - win + 1), hop)):
        out = wave.open(f"{work}/win/{k:06d}.wav", "w")
        out.setnchannels(1), out.setsampwidth(2), out.setframerate(RATE)
        out.writeframes(data[start * 2:(start + win) * 2])
        out.close()
    clog = f"{work}/cls.log"
    if not audiocpp(backend, clog, "--task", "cls", "--family", "ast_audioset", "--model",
                    f"{AUDIO}/ast-audioset-f32.gguf", "--batch-audio-dir", f"{work}/win",
                    "--request-option", "top_k=8"):
        shutil.copyfile(clog, log)
        return None
    stretches, cur = [], None
    for line in open(clog):
        if line.startswith("request_id="):
            cur = int(line.split("=", 1)[1]) * SOUND_HOP
        elif line.startswith("custom_schema_output=") and cur is not None:
            for sc in json.loads(line.split("=", 1)[1])["data"]["scores"]:
                if sc["label"] not in SPEECHY and sc["score"] >= SOUND_MIN:
                    stretches.append([cur, cur + SOUND_WIN, sc["label"], sc["score"]])
            cur = None
    # one stretch per label while its windows keep overlapping
    merged = []
    for a, b, label, score in sorted(stretches, key=lambda x: (x[2], x[0])):
        if merged and merged[-1]["label"] == label and a <= merged[-1]["end"]:
            merged[-1]["end"], merged[-1]["confidence"] = b, max(merged[-1]["confidence"], score)
        else:
            merged.append({"start": a, "end": b, "label": label, "confidence": score})
    return sorted(merged, key=lambda x: x["start"])


def recognize(wav, out, backend, log, lang, extra=()):
    cmd = ["whisper-cli", "-m", f"{AUDIO}/ggml-large-v3-turbo-q8_0.bin", "-l", lang,
           "-t", str(os.cpu_count()), "-np", "-oj", "-of", out, "-f", wav,
           # skip music and silence, where whisper otherwise invents text
           "--vad", "-vm", f"{AUDIO}/ggml-silero-v6.2.0.bin",
           # one segment per word, so each word goes to the speaker talking then
           "-ml", "1", "-sow", *extra]
    if backend == "cpu":
        cmd.append("-ng")
    if not run(cmd, log):
        return None
    # one segment per token can split a multibyte character (a ♪, an accent) between two
    # segments, which leaves invalid UTF-8 in whisper's JSON: read it leniently, drop the halves
    res = json.load(open(f"{out}.json", encoding="utf-8", errors="replace"))
    # word segments carry their own leading space (none in chinese or japanese)
    segs = [(s["offsets"]["from"] / 1000, s["offsets"]["to"] / 1000, s["text"].replace("\ufffd", ""))
            for s in res["transcription"] if s["text"].replace("\ufffd", "").strip()]
    return segs, res.get("result", {}).get("language", "?")


def looping(segs):
    """Indices of the segments where whisper repeats itself: a run of 6 words
    that comes back 3 or more times within 60 words."""
    words = [(re.sub(r"\W", "", w.lower()), i) for i, (_, _, t) in enumerate(segs) for w in t.split()]
    words = [(w, i) for w, i in words if w]
    grams = [tuple(w for w, _ in words[k:k + 6]) for k in range(len(words) - 5)]
    hit = set()
    for k, gram in enumerate(grams):
        at = [j for j in range(k, min(k + 60, len(grams))) if grams[j] == gram]
        if len(at) >= 3:
            hit.update(i for j in at for _, i in words[j:j + 6])
    return sorted(hit)


def repair(work, segs, backend, log, lang):
    """Re-transcribe each looping stretch without carried-over context (-mc 0).
    That setting ends most loops but drops more words on clean speech, so it
    runs only where the first pass looped (sweep, 2026-10-25)."""
    hit = looping(segs)
    # stretches of looping segments, merged when under 30 s apart
    spans = []
    for i in hit:
        if spans and segs[i][0] - segs[spans[-1][1]][1] < 30:
            spans[-1][1] = i
        else:
            spans.append([i, i])
    for first, last in reversed(spans):
        # from the end of the segment before to the start of the one after
        a = segs[first - 1][1] if first else 0.0
        b = segs[last + 1][0] if last + 1 < len(segs) else segs[last][1]
        clip = f"{work}/clip.wav"
        with wave.open(f"{work}/in.wav") as src, wave.open(clip, "wb") as dst:
            dst.setparams(src.getparams())
            src.setpos(int(a * RATE))
            dst.writeframes(src.readframes(int((b - a) * RATE)))
        got = recognize(clip, f"{work}/clip", backend, log, lang, ["-mc", "0"])
        if got is None:
            continue
        new = [(x + a, y + a, t) for x, y, t in got[0]]
        # keep the second pass only if it loops less than the first
        if len(looping(new)) < len(looping(segs[first:last + 1])):
            segs[first:last + 1] = new
    return segs


def cohere(work, log, lang):
    # The BF16 model alone is 4 GiB. Leave room for the encoder and desktop.
    words, text = f"{work}/words.json", f"{work}/text.txt"
    if not audiocpp(device(8), log, "--task", "asr", "--family", "cohere_asr2",
                    "--model", os.environ["COHERE_MODEL"], "--audio", f"{work}/in.wav",
                    "--language", lang, "--words-out", words, "--text-out", text):
        return None
    try:
        transcript = Path(text).read_text(encoding="utf-8").strip()
        if not transcript:
            return []
        timed = json.loads(Path(words).read_text(encoding="utf-8"))
    except (OSError, ValueError) as error:
        print(f"transcribe: cannot read Cohere output: {error}", file=sys.stderr)
        return None
    return aligned(transcript, timed)


def aligned(transcript, timed):
    # Alignment can omit punctuation, and Japanese and Chinese use token
    # pieces. Take separators from the transcript instead of inventing spaces.
    segs, pos = [], 0
    for w in timed:
        word = w["word"].strip()
        if not word:
            continue
        start = transcript.find(word, pos)
        # Never silently discard speech if a chunk failed to align.
        if start < 0 or any(c.isalnum() for c in transcript[pos:start]):
            return None
        end = start + len(word)
        # Keep standalone sentence endings with the speaker who said them.
        while end < len(transcript) and transcript[end] in "。！？、，؟،.?!,":
            end += 1
        segs.append((w["start_sample"] / RATE, w["end_sample"] / RATE, transcript[pos:end]))
        pos = end
    if not segs or any(c.isalnum() for c in transcript[pos:]):
        return None
    a, b, last = segs[-1]
    segs[-1] = a, b, last + transcript[pos:]
    return segs


def transcribe(work, log, lang):
    wav = f"{work}/in.wav"
    if lang == "auto":
        # Cohere can only detect its own 14 languages.
        probe = recognize(wav, f"{work}/detect", device(), log, "auto", ["-dl"])
        if probe is None:
            return None
        lang = probe[1] or "auto"
    if lang in COHERE_LANGS:
        segs = cohere(work, log, lang)
        if segs is not None:
            return label(work, log, segs, lang)
        print("transcribe: Cohere recognition or word alignment failed, using Whisper", file=sys.stderr)
    backend = device()
    got = recognize(wav, f"{work}/w", backend, log, lang)
    if got is None:
        return None
    segs, detected = got
    return label(work, log, repair(work, segs, backend, log, detected), detected)


def label(work, log, segs, detected):
    if not segs:
        return [], detected
    # diarization only labels speakers, so it can't cost the words: it writes no turns
    # file when it finds no speaker, and a failed run still leaves the text
    ok = diarize(work, device(), log)
    turns = []
    if ok and os.path.exists(f"{work}/diar.json"):
        turns = [(t["start_sample"] / RATE, t["end_sample"] / RATE, t["speaker_id"])
                 for t in json.load(open(f"{work}/diar.json"))]
    elif not ok:
        print("transcribe: diarization failed, speakers are 'unknown':\n" + open(log).read()[-500:], file=sys.stderr)
    lines = []
    for a, b, text in segs:
        # the speaker whose turns overlap this segment most
        overlap = {}
        for ta, tb, spk in turns:
            overlap[spk] = overlap.get(spk, 0) + max(0, min(b, tb) - max(a, ta))
        if overlap and max(overlap.values()) > 0:
            spk = max(overlap, key=overlap.get)
        elif turns:
            # a word just outside every turn goes to the nearest one
            spk = min(turns, key=lambda t: min(abs(a - t[1]), abs(b - t[0])))[2]
        else:
            spk = "unknown"
        # a new line when the speaker changes, or where a sentence ends and they pause:
        # a long turn reads as spoken paragraphs, broken where the speaker broke it
        prev = lines[-1] if lines else None
        paused = prev and prev["text"].rstrip().endswith((".", "?", "!", "。", "！", "？", "؟")) and a - prev["end"] >= PAUSE
        if prev and prev["speaker"] == spk and not paused:
            prev["text"] += text
            prev["end"] = b
            prev["words"].append({"start": a, "end": b, "text": text})
        else:
            lines.append({"speaker": spk, "start": a, "end": b, "text": text.strip(),
                          "words": [{"start": a, "end": b, "text": text}]})
    return lines, detected


def main():
    p = argparse.ArgumentParser(
        prog="transcribe",
        description="Speech-to-text on torrent, with who said what. English by default "
        "(Cohere Transcribe 2, Whisper for unsupported languages). Use -l to select a language. "
        "Any audio or video file ffmpeg reads.")
    p.add_argument("file")
    p.add_argument("-l", "--lang", help="any language: 'auto' to detect, or a code such as de, ja, zh")
    p.add_argument("-f", "--format", choices=["text", "json"], default="text",
                   help="text (default): stamped lines, one per speaker's spoken paragraph; "
                   "json: the same lines with start and end times and every word's times")
    p.add_argument("--sounds", action="store_true",
                   help="with -f json: also guess non-speech sounds (laughter, music, effects); "
                   "unreliable and slower")
    a = p.parse_args()

    work = tempfile.mkdtemp(prefix="transcribe.")
    try:
        log = f"{work}/log"
        # -map: a file with no audio track fails with a message of its own
        ff = subprocess.run(["ffmpeg", "-nostdin", "-loglevel", "error", "-i", a.file, "-map", "0:a:0", "-vn",
                             "-ac", "1", "-ar", str(RATE), "-f", "wav", f"{work}/in.wav"], capture_output=True, text=True)
        has_audio = ff.returncode == 0
        if not has_audio and "matches no streams" not in ff.stderr:
            sys.exit(ff.stderr)
        # assign speakers after recognition, so diarization does not gate speech
        got = transcribe(work, log, a.lang or "en") if has_audio else ([], None)
        if got is None:
            sys.exit(open(log).read())
        lines, language = got
        if a.format == "json":
            found = sounds(work, device(), log) if a.sounds and has_audio else []
            if found is None:
                sys.exit(open(log).read())
            for snd in found:
                snd["start"], snd["end"], snd["confidence"] = round(snd["start"], 2), round(snd["end"], 2), round(snd["confidence"], 2)
            for ln in lines:
                ln["start"], ln["end"] = round(ln["start"], 2), round(ln["end"], 2)
                for w in ln["words"]:
                    w["start"], w["end"] = round(w["start"], 2), round(w["end"], 2)
            out = {"language": language, "lines": lines}
            if a.sounds:
                out["sounds"] = found
                out["sounds_note"] = ("sounds are an AudioSet classifier's guesses on 3 s windows, "
                                      "less certain than the speech lines; confidence is its score (0-1)")
            json.dump(out, sys.stdout, ensure_ascii=False)
            sys.stdout.write("\n")
        else:
            sys.stdout.write("".join(f"{stamp(ln['start'])} {ln['speaker']}: {ln['text']}\n" for ln in lines))
    finally:
        shutil.rmtree(work, ignore_errors=True)


if __name__ == "__main__":
    main()
