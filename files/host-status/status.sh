#!/bin/sh
set -eu

revision() {
    "$1/sw/bin/nixos-version" --configuration-revision 2>/dev/null || echo unknown
}

printf 'Host: %s\n' "$(hostname)"
printf 'Running: %s\n' "$(revision /run/current-system)"
printf 'Installed profile: %s\n' "$(revision /nix/var/nix/profiles/system)"
