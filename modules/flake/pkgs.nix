{ config, inputs, ... }:
{
  # Paseo 0.18.1, ahead of nixos-unstable: the repo's two patches
  # (modules/nixos/paseo) are ported to it, and it has 0.17.5's security
  # fixes. nixpkgs master's recipe differs from the locked one only in version
  # and hashes. paseo-desktop follows, it's paseo.passthru.desktop
  # TODO: drop when nixos-unstable's paseo is 0.18.1 or later: this overlay and
  # its two uses, here and in hosts.nix
  flake.overlays.paseo-0-18 = _: prev: {
    paseo = prev.paseo.overrideAttrs (
      _:
      let
        version = "0.18.1";
        src = prev.fetchFromGitHub {
          owner = "getpaseo";
          repo = "paseo";
          tag = "v${version}";
          hash = "sha256-WUJIjIvTIKFgA42ypVdnw4c0p/tQTDVb7m6nIGAX0uk=";
        };
        npmDepsHash = "sha256-ZRO7jRu+2l/SDht7GQT6z+PokN0sIF9v1bGr3/0RKOY=";
      in
      {
        inherit version src npmDepsHash;
        npmDeps = prev.fetchNpmDeps {
          inherit src;
          name = "paseo-${version}-npm-deps";
          hash = npmDepsHash;
          fetcherVersion = 2;
        };
      }
    );
  };

  flake.pkgsUnstable = import inputs.nixpkgs-unstable {
    system = "x86_64-linux";
    config = {
      allowUnfree = true;
    };
    overlays = [
      config.flake.overlays.paseo-0-18
    ];
  };

  flake.pkgsStable = import inputs.nixpkgs-stable {
    system = "x86_64-linux";
    config = {
      allowUnfree = true;
    };
  };

  flake.pkgsHomelab = import inputs.nixpkgs-homelab {
    system = "x86_64-linux";
    config = {
      allowUnfree = true;
    };
  };
}
