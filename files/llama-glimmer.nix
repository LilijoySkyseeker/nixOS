{
  lib,
  llama-cpp-vulkan,
  fetchFromGitHub,
  fetchurl,
  python3,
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
  # The owner requested file/configuration work without test execution.
  doCheck = false;
  doInstallCheck = false;
  # Upstream builds its private Shaderc v2026.4 and exact DEPS revisions.
  # Mirror its sources.json as fixed-output inputs; configure has no network.
  preConfigure = ''
    glimmerShaderc="$NIX_BUILD_TOP/glimmer-shaderc"
    mkdir -p "$glimmerShaderc/third_party/"{glslang,spirv-tools,spirv-headers}
    tar --strip-components=1 -xf ${
      fetchurl {
        url = "https://codeload.github.com/google/shaderc/tar.gz/b64fd42c4a2a9d501c47aca5d3571f7673a5e9cc";
        sha256 = "b0f73c2f50df5f24e78fae6d04f1e95131c65ea3ea13fd8998a317a5d632a51f";
      }
    } -C "$glimmerShaderc"
    tar --strip-components=1 -xf ${
      fetchurl {
        url = "https://codeload.github.com/KhronosGroup/glslang/tar.gz/e1b562a8bed273a02f30b59b66a5d499793cede5";
        sha256 = "907174a24713c6202c146f164bf81783f1fbc79c8cb821a30f18f159eb980312";
      }
    } -C "$glimmerShaderc/third_party/glslang"
    tar --strip-components=1 -xf ${
      fetchurl {
        url = "https://codeload.github.com/KhronosGroup/SPIRV-Tools/tar.gz/ef96ed763b43b59b33b31b362f09a02b729fa1c9";
        sha256 = "82c62146083fd558735a3171cf97cfc47903ca7d368482e87f94bd44883c0f00";
      }
    } -C "$glimmerShaderc/third_party/spirv-tools"
    tar --strip-components=1 -xf ${
      fetchurl {
        url = "https://codeload.github.com/KhronosGroup/SPIRV-Headers/tar.gz/04fd3caa1e8267e4d95c806cad901181728e1006";
        sha256 = "392f4801409aad9c4f1b77745f179952fd6264e4c8bd0fc1bc45dfa6807bf6d0";
      }
    } -C "$glimmerShaderc/third_party/spirv-headers"
    cmakeFlagsArray+=("-DGGML_VULKAN_SHADERC_SOURCE_DIR=$glimmerShaderc")
  '';
  # Shaderc/SPIRV generators need Python even when vendor tests are disabled.
  nativeBuildInputs =
    builtins.filter (x: lib.getName x != "npm-config-hook") old.nativeBuildInputs
    ++ [ python3 ];
  cmakeFlags =
    map (
      flag:
      if lib.hasPrefix "-DLLAMA_BUILD_NUMBER:" flag then
        "-DLLAMA_BUILD_NUMBER:STRING=0"
      else if lib.hasPrefix "-DLLAMA_BUILD_TESTS:" flag then
        "-DLLAMA_BUILD_TESTS:BOOL=FALSE"
      else if lib.hasPrefix "-DLLAMA_BUILD_COMMIT:" flag then
        "-DLLAMA_BUILD_COMMIT:STRING=1e74fb8"
      else
        flag
    ) old.cmakeFlags
    ++ [ "-DLLAMA_USE_PREBUILT_UI:BOOL=FALSE" ];
})
