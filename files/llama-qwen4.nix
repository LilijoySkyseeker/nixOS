{
  lib,
  llama-cpp-vulkan,
  fetchFromGitHub,
  shaderc,
}:

# TODO: drop when nixpkgs includes Qwen4, PR33772 and verified media rewind handling.
llama-cpp-vulkan.overrideAttrs (old: {
  pname = "llama-cpp-qwen4";
  version = "1.1.1";
  src = fetchFromGitHub {
    owner = "ggml-org";
    repo = "llama.cpp";
    rev = "1579b02545274244eb159d204218d8dfab37baf0";
    hash = "sha256-TbaztJwADE4M3BsdAQ/tz44UuzHWDRU6uWZWInzjgLw=";
  };

  # https://github.com/ggml-org/llama.cpp/pull/33772: empty edit arguments.
  patches = (old.patches or [ ]) ++ [
    ./qwen-empty-parameter.patch
    # TODO: drop when upstream safely handles hybrid multimodal rewinds.
    # Reproducer and retained pre-fix failures: docs/procedures/local-qwen4.md.
    ./qwen4-media-rewind.patch
  ];

  # The inference API does not need the separately built browser assets.
  npmDeps = null;
  preConfigure = "";
  # This pinned source compiles its shaders with a system glslc; nixpkgs'
  # newer llama.cpp builds shaderc from source and dropped it from the inputs.
  nativeBuildInputs =
    builtins.filter (x: lib.getName x != "npm-config-hook") old.nativeBuildInputs
    ++ [
      shaderc
    ];
  cmakeFlags =
    map (
      flag:
      if lib.hasPrefix "-DLLAMA_BUILD_NUMBER:" flag then
        "-DLLAMA_BUILD_NUMBER:STRING=0"
      else if lib.hasPrefix "-DLLAMA_BUILD_COMMIT:" flag then
        "-DLLAMA_BUILD_COMMIT:STRING=1579b02"
      else
        flag
    ) old.cmakeFlags
    ++ [ "-DLLAMA_USE_PREBUILT_UI:BOOL=FALSE" ];
})
