# agent-tools: CLI tools agent sessions reach for, on every PC so the user's
# own agent sessions get them too (the agent's PATH includes the system's)
_: {
  flake.modules.nixos."agent-tools" =
    { lib, pkgs-unstable, ... }:
    let
      inherit (pkgs-unstable) python3;
      # python 3.14.11's docs fail to build (sphinx resolves html_search_scorer against the
      # wrong directory) and documentation.doc puts python3.doc in system-path; upstream's fix
      # TODO: drop when NixOS/nixpkgs#607275 is in nixos-unstable
      python3-docfix =
        if lib.versionAtLeast python3.version "3.14.11" && (python3.doc.preBuildSphinx or null) == null then
          python3 // { doc = python3.doc.overrideAttrs { preBuildSphinx = "ln -s Doc/tools tools"; }; }
        else
          python3;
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
