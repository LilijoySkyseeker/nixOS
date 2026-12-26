# local-ai-speech: local transcription on torrent for every agent and the user
# - transcribe: whisper.cpp large-v3-turbo with nemotron speaker labels,
#   on the RX 7900 XTX when no game runs and VRAM is free; text, or json with word times
#   and, with --sounds, non-speech sounds (AST AudioSet, ast-audioset-f32.gguf in the models folder)
# models live in the shared work folder, covered by the normal home backups
{ inputs, ... }:
{
  flake.modules.nixos."local-ai-speech" =
    { pkgs, ... }:
    let
      audio = "/home/agent/work/projects/local-ai/models/audio";
      # built against this flake's nixpkgs (follows), so it loads the system's mesa
      audiocpp = inputs.audio-cpp.packages.${pkgs.stdenv.hostPlatform.system}.vulkan;

      # whisper large-v3-turbo for any language, on vulkan
      # llama.cpp now builds its own shaderc from sources.json, which the sandbox can't fetch;
      # hand it nixpkgs' shaderc sources, as NixOS/nixpkgs#605331 does
      # TODO: drop when NixOS/nixpkgs#605331 (or another fix for NixOS/nixpkgs#607336) is in nixos-unstable
      shadercSources = pkgs.runCommand "llama-cpp-shaderc-sources" { } ''
        cp -r --no-preserve=mode ${pkgs.shaderc.src} $out
        ln -s ${pkgs.glslang.src} $out/third_party/glslang
        ln -s ${pkgs.spirv-tools.src} $out/third_party/spirv-tools
        ln -s ${pkgs.spirv-headers.src} $out/third_party/spirv-headers
      '';
      llamaCpp = pkgs.llama-cpp.overrideAttrs (old: {
        nativeBuildInputs = old.nativeBuildInputs ++ [ pkgs.python3 ];
        cmakeFlags = old.cmakeFlags ++ [ "-DGGML_VULKAN_SHADERC_SOURCE_DIR=${shadercSources}" ];
      });
      whisperCpp = pkgs.whisper-cpp.override {
        vulkanSupport = true;
        llama-cpp = llamaCpp;
      };
      transcribe = pkgs.writeShellApplication {
        name = "transcribe";
        runtimeInputs = [
          audiocpp
          whisperCpp
          pkgs.ffmpeg-headless
        ];
        text = ''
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
