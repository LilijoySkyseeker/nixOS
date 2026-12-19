{
  lib,
  llama-cpp-vulkan,
  fetchFromGitHub,
}:

# TODO: drop when nixpkgs includes Muse Glimmer 1.5 vision (upstream PR35153).
# Separate from the frozen Qwen runtime; no unmerged hybrid-cache/DFlash patch.
llama-cpp-vulkan.overrideAttrs (old: {
  pname = "llama-cpp-glimmer";
  version = "2026-12-19";
  src = fetchFromGitHub {
    owner = "ggml-org";
    repo = "llama.cpp";
    rev = "1e74fb875eed5e6f99507beaf1b2b3912c804268";
    hash = "sha256-u82EVKo6//EBoJQZHoJ//wBpIZxkor3G6p4Yk+KCKhc=";
  };
  # The loopback inference API does not need separately built browser assets.
  npmDeps = null;
  preConfigure = "";
  nativeBuildInputs = builtins.filter (x: lib.getName x != "npm-config-hook") old.nativeBuildInputs;
  cmakeFlags =
    map (
      flag:
      if lib.hasPrefix "-DLLAMA_BUILD_NUMBER:" flag then
        "-DLLAMA_BUILD_NUMBER:STRING=0"
      else if lib.hasPrefix "-DLLAMA_BUILD_COMMIT:" flag then
        "-DLLAMA_BUILD_COMMIT:STRING=1e74fb8"
      else
        flag
    ) old.cmakeFlags
    ++ [ "-DLLAMA_USE_PREBUILT_UI:BOOL=FALSE" ];
})
