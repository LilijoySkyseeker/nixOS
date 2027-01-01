# Local transcription on Torrent

Run `transcribe recording.mp3` for English or `transcribe -l auto recording.mp3`
to let Whisper identify one language for the file. Pass a language code such
as `-l de` when the opening is music or in a different language.

Cohere Transcribe 2 (2B, BF16) produces verbatim text and word times for
`ar de el en es fr it ja ko nl pl pt vi zh`. Whisper large-v3-turbo handles
other languages and retries a failed Cohere run or incomplete word alignment
with a warning on stderr. Nemotron 3 labels speakers separately. Speaker
numbers are local to a recording. Overlapping speech and unusual names
still need checking.

Use `-f json` for lines with individual word times in seconds. Chinese and
Japanese timings can describe pieces of words. Add `--sounds` to JSON for
approximate AudioSet labels.

The Torrent build fetches the pinned Cohere GGUF. No runtime download,
server or API key is required. The existing Whisper, Silero, Nemotron and
optional AudioSet files live in `~/work/projects/local-ai/models/audio` for
the agent. The command chooses the CPU when a game is active or the card
lacks headroom. Cohere needs 8 GiB free to choose Vulkan. If a game starts during an
audio.cpp stage or Vulkan fails, that stage restarts on CPU.

When updating audio.cpp or the model, try a recording longer than 35 seconds
with two speakers. Check the first and last lines and the words around a
speaker change in JSON, then check automatic detection and a language
outside the list above. A warning about Whisper means the Cohere path
did not pass even if the command succeeded.
