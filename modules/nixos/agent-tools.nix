# agent-tools: CLI tools agent sessions reach for, on every PC so the user's
# own agent sessions get them too (the agent's PATH includes the system's)
_: {
  flake.modules.nixos."agent-tools" =
    { lib, pkgs-unstable, ... }:
    let
      inherit (pkgs-unstable) python3;
      python3-docfix = import ../../files/agent-python.nix { inherit lib python3; };
    in
    {
      # each was a "command not found" or `nix shell` in agent transcripts;
      # add one when it keeps showing up there, not in case
      environment.systemPackages = with pkgs-unstable; [
        python3-docfix
        poppler-utils # pdftotext, pdfinfo
        file
        unzip
        perl
        binutils # strings
        xxd
        imagemagick # magick: resize, pad, montage, SVG to PNG
      ];
    };
}
