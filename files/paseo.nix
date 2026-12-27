pkgs:
# TODO: drop when Paseo supports provider default modes: https://github.com/getpaseo/paseo/blob/main/docs/custom-providers.md
pkgs.paseo.overrideAttrs (
  finalAttrs: old: {
    # 0.22 reworked the run-notification path cli-notify.patch changes; stay on master's 0.21.5
    # TODO: drop when cli-notify.patch is rebased onto nixos-unstable's Paseo, or https://github.com/getpaseo/paseo/issues/3248 is fixed
    version = "0.21.5";
    src = old.src.override {
      tag = "v0.21.5";
      hash = "sha256-O6hag4+NOuojLfLJRrsfEHB1w5drHLS7buCqeFNIKS0=";
    };
    npmDeps = pkgs.fetchNpmDeps {
      inherit (finalAttrs) src;
      name = "paseo-0.21.5-npm-deps";
      hash = "sha256-snh+Jb/hkyJs1s4T/QYcYvR8HoQQl9UGq/97jbAzpNQ=";
      fetcherVersion = 2;
    };
    patches = (old.patches or [ ]) ++ [
      ../modules/nixos/paseo/default-permissions.patch
      # TODO: drop when https://github.com/getpaseo/paseo/issues/3248 is fixed
      ../modules/nixos/paseo/cli-notify.patch
      # 0.22.4's fix from getpaseo/paseo#14450: no diff or show runs a repository's textconv command
      # TODO: drop when this override no longer pins 0.21.5
      ../modules/nixos/paseo/no-textconv.patch
    ];
  }
)
