{ lib, python3 }:
# python 3.14.11's docs fail to build (sphinx resolves html_search_scorer against the
# wrong directory) and documentation.doc puts python3.doc in system-path; upstream's fix
# TODO: drop when NixOS/nixpkgs#607275 is in nixos-unstable
if lib.versionAtLeast python3.version "3.14.11" && (python3.doc.preBuildSphinx or null) == null then
  python3 // { doc = python3.doc.overrideAttrs { preBuildSphinx = "ln -s Doc/tools tools"; }; }
else
  python3
