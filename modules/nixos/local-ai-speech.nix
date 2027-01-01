# local-ai-speech: local transcription on torrent for every agent and the user
# - transcribe: Cohere Transcribe 2 (Whisper for other languages), Nemotron speaker labels,
#   on the RX 7900 XTX when no game runs and VRAM is free; text, or json with word times
#   and, with --sounds, non-speech sounds (AST AudioSet, ast-audioset-f32.gguf in the models folder)
# the remaining models live in the shared work folder, covered by the normal home backups
{ inputs, ... }:
{
  flake.modules.nixos."local-ai-speech" =
    { pkgs, ... }:
    let
      audio = "/home/agent/work/projects/local-ai/models/audio";
      # built against this flake's nixpkgs (follows), so it loads the system's mesa
      audiocpp = inputs.audio-cpp.packages.${pkgs.stdenv.hostPlatform.system}.vulkan;

      # Full 2B weights for accuracy. audio.cpp handles both recognition and word timing.
      cohere = pkgs.fetchurl {
        url = "https://huggingface.co/audio-cpp/audio.cpp-gguf/resolve/0dc9c9307387635eb7731ae879671026c6994824/Cohere-Transcribe-2-GGUF/cohere-transcribe-2.0-bf16.gguf";
        hash = "sha256-lXpcnQxtpzzbKfPX+pdp2qtOuLnO+Xy0YVh2e4q14gQ=";
      };

      # Whisper large-v3-turbo for language detection and fallback
      whisperCpp = pkgs.whisper-cpp.override {
        vulkanSupport = true;
      };
      transcribe = pkgs.writeShellApplication {
        name = "transcribe";
        runtimeInputs = [
          audiocpp
          whisperCpp
          pkgs.ffmpeg-headless
        ];
        text = ''
          export COHERE_MODEL=${cohere}
          export LOCAL_AI_AUDIO=${audio}
          # the RX 7900 XTX
          export VRAM_DEV=/sys/bus/pci/devices/0000:03:00.0
          # speech yields the GPU when gamemode is active
          export GAMING_MARKER=/run/local-ai/gaming
          exec ${pkgs.python3}/bin/python3 -I ${./local-ai/transcribe.py} "$@"
        '';
      };

    in
    {
      environment.systemPackages = [ transcribe ];
    };
}
